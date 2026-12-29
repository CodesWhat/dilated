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

/// Payloads take the shape Claude Code 2.1.358 sends.
struct ClaudeHookTurnTests {
  private let folders = TestFolders()

  private func parse(_ event: String, turn: String?, _ fields: [String: Any] = [:]) throws
    -> AgentCommand
  {
    var input: [String: Any] = ["session_id": "run", "hook_event_name": event]
    input["prompt_id"] = turn
    input.merge(fields) { _, new in new }
    return try AgentHookInput.command(
      data: JSONSerialization.data(withJSONObject: input), pid: 42, tool: .claude, environment: [:])
  }

  private func rig() -> (ClaudeApp, AgentLifecycle) {
    let app = ClaudeApp()
    return (app, AgentLifecycle(stateDirectory: folders.url("claude-turns-")) { app.send($0) })
  }

  @discardableResult
  private func send(
    _ event: String, turn: String?, _ fields: [String: Any] = [:], to lifecycle: AgentLifecycle
  ) async throws -> ControlResponse {
    try await lifecycle.run(parse(event, turn: turn, fields))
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

  @Test func turnComesFromAUsablePromptID() throws {
    func turn(_ value: Any) throws -> String? {
      try parse("UserPromptSubmit", turn: nil, ["prompt_id": value]).turn
    }
    #expect(try turn("one") == "one")
    #expect(try turn(String(repeating: "a", count: 128)) == String(repeating: "a", count: 128))
    #expect(try turn(String(repeating: "a", count: 129)) == nil)
    #expect(try turn("") == nil)
    #expect(try turn(7) == nil)
    #expect(try turn(NSNull()) == nil)
  }

  @Test func aTurnThatContinuesAfterStopIsHeldAgain() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    for active in [false, true, true] {
      try await send("Stop", turn: "one", ["stop_hook_active": active], to: lifecycle)
      #expect(app.engine.holds.isEmpty)
      try await send("PreToolUse", turn: "one", to: lifecycle)
      #expect(app.engine.holds.isEmpty)
      #expect(try await send("PostToolUse", turn: "one", to: lifecycle).ok)
      #expect(app.engine.holds.count == 1)
    }
    try await send("Stop", turn: "one", ["stop_hook_active": true], to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func onlyAToolResultOfTheStoppedTurnHoldsAgain() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    try await send("Stop", turn: "one", to: lifecycle)
    try await send("PostToolUse", turn: "zero", to: lifecycle)
    try await send("PostToolUse", turn: nil, to: lifecycle)
    try await send("PreToolUse", turn: "one", to: lifecycle)
    try await send(
      "Notification", turn: "one", ["notification_type": "idle_prompt"], to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func aNewPromptClearsTheStoppedTurn() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    try await send("Stop", turn: "one", to: lifecycle)
    try await send("UserPromptSubmit", turn: "two", to: lifecycle)
    let marker = lifecycle.directory.appendingPathComponent("claude.run.stopped")
    #expect(!FileManager.default.fileExists(atPath: marker.path))
    try await send("Interrupt", turn: "two", to: lifecycle)
    try await send("PostToolUse", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: [true, false])
  func aHoldTheUserEndedStaysEnded(beforeStop: Bool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    if !beforeStop {
      try await send("Stop", turn: "one", to: lifecycle)
      try await send("PostToolUse", turn: "one", to: lifecycle)
    }
    app.engine.stop(id: try #require(app.engine.holds.first?.id))
    if beforeStop { try await send("Stop", turn: "one", to: lifecycle) }
    try await send("PostToolUse", turn: "one", to: lifecycle)
    try await send("PostToolUse", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func dilatedStopAfterTheTurnStoppedIsNotUndone() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    try await send("Stop", turn: "one", to: lifecycle)
    _ = app.send(ControlRequest(action: .stopAll))
    try await send("PostToolUse", turn: "one", to: lifecycle)
    app.engine.resumeAutomation()
    try await send("PostToolUse", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func anUnexpectedPromptIDStillRenewsAndStops() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    let asked = app.requests.count
    try await send("PostToolUse", turn: "other", to: lifecycle)
    #expect(app.requests.count == asked + 1)
    try await send(
      "Notification", turn: "other", ["notification_type": "permission_prompt"], to: lifecycle)
    #expect(app.requests.last?.agentPhase == .waiting)
    try await send("Stop", turn: "other", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    // Stop named the turn, so its continuation is held again.
    try await send("PostToolUse", turn: "other", to: lifecycle)
    #expect(app.engine.holds.count == 1)
    try await send("Stop", turn: "other", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(
    arguments: ["Interrupt", "StopFailure", "SessionEnd"], ["one", "other", String?.none])
  func everyOtherEndForgetsTheStoppedTurn(_ event: String, _ turn: String?) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    try await send("Stop", turn: "one", to: lifecycle)
    try await send(event, turn: turn, to: lifecycle)
    try await send("PostToolUse", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: [false, true])
  func anInterruptEndsTheHoldForGood(continued: Bool) async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: "one", to: lifecycle)
    if continued {
      try await send("Stop", turn: "one", to: lifecycle)
      try await send("PostToolUse", turn: "one", to: lifecycle)
    }
    #expect(app.engine.holds.count == 1)
    let interrupt = try parse(
      "Interrupt", turn: "one", ["source": "user", "reason": "stop", "via": "terminal"])
    #expect(interrupt.verb == .end && interrupt.pid == nil)
    #expect(try await lifecycle.run(interrupt).ok)
    #expect(app.engine.holds.isEmpty)
    try await send("PostToolUse", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func withoutAPromptIDAStoppedTurnStaysStopped() async throws {
    let (app, lifecycle) = rig()
    try await send("UserPromptSubmit", turn: nil, to: lifecycle)
    try await send("Stop", turn: nil, to: lifecycle)
    try await send("PostToolUse", turn: nil, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    let marker = lifecycle.directory.appendingPathComponent("claude.run.stopped")
    #expect(!FileManager.default.fileExists(atPath: marker.path))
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
