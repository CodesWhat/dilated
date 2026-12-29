import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

private final class ClaudeApp: @unchecked Sendable {
  var engine = WakeEngine()
  var requests: [ControlRequest] = []
  func send(_ request: ControlRequest) -> ControlResponse {
    requests.append(request)
    return ControlRouter.handle(request, engine: &engine)
  }
}

/// Payloads take the shape Claude Code 2.1.358 and Codex 0.180.0 send.
struct ClaudeHookTurnTests {
  private let folders = TestFolders()
  private static let tools: [AgentHookTool] = [.claude, .codex]

  private func parse(
    _ event: String, turn: String?, _ fields: [String: Any] = [:], tool: AgentHookTool = .claude
  ) throws -> AgentCommand {
    var input: [String: Any] = ["session_id": "run", "hook_event_name": event]
    input[tool == .codex ? "turn_id" : "prompt_id"] = turn
    input.merge(fields) { _, new in new }
    return try AgentHookInput.command(
      data: JSONSerialization.data(withJSONObject: input), pid: 42, tool: tool, environment: [:])
  }

  private func rig() -> (ClaudeApp, AgentLifecycle) {
    let app = ClaudeApp()
    return (app, AgentLifecycle(stateDirectory: folders.url("claude-turns-")) { app.send($0) })
  }

  @discardableResult
  private func send(
    _ event: String, turn: String?, _ fields: [String: Any] = [:], tool: AgentHookTool = .claude,
    to lifecycle: AgentLifecycle
  ) async throws -> ControlResponse {
    try await lifecycle.run(parse(event, turn: turn, fields, tool: tool))
  }

  private func hasStoppedMarker(_ tool: AgentHookTool, _ lifecycle: AgentLifecycle) -> Bool {
    hasMarker("stopped", lifecycle, tool: tool)
  }

  private func hasMarker(
    _ suffix: String, _ lifecycle: AgentLifecycle, tool: AgentHookTool = .claude
  ) -> Bool {
    let marker = lifecycle.directory.appendingPathComponent("\(tool.rawValue).run.\(suffix)")
    return FileManager.default.fileExists(atPath: marker.path)
  }

  /// What Claude Code's Interrupt adds. It carries no background_tasks.
  private static let escape = ["source": "user", "reason": "stop", "via": "terminal"]
  /// What a background agent's tool events add. Their prompt_id is the launching prompt's.
  private static let agent = ["agent_id": "a1", "agent_type": "general-purpose"]

  /// Turn "one" launches a background agent, then Esc interrupts it or a later turn.
  private func pressEsc(laterTurn: Bool = false, to lifecycle: AgentLifecycle) async throws {
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    try await send("PostToolUse", turn: "one", to: lifecycle)
    if laterTurn {
      try await send("Stop", turn: "one", background("subagent"), to: lifecycle)
      try await send("UserPromptSubmit", turn: "two", to: lifecycle)
    }
    try await send("Interrupt", turn: laterTurn ? "two" : "one", Self.escape, to: lifecycle)
  }

  @discardableResult
  private func sendAgentResult(to lifecycle: AgentLifecycle) async throws -> ControlResponse {
    try await send("PostToolUse", turn: "one", Self.agent, to: lifecycle)
  }

  /// The event each tool reports while a prompt waits for the user.
  private func sendWaiting(
    turn: String, kind: String, tool: AgentHookTool, to lifecycle: AgentLifecycle
  ) async throws {
    if tool == .codex {
      try await send("PermissionRequest", turn: turn, tool: tool, to: lifecycle)
    } else {
      try await send("Notification", turn: turn, ["notification_type": kind], to: lifecycle)
    }
  }

  private func background(_ types: String...) -> [String: Any] {
    [
      "stop_hook_active": false,
      "background_tasks": types.map { ["id": "a1", "type": $0, "status": "running"] },
    ]
  }

