import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

/// Mirrors `find_unresolved_env_vars` in Grok Build's hook runner: a plain `$NAME` or `${NAME}` has
/// to be an environment variable, while a reference with a modifier is skipped.
private func plainVariables(in command: String) -> [String] {
  command.matches(of: /\$(?:[A-Za-z_][A-Za-z0-9_]*|\{[A-Za-z_][A-Za-z0-9_]*\})/)
    .map { String($0.output) }
}

private final class GrokApp: @unchecked Sendable {
  var engine = WakeEngine()
  var requests: [ControlRequest] = []
  func send(_ request: ControlRequest) -> ControlResponse {
    requests.append(request)
    return ControlRouter.handle(request, engine: &engine)
  }
}

struct GrokHookTests {
  private let folders = TestFolders()

  private func hooks(executable: String = "dilated") throws -> AgentHookInstallation {
    let home = folders.url("grok-hooks-")
    let file = home.appendingPathComponent(".grok/hooks/dilated.json")
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    return AgentHookInstallation(
      settingsURL: file, executable: home.appendingPathComponent(executable), tool: .grok)
  }

  private func handlers(_ file: URL) throws -> [String: [String]] {
    let root = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    let events = try #require(root["hooks"] as? [String: [[String: Any]]])
    return events.mapValues { groups in
      groups.flatMap { $0["hooks"] as? [[String: Any]] ?? [] }
        .compactMap { $0["command"] as? String }
    }
  }

  private func parse(_ fields: [String: Any]) throws -> AgentCommand {
    try AgentHookInput.command(
      data: JSONSerialization.data(
        withJSONObject: ["sessionId": "run"].merging(fields) { _, new in new }),
      pid: 42, tool: .grok, environment: ["GROK_SESSION_ID": "run"])
  }

  @Test func commandPassesGrokCheckAndGivesTheShellsParent() throws {
    #expect(plainVariables(in: #"a "$PPID" ${HOME}"#) == ["$PPID", "${HOME}"])
    #expect(plainVariables(in: #"a "${PPID:-}""#).isEmpty)
    let installation = try hooks(executable: "stub's tool")
    let stub = installation.executable
    try Data("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$0.arguments\"\n".utf8).write(to: stub)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: stub.path)
    try installation.install()
    let commands = Set(try handlers(installation.settingsURL).values.joined())
    #expect(commands.count == 1)
    let command = try #require(commands.first)
    #expect(plainVariables(in: command).isEmpty)
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", command]
    shell.environment = [:]
    try shell.run()
    shell.waitUntilExit()
    #expect(shell.terminationStatus == 0)
    let arguments = try String(contentsOfFile: stub.path + ".arguments", encoding: .utf8)
    #expect(
      arguments.split(separator: "\n", omittingEmptySubsequences: false) == [
        "agent", "grok-hook", "--pid", "\(ProcessInfo.processInfo.processIdentifier)", "",
      ])
  }

  @Test(arguments: [true, false])
  func earlierInstallIsRepairedOrRemoved(repair: Bool) throws {
    let installation = try hooks()
    let file = installation.settingsURL
    let old =
      "'\(installation.executable.path)' agent grok-hook --pid \"$PPID\" >/dev/null 2>&1 || :"
    let custom = ["type": "command", "command": "echo \"$HOME\""]
    var events: [String: [[String: Any]]] = [:]
    for event in [
      "UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "Stop", "StopFailure", "SessionEnd",
    ] {
      events[event] = [["hooks": [["type": "command", "command": old, "timeout": 10]]]]
    }
    events["Stop"]?.insert(["hooks": [custom]], at: 0)
    events["Notification"] = [["hooks": [custom]]]
    try JSONSerialization.data(withJSONObject: ["hooks": events]).write(to: file)
    #expect(try installation.health() == .drifted)
    if repair {
      try installation.install()
      #expect(try installation.health() == .installed)
      let repaired = try handlers(file)
      #expect(repaired.count == AgentHookTool.grok.events.count)
      for (event, commands) in repaired {
        let ours = commands.filter { $0.contains(" agent grok-hook ") }
        #expect(ours.count == 1, "\(event)")
        #expect(ours.first?.contains(#"--pid "${PPID:-}""#) == true, "\(event)")
        #expect(commands.count == (["Stop", "Notification"].contains(event) ? 2 : 1), "\(event)")
      }
    }
    try installation.remove()
    #expect(try installation.health() == .missing)
    #expect(
      try handlers(file) == ["Stop": ["echo \"$HOME\""], "Notification": ["echo \"$HOME\""]])
  }

  @Test func onlyGrokOwnsTheNewPidForm() throws {
    let file = folders.url("claude-settings-")
    let claude = AgentHookInstallation(
      settingsURL: file, executable: URL(fileURLWithPath: "/dilated"), tool: .claude)
    let text = #"exec '/dilated' agent claude-hook --pid "${PPID:-}""#
    try JSONSerialization.data(withJSONObject: [
      "hooks": ["Stop": [["hooks": [["type": "command", "command": text]]]]]
    ]).write(to: file)
    #expect(try claude.health() == .missing)
  }

  @Test(arguments: ["permission_prompt", "elicitation_dialog"])
  func promptsReportWaiting(_ kind: String) throws {
    let command = try parse(["hookEventName": "notification", "notificationType": kind])
    #expect(command.verb == .renew && command.waiting && command.pid == 42)
  }

  @Test func idleNotificationEndsTheRun() throws {
    let command = try parse(["hookEventName": "notification", "notificationType": "idle_prompt"])
    #expect(command.verb == .end && !command.waiting && command.pid == nil && command.turn == nil)
  }

  @Test(arguments: [
    ["notificationType": "auth_success"], ["notificationType": "elicitation"],
    ["notificationType": ""], ["notification_type": "permission_prompt"],
    ["notification_type": "idle_prompt"],
  ])
  func otherNotificationsAreRejected(_ fields: [String: String]) {
    #expect(throws: (any Error).self) {
      try parse(fields.merging(["hookEventName": "notification"]) { _, new in new })
    }
  }

  @Test(arguments: [
    "user_prompt_submit", "post_tool_use", "post_tool_use_failure", "notification", "stop",
    "stop_failure", "stop_cancelled", "session_end",
  ])
  func subagentEventsAreRejected(_ event: String) throws {
    var fields = ["hookEventName": event, "notificationType": "permission_prompt"]
    fields["subagentType"] = ""
    #expect(throws: Never.self) { try parse(fields) }
    fields["subagentType"] = "explore"
    #expect(throws: (any Error).self) { try parse(fields) }
  }

  @Test func turnComesFromAUsablePromptID() throws {
    func turn(_ value: Any) throws -> String? {
      try parse(["hookEventName": "user_prompt_submit", "promptId": value]).turn
    }
    #expect(try turn("turn/1 ü") == "turn/1 ü")
    #expect(try turn(String(repeating: "a", count: 128)) == String(repeating: "a", count: 128))
    #expect(try turn(String(repeating: "a", count: 129)) == nil)
    #expect(try turn("") == nil)
    #expect(try turn(7) == nil)
    #expect(try turn(NSNull()) == nil)
    let other = try AgentHookInput.command(
      data: Data(
        #"{"hook_event_name":"UserPromptSubmit","session_id":"run","promptId":"one"}"#.utf8),
      pid: 42, tool: .codex)
    #expect(other.turn == nil)
  }

  private func rig() -> (GrokApp, AgentLifecycle) {
    let app = GrokApp()
    return (app, AgentLifecycle(stateDirectory: folders.url("grok-turns-")) { app.send($0) })
  }

  @discardableResult
  private func send(
    _ event: String, turn: String?, kind: String? = nil, to lifecycle: AgentLifecycle
  ) async throws -> ControlResponse {
    var fields = ["hookEventName": event]
    fields["promptId"] = turn
    fields["notificationType"] = kind
    return try await lifecycle.run(parse(fields))
  }

  @Test(arguments: ["stop_cancelled", "stop", "stop_failure", "session_end"])
  func lateEndOfAnOlderTurnKeepsTheHold(_ event: String) async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    // The second begin renews the existing hold and takes over its turn.
    try await send("user_prompt_submit", turn: "two", to: lifecycle)
    let asked = app.requests.count
    let late = try await send(event, turn: "one", to: lifecycle)
    #expect(late.ok && late.message == "A newer turn holds this run.")
    #expect(app.requests.count == asked && app.engine.holds.count == 1)
    let ended = try await send(event, turn: "two", to: lifecycle)
    #expect(ended.ok && ended.message == "Released.")
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: [("one", String?.none), (nil, "one"), (nil, nil), ("one", "one")])
  func endReleasesUnlessBothTurnsDiffer(_ begun: String?, _ ended: String?) async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: begun, to: lifecycle)
    try await send("stop", turn: ended, to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func aBeginWithoutATurnForgetsTheOldOne() async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    try await send("user_prompt_submit", turn: nil, to: lifecycle)
    let command = try parse(["hookEventName": "stop"])
    #expect(lifecycle.currentRecord(for: command)?.turn == nil)
    try await send("stop", turn: "two", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func renewalsKeepTheTurn() async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    try await send("post_tool_use", turn: "other", to: lifecycle)
    // What the detached renewer sends: a renew with no turn of its own.
    let renewer = AgentCommand(verb: .renew, agent: "grok", run: "run", json: false)
    #expect(try await lifecycle.run(renewer).ok)
    #expect(lifecycle.currentRecord(for: renewer)?.turn == "one")
    try await send("stop_cancelled", turn: "other", to: lifecycle)
    #expect(app.engine.holds.count == 1)
  }

  @Test func lateEventsOfAnOlderTurnLeaveTheNewTurnAlone() async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    try await send("user_prompt_submit", turn: "two", to: lifecycle)
    let asked = app.requests.count
    try await send("notification", turn: "one", kind: "permission_prompt", to: lifecycle)
    #expect(app.requests.count == asked)
    #expect(app.requests.last?.agentPhase == .working)
    try await send("notification", turn: "two", kind: "permission_prompt", to: lifecycle)
    #expect(app.requests.last?.agentPhase == .waiting)
    for event in ["post_tool_use", "post_tool_use_failure"] {
      try await send(event, turn: "one", to: lifecycle)
    }
    #expect(app.requests.count == asked + 1)
    #expect(app.requests.last?.agentPhase == .waiting)
    // An event with no turn ID keeps working.
    try await send("post_tool_use", turn: nil, to: lifecycle)
    #expect(app.requests.last?.agentPhase == .working)
  }

  /// Another tool's Stop hook can block, and Grok then continues the turn with no new prompt.
  @Test(arguments: ["post_tool_use", "post_tool_use_failure"])
  func aToolEventAfterStopHoldsAgainForTheSameTurn(_ event: String) async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    // Grok allows eight blocked stops, some with no tool call between them.
    for _ in 1...8 {
      try await send("stop", turn: "one", to: lifecycle)
      try await send("stop", turn: "one", to: lifecycle)
      #expect(app.engine.holds.isEmpty)
      #expect(try await send(event, turn: "one", to: lifecycle).ok)
      #expect(app.engine.holds.count == 1)
    }
    try await send("stop", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(
    arguments: [
      ("stop_cancelled", "one"), ("stop_failure", "one"), ("session_end", nil),
      ("user_prompt_submit", "two"), ("notification", nil),
    ] as [(String, String?)])
  func aLaterEventForgetsTheStoppedTurn(_ event: String, _ turn: String?) async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    try await send("stop", turn: "one", to: lifecycle)
    try await send(
      event, turn: turn, kind: event == "notification" ? "idle_prompt" : nil, to: lifecycle)
    if event == "user_prompt_submit" {
      let file = lifecycle.directory.appendingPathComponent("grok.run.stopped")
      #expect(!FileManager.default.fileExists(atPath: file.path))
      try await send("stop_cancelled", turn: turn, to: lifecycle)
    }
    try await send("post_tool_use", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: ["stop_cancelled", "stop_failure"])
  func aTurnThatFailsAfterHoldingAgainStaysEnded(_ event: String) async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    try await send("stop", turn: "one", to: lifecycle)
    try await send("post_tool_use", turn: "one", to: lifecycle)
    #expect(app.engine.holds.count == 1)
    try await send(event, turn: "one", to: lifecycle)
    try await send("post_tool_use", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func onlyTheStoppedTurnCanHoldAgain() async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    try await send("stop", turn: "one", to: lifecycle)
    try await send("post_tool_use", turn: "zero", to: lifecycle)
    try await send("post_tool_use", turn: nil, to: lifecycle)
    try await send("notification", turn: "one", kind: "permission_prompt", to: lifecycle)
    // A late end of an older turn doesn't forget it.
    try await send("stop_cancelled", turn: "zero", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
    try await send("post_tool_use", turn: "one", to: lifecycle)
    #expect(app.engine.holds.count == 1)
  }

  @Test(arguments: ["session_end", "notification"])
  func aLateEndOfAnOlderTurnKeepsTheStoppedTurn(_ event: String) async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    try await send("stop", turn: "one", to: lifecycle)
    try await send(
      event, turn: "zero", kind: event == "notification" ? "idle_prompt" : nil, to: lifecycle)
    try await send("post_tool_use", turn: "one", to: lifecycle)
    #expect(app.engine.holds.count == 1)
  }

  /// A file replaced between the listing and the lock is read again, not judged by the listing.
  @Test(arguments: ["grok.run.stopped", "grok.run.json"])
  func pruningReadsTheAgeAgainInsideTheLock(_ name: String) async throws {
    var (_, lifecycle) = rig()
    try FileManager.default.createDirectory(
      at: lifecycle.directory, withIntermediateDirectories: true)
    let file = lifecycle.directory.appendingPathComponent(name)
    let data = try WireJSON.encode(
      AgentRunRecord(holdID: UUID(), lastRenew: Date(timeIntervalSince1970: 1000)))
    try data.write(to: file)
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: file.path)
    lifecycle.beforePruneLock = { try? data.write(to: $0) }
    lifecycle.pruneStale()
    #expect(FileManager.default.fileExists(atPath: file.path))
  }

  @Test(arguments: [true, false])
  func aHoldTheUserStoppedStaysStopped(beforeStop: Bool) async throws {
    let (app, lifecycle) = rig()
    try await send("user_prompt_submit", turn: "one", to: lifecycle)
    if !beforeStop {
      try await send("stop", turn: "one", to: lifecycle)
      try await send("post_tool_use", turn: "one", to: lifecycle)
    }
    app.engine.stop(id: try #require(app.engine.holds.first?.id))
    if beforeStop { try await send("stop", turn: "one", to: lifecycle) }
    try await send("post_tool_use", turn: "one", to: lifecycle)
    try await send("post_tool_use", turn: "one", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }

  @Test func recordsStayReadableAcrossVersionsAndWithinTheLimit() async throws {
    let old = Data(
      #"{"holdID":"6F1C2B9E-6C57-4E0B-9C7A-3B1F0D9E2A11","lastRenew":1800000000}"#.utf8)
    #expect(try WireJSON.decode(AgentRunRecord.self, from: old).turn == nil)
    let (app, lifecycle) = rig()
    // Control characters are the longest escaping a turn can get.
    let turn = String(repeating: "\u{1}", count: 128)
    try await send("user_prompt_submit", turn: turn, to: lifecycle)
    let command = try parse(["hookEventName": "stop"])
    #expect(lifecycle.currentRecord(for: command)?.turn == turn)
    let record = lifecycle.directory.appendingPathComponent("grok.run.json")
    #expect(try Data(contentsOf: record).count <= 4096)
    // A record saved before turns existed ends as before.
    var saved = try WireJSON.decode(AgentRunRecord.self, from: Data(contentsOf: record))
    saved.turn = nil
    try WireJSON.encode(saved).write(to: record)
    try await send("stop", turn: "two", to: lifecycle)
    #expect(app.engine.holds.isEmpty)
  }
}