  @Test(arguments: ["subagent", "workflow"])
  func backgroundAgentsKeepTheHoldAtStop(_ type: String) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    let held = app.engine.holds.first?.id
    let stop = try parse("Stop", turn: "one", background("shell", type))
    #expect(stop.verb == .renew && stop.pid == 42 && !stop.waiting)
    #expect(try await lifecycle.run(stop).ok)
    #expect(app.engine.holds.map(\.id) == [held])
    try await send("PostToolUse", turn: "one", ["agent_id": "a1"], to: lifecycle)
    #expect(app.engine.holds.map(\.id) == [held])
    // The agent's finish starts a new prompt.
    try await send("UserPromptSubmit", turn: "two", to: lifecycle)
    try await send("Stop", turn: "two", background(), to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: [
    "", #","background_tasks":[]"#, #","background_tasks":[{"type":"shell"}]"#,
    #","background_tasks":[{"type":"monitor"}]"#, #","background_tasks":[{"type":"teammate"}]"#,
    #","background_tasks":[{"type":"cloud session"}]"#,
    #","background_tasks":[{"type":"new kind"}]"#, #","background_tasks":["subagent"]"#,
    #","background_tasks":[{"type":7},{}]"#, #","background_tasks":{"type":"subagent"}"#,
    #","background_tasks":"subagent""#, #","background_tasks":null"#,
  ])
  func otherBackgroundWorkEndsTheRunAtStop(_ fields: String) throws {
    let command = try AgentHookInput.command(
      data: Data(#"{"session_id":"run","hook_event_name":"Stop"\#(fields)}"#.utf8), pid: 42,
      tool: .claude, environment: [:])
    #expect(command.verb == .end && command.pid == nil)
  }

  @Test func aMalformedEntryDoesNotHideARunningAgent() throws {
    let command = try parse(
      "Stop", turn: "one", ["background_tasks": ["junk", ["type": "subagent"]] as [Any]])
    #expect(command.verb == .renew)
  }

  @Test(arguments: ["StopFailure", "SessionEnd"])
  func onlyStopReadsBackgroundWork(_ event: String) throws {
    #expect(try parse(event, turn: "one", background("subagent")).verb == .end)
  }

  @Test func aStopWithBackgroundAgentsCreatesNoHold() async throws {
    let (app, lifecycle) = rig()
    try await send("Stop", turn: "one", background("subagent"), to: lifecycle)
    #expect(app.requests.isEmpty)
    // Nor after an earlier Stop of the turn ended its hold.
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    try await send("Stop", turn: "one", to: lifecycle)
    let asked = app.requests.count
    try await send("Stop", turn: "one", background("subagent"), to: lifecycle)
    #expect(app.requests.count == asked && app.engine.holds.isEmpty)
    // Nor once the user ended it.
    try await send("UserPromptSubmit", turn: "two", to: lifecycle)
    app.engine.stop(id: try #require(app.engine.holds.first?.id))
    try await send("Stop", turn: "two", background("subagent"), to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: tools)
  func turnComesFromAUsableTurnID(_ tool: AgentHookTool) throws {
    let key = tool == .codex ? "turn_id" : "prompt_id"
    func turn(_ value: Any) throws -> String? {
      try parse("UserPromptSubmit", turn: nil, [key: value], tool: tool).turn
    }
    #expect(try turn("one") == "one")
    #expect(try turn(String(repeating: "a", count: 128)) == String(repeating: "a", count: 128))
    #expect(try turn(String(repeating: "a", count: 129)) == nil)
    #expect(try turn("") == nil)
    #expect(try turn(7) == nil)
    #expect(try turn(NSNull()) == nil)
  }

  @Test(arguments: tools)
  func aTurnThatContinuesAfterStopIsHeldAgain(_ tool: AgentHookTool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: tool, to: lifecycle)
    for active in [false, true, true] {
      try await send(
        "Stop", turn: "one", ["stop_hook_active": active], tool: tool, to: lifecycle)
      #expect(app.engine.holds.isEmpty)
      try await send("PreToolUse", turn: "one", tool: tool, to: lifecycle)
      #expect(app.engine.holds.isEmpty)
      #expect(try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle).ok)
      #expect(app.engine.holds.count == 1)
    }
    try await send("Stop", turn: "one", ["stop_hook_active": true], tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: tools)
  func onlyAToolResultOfTheStoppedTurnHoldsAgain(_ tool: AgentHookTool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: tool, to: lifecycle)
    try await send("Stop", turn: "one", tool: tool, to: lifecycle)
    try await send("PostToolUse", turn: "zero", tool: tool, to: lifecycle)
    try await send("PostToolUse", turn: nil, tool: tool, to: lifecycle)
    try await send("PreToolUse", turn: "one", tool: tool, to: lifecycle)
    try await sendWaiting(turn: "one", kind: "idle_prompt", tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    #expect(app.engine.holds.count == 1)
  }

  @Test func aCodexSubagentsToolResultDoesNotHoldAgain() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: .codex, to: lifecycle)
    try await send("Stop", turn: "one", tool: .codex, to: lifecycle)
    try await send(
      "PostToolUse", turn: "child", ["agent_id": "a1"], tool: .codex, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    // The subagent's result leaves the stopped turn able to continue.
    try await send("PostToolUse", turn: "one", tool: .codex, to: lifecycle)
    #expect(app.engine.holds.count == 1)
  }

  @Test(arguments: tools)
  func aNewPromptClearsTheStoppedTurn(_ tool: AgentHookTool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: tool, to: lifecycle)
    try await send("Stop", turn: "one", tool: tool, to: lifecycle)
    #expect(hasStoppedMarker(tool, lifecycle))
    try await send("UserPromptSubmit", turn: "two", tool: tool, to: lifecycle)
    #expect(!hasStoppedMarker(tool, lifecycle))
    try await send("Interrupt", turn: "two", tool: tool, to: lifecycle)
    try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: tools, [true, false])
  func aHoldTheUserEndedStaysEnded(_ tool: AgentHookTool, beforeStop: Bool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: tool, to: lifecycle)
    if !beforeStop {
      try await send("Stop", turn: "one", tool: tool, to: lifecycle)
      try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    }
    app.engine.stop(id: try #require(app.engine.holds.first?.id))
    if beforeStop { try await send("Stop", turn: "one", tool: tool, to: lifecycle) }
    try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: tools)
  func dilatedStopAfterTheTurnStoppedIsNotUndone(_ tool: AgentHookTool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: tool, to: lifecycle)
    try await send("Stop", turn: "one", tool: tool, to: lifecycle)
    #expect(hasStoppedMarker(tool, lifecycle))
    _ = app.send(ControlRequest(action: .stopAll))
    try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    app.engine.resumeAutomation()
    try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: tools)
  func anUnexpectedTurnIDStillRenewsAndStops(_ tool: AgentHookTool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: tool, to: lifecycle)
    let asked = app.requests.count
    try await send("PostToolUse", turn: "other", tool: tool, to: lifecycle)
    #expect(app.requests.count == asked + 1)
    try await sendWaiting(turn: "other", kind: "permission_prompt", tool: tool, to: lifecycle)
    #expect(app.requests.last?.agentPhase == .waiting)
    try await send("Stop", turn: "other", tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    // Stop named the turn, so its continuation is held again.
    try await send("PostToolUse", turn: "other", tool: tool, to: lifecycle)
    #expect(app.engine.holds.count == 1)
    try await send("Stop", turn: "other", tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(
    arguments: [
      (AgentHookTool.claude, "Interrupt"), (.claude, "StopFailure"), (.claude, "SessionEnd"),
      (.codex, "Interrupt"), (.codex, "SessionEnd"),
    ], ["one", "other", String?.none])
  func everyOtherEndForgetsTheStoppedTurn(
    _ end: (tool: AgentHookTool, event: String), _ turn: String?
  ) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: end.tool, to: lifecycle)
    try await send("Stop", turn: "one", tool: end.tool, to: lifecycle)
    #expect(hasStoppedMarker(end.tool, lifecycle))
    try await send(end.event, turn: turn, tool: end.tool, to: lifecycle)
    try await send("PostToolUse", turn: "one", tool: end.tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: tools, [false, true])
  func anInterruptEndsTheHoldForGood(_ tool: AgentHookTool, continued: Bool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: tool, to: lifecycle)
    if continued {
      try await send("Stop", turn: "one", tool: tool, to: lifecycle)
      try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    }
    #expect(app.engine.holds.count == 1)
    let fields =
      tool == .claude ? ["source": "user", "reason": "stop", "via": "terminal"] : [:]
    let interrupt = try parse("Interrupt", turn: "one", fields, tool: tool)
    #expect(interrupt.verb == .end && interrupt.pid == nil)
    #expect(try await lifecycle.run(interrupt).ok)
    #expect(app.engine.holds.isEmpty)
    try await send("PostToolUse", turn: "one", tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: [false, true])
  func aBackgroundAgentHoldsAgainAfterEsc(laterTurn: Bool) async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(laterTurn: laterTurn, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    #expect(hasMarker("interrupted", lifecycle) && !hasMarker("stopped", lifecycle))
    #expect(try await sendAgentResult(to: lifecycle).ok)
    let held = app.engine.holds.map(\.id)
    #expect(held.count == 1 && app.requests.last?.agentPhase == .working)
    #expect(!hasMarker("interrupted", lifecycle))
    // Then everything works as before.
    try await sendAgentResult(to: lifecycle)
    try await send(
      "Notification", turn: "one", ["notification_type": "permission_prompt"], to: lifecycle)
    #expect(app.requests.last?.agentPhase == .waiting)
    try await send("Stop", turn: "one", background("subagent"), to: lifecycle)
    #expect(app.engine.holds.map(\.id) == held)
    try await send("Stop", turn: "one", background(), to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func anInterruptThatNamesNoTurnStillLetsTheAgentHoldAgain() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    try await send("Interrupt", turn: nil, Self.escape, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    #expect(try await sendAgentResult(to: lifecycle).ok)
    #expect(app.engine.holds.count == 1)
  }

  @Test func onlyAnAgentsToolResultHoldsAgainAfterEsc() async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(laterTurn: true, to: lifecycle)
    for turn in ["one", "two", nil] {
      try await send("PostToolUse", turn: turn, to: lifecycle)
    }
    try await send("PreToolUse", turn: "one", Self.agent, to: lifecycle)
    try await send(
      "Notification", turn: "one",
      Self.agent.merging(["notification_type": "permission_prompt"]) { _, new in new },
      to: lifecycle)
    // Esc can fail a foreground agent's tool. Dilated doesn't take Claude's failure event.
    #expect(throws: (any Error).self) {
      try parse("PostToolUseFailure", turn: "one", Self.agent)
    }
    #expect(app.engine.holds.isEmpty && hasMarker("interrupted", lifecycle))
    try await sendAgentResult(to: lifecycle)
    #expect(app.engine.holds.count == 1)
  }

  @Test(arguments: [#""""#, "7", "true", "null", #"["a1"]"#, #"{"id":"a1"}"#])
  func anUnusableAgentIDDoesNotHoldAgain(_ json: String) async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(to: lifecycle)
    let id = try JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed)
    try await send("PostToolUse", turn: "one", ["agent_id": id], to: lifecycle)
    #expect(app.engine.holds.isEmpty && hasMarker("interrupted", lifecycle))
  }

  @Test func aSecondEscLetsTheAgentHoldAgain() async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(to: lifecycle)
    try await sendAgentResult(to: lifecycle)
    // Once with a hold to release, then once with none.
    for _ in 0..<2 {
      try await send("Interrupt", turn: "one", Self.escape, to: lifecycle)
      #expect(app.engine.holds.isEmpty)
      #expect(hasMarker("interrupted", lifecycle) && !hasMarker("stopped", lifecycle))
    }
    try await sendAgentResult(to: lifecycle)
    #expect(app.engine.holds.count == 1)
  }

  @Test(arguments: [false, true])
  func theAgentFinishingAfterEscEndsTheRun(reportedFirst: Bool) async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(to: lifecycle)
    if reportedFirst { try await sendAgentResult(to: lifecycle) }
    try await send("UserPromptSubmit", turn: "three", to: lifecycle)
    #expect(app.engine.holds.count == 1)
    try await send("Stop", turn: "three", background(), to: lifecycle)
    #expect(app.engine.holds.isEmpty && !hasMarker("interrupted", lifecycle))
    try await sendAgentResult(to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: ["stop", "stop and a tool result", "stopAll", "Claude's Stop"])
  func aHoldEndedBeforeEscStaysEnded(_ end: String) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    switch end {
    case "Claude's Stop": try await send("Stop", turn: "one", to: lifecycle)
    case "stopAll": _ = app.send(ControlRequest(action: .stopAll))
    default: app.engine.stop(id: try #require(app.engine.holds.first?.id))
    }
    if end == "stop and a tool result" { try await sendAgentResult(to: lifecycle) }
    try await send("Interrupt", turn: "two", Self.escape, to: lifecycle)
    #expect(!hasMarker("interrupted", lifecycle))
    app.engine.resumeAutomation()
    try await send("PostToolUse", turn: "three", Self.agent, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func aHoldTheUserEndedAfterEscStaysEnded() async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(to: lifecycle)
    try await sendAgentResult(to: lifecycle)
    app.engine.stop(id: try #require(app.engine.holds.first?.id))
    try await sendAgentResult(to: lifecycle)
    try await sendAgentResult(to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func dilatedStopAllAfterEscIsNotUndone() async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(to: lifecycle)
    _ = app.send(ControlRequest(action: .stopAll))
    try await sendAgentResult(to: lifecycle)
    #expect(!hasMarker("interrupted", lifecycle))
    app.engine.resumeAutomation()
    try await sendAgentResult(to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: ["UserPromptSubmit", "Stop", "StopFailure", "SessionEnd"])
  func aLaterEventForgetsTheInterruptedRun(_ event: String) async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(to: lifecycle)
    #expect(hasMarker("interrupted", lifecycle))
    try await send(event, turn: "three", to: lifecycle)
    #expect(!hasMarker("interrupted", lifecycle))
    // The new prompt's own hold, which the user then ends.
    if let id = app.engine.holds.first?.id { app.engine.stop(id: id) }
    try await sendAgentResult(to: lifecycle)
    try await sendAgentResult(to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func anAgentsResultAfterEscDoesNotOpenAClosedApp() async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(to: lifecycle)
    let closed = AgentLifecycle(
      stateDirectory: lifecycle.directory.deletingLastPathComponent(),
      quietTransport: { _ in throw AppConnectionUnavailable(text: "closed") },
      transport: { _ in
        Issue.record("Opened the app")
        return ControlResponse(ok: false)
      })
    await #expect(throws: AppConnectionUnavailable.self) {
      try await sendAgentResult(to: closed)
    }
    #expect(app.engine.holds.isEmpty && hasMarker("interrupted", lifecycle))
  }

  @Test func pruningRemovesAStaleInterruptedRun() async throws {
    let (app, lifecycle) = rig()
    try await pressEsc(to: lifecycle)
    lifecycle.pruneStale()
    #expect(hasMarker("interrupted", lifecycle))
    lifecycle.pruneStale(now: Date(timeIntervalSinceNow: AgentLifecycle.staleSeconds + 60))
    #expect(!hasMarker("interrupted", lifecycle))
    try await sendAgentResult(to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func aCodexInterruptStaysFinalForItsSubagents() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", tool: .codex, to: lifecycle)
    try await send("Interrupt", turn: "one", tool: .codex, to: lifecycle)
    #expect(!hasMarker("interrupted", lifecycle, tool: .codex))
    try await send("PostToolUse", turn: "one", Self.agent, tool: .codex, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: tools)
  func withoutATurnIDAStoppedTurnStaysStopped(_ tool: AgentHookTool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: nil, tool: tool, to: lifecycle)
    try await send("Stop", turn: nil, tool: tool, to: lifecycle)
    try await send("PostToolUse", turn: nil, tool: tool, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    #expect(!hasStoppedMarker(tool, lifecycle))
  }

  @Test func anOlderInstallNeedsRepairWhichAddsOnlyInterrupt() throws {
    let home = folders.url("claude-interrupt-")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    let file = home.appendingPathComponent("settings.json")
    let installation = AgentHookInstallation(
      settingsURL: file, executable: URL(fileURLWithPath: "/dilated"), tool: .claude)
    // What Dilated wrote before it knew Interrupt, beside a hook of the user's own.
    let handler: [String: Any] = [
      "type": "command", "command": #"exec '/dilated' agent claude-hook --pid "$PPID""#,
      "timeout": 10,
    ]
    var events: [String: [[String: Any]]] = [:]
    for event in [
      "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "StopFailure",
      "SessionEnd",
    ] {
      events[event] = [["hooks": [handler]]]
    }
    events["Notification"]?[0]["matcher"] =
      "permission_prompt|idle_prompt|elicitation|elicitation_dialog|elicitation_url_dialog"
    events["Stop"]?.insert(["hooks": [["type": "command", "command": "echo user"]]], at: 0)
    let older: [String: Any] = ["model": "keep", "hooks": events]
    try JSONSerialization.data(withJSONObject: older).write(to: file)
    #expect(try installation.health() == .drifted)

    try installation.install()
    #expect(try installation.health() == .installed)
    func read() throws -> [String: Any] {
      try #require(
        JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    }
    var repaired = try read()
    var hooks = try #require(repaired["hooks"] as? [String: Any])
    let added = try #require(hooks.removeValue(forKey: "Interrupt") as? [[String: Any]])
    #expect(added as NSArray == [["hooks": [handler]]] as NSArray)
    repaired["hooks"] = hooks
    #expect(repaired as NSDictionary == older as NSDictionary)

    try installation.remove()
    #expect(try installation.health() == .missing)
    #expect(
      try read() as NSDictionary == [
        "model": "keep",
        "hooks": ["Stop": [["hooks": [["type": "command", "command": "echo user"]]]]],
      ] as NSDictionary)
  }
}
