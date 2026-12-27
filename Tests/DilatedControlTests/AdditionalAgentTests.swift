import Foundation
import Testing

@testable import DilatedControl

struct AdditionalAgentTests {
  @Test(arguments: [AgentHookTool.gemini, .copilot, .cursor, .grok])
  func installRepairAndRemove(_ tool: AgentHookTool) throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let path = try #require(tool.settingsPath)
    let file = home.appendingPathComponent(path)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    let event = tool == .cursor ? "sessionEnd" : "SessionEnd"
    let key = tool == .copilot ? "bash" : "command"
    let custom = ["type": "command", key: "echo custom"]
    let group: [String: Any] = tool.usesFlatHooks ? custom : ["hooks": [custom]]
    var seed: [String: Any] = ["extra": 42, "hooks": [event: [group]]]
    if tool.usesFlatHooks { seed["version"] = 1 }
    try JSONSerialization.data(withJSONObject: seed).write(to: file)
    let first = AgentHookInstallation(
      settingsURL: file, executable: home.appendingPathComponent("missing ' tool"), tool: tool)
    try first.install()
    let installed = try Data(contentsOf: file)
    try first.install()
    #expect(try Data(contentsOf: file) == installed)
    let root = try #require(JSONSerialization.jsonObject(with: installed) as? [String: Any])
    let hooks = try #require(root["hooks"] as? [String: [[String: Any]]])
    let entry = try #require(hooks[event]?.last)
    let handler = (entry["hooks"] as? [[String: Any]])?.first ?? entry
    let command = try #require(handler[key] as? String)
    #expect(
      handler[tool == .copilot ? "timeoutSec" : "timeout"] as? Int
        == (tool == .gemini ? 3000 : tool == .copilot ? 1 : 10))
    if tool == .grok {
      let quoted = first.executable.path.replacingOccurrences(of: "'", with: "'\"'\"'")
      #expect(command == "'\(quoted)' agent grok-hook --pid \"${PPID:-}\" >/dev/null 2>&1 || :")
      #expect(root["version"] == nil)
      #expect(
        Set(hooks.keys) == [
          "UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "Notification", "Stop",
          "StopFailure", "StopCancelled", "SessionEnd",
        ])
      let matchers = hooks.mapValues { $0.compactMap { $0["matcher"] as? String } }
      #expect(
        matchers.filter { !$0.value.isEmpty } == [
          "Notification": ["permission_prompt|elicitation_dialog|idle_prompt"]
        ])
    }
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/sh")
    shell.arguments = ["-c", command]
    let output = Pipe()
    shell.standardOutput = output
    shell.standardError = output
    try shell.run()
    shell.waitUntilExit()
    #expect(shell.terminationStatus == 0)
    #expect(
      output.fileHandleForReading.readDataToEndOfFile()
        == Data((tool == .copilot || tool == .grok ? "" : "{}\n").utf8))
    let moved = AgentHookInstallation(
      settingsURL: file, executable: home.appendingPathComponent("moved"), tool: tool)
    #expect(try moved.health() == .drifted)
    try moved.install()
    #expect(try moved.health() == .installed)
    try moved.remove()
    let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
    #expect(restored == NSDictionary(dictionary: seed))
    // A file that held only Dilated's hooks stays, with an empty "hooks" object.
    if tool == .grok {
      try FileManager.default.removeItem(at: file)
      try moved.install()
      try moved.remove()
      let empty = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
      #expect(empty == ["hooks": [String: Any]()])
    }
    let invalid = Data((tool.usesFlatHooks ? #"{"version":2}"# : #"{"hooks":[]}"#).utf8)
    try invalid.write(to: file)
    #expect(throws: (any Error).self) { try moved.install() }
    #expect(try Data(contentsOf: file) == invalid)
  }

  @Test func claudeRejectsCursorPayloads() throws {
    func parse(_ tool: AgentHookTool, _ fields: [String: String]) throws -> AgentCommand {
      try AgentHookInput.command(
        data: JSONSerialization.data(withJSONObject: fields), pid: 42, tool: tool)
    }
    var claude = ["hook_event_name": "UserPromptSubmit", "session_id": "run"]
    #expect(try parse(.claude, claude).run == "run")
    claude["cursor_version"] = "1.0"
    #expect(throws: (any Error).self) { try parse(.claude, claude) }
    let cursor = [
      "hook_event_name": "beforeSubmitPrompt", "conversation_id": "run", "cursor_version": "1.0",
    ]
    #expect(try parse(.cursor, cursor).run == "run")
  }

  @Test(arguments: [
    ("UserPromptSubmit", AgentCommand.Verb.begin), ("PostToolUse", .renew),
    ("PostToolUseFailure", .renew), ("Stop", .end), ("StopFailure", .end), ("StopCancelled", .end),
    ("SessionEnd", .end),
  ])
  func grokEvents(_ event: String, _ verb: AgentCommand.Verb) throws {
    var snake = ""
    for character in event {
      if character.isUppercase, !snake.isEmpty { snake += "_" }
      snake += character.lowercased()
    }
    let camel = event.prefix(1).lowercased() + event.dropFirst()
    for name in [event, camel, snake, snake.replacingOccurrences(of: "_", with: "-")] {
      let command = try AgentHookInput.command(
        data: JSONSerialization.data(withJSONObject: ["hookEventName": name, "sessionId": "run"]),
        pid: 42, tool: .grok, environment: ["GROK_SESSION_ID": "run"])
      #expect(command.verb == verb && command.agent == "grok" && command.run == "run")
      #expect(!command.waiting)
    }
  }

  @Test(arguments: [
    ["hookEventName": "UserPromptSubmit"],
    ["hookEventName": "UserPromptSubmit", "sessionId": ""],
    ["hookEventName": "UserPromptSubmit", "session_id": "run"],
    ["hook_event_name": "UserPromptSubmit", "sessionId": "run"],
    ["hookEventName": "PreToolUse", "sessionId": "run"],
    ["hookEventName": "Notification", "sessionId": "run"],
  ])
  func grokRejects(_ fields: [String: String]) {
    #expect(throws: (any Error).self) {
      try AgentHookInput.command(
        data: JSONSerialization.data(withJSONObject: fields), pid: 42, tool: .grok)
    }
  }

  @Test func claudeRejectsGrokCalls() throws {
    func parse(
      _ tool: AgentHookTool, _ fields: [String: String], _ environment: [String: String]
    ) throws -> AgentCommand {
      try AgentHookInput.command(
        data: JSONSerialization.data(withJSONObject: fields), pid: 42, tool: tool,
        environment: environment)
    }
    let claude = ["hook_event_name": "UserPromptSubmit", "session_id": "run"]
    let grok = ["GROK_SESSION_ID": "run", "GROK_HOOK_EVENT": "user_prompt_submit"]
    #expect(try parse(.claude, claude, [:]).run == "run")
    #expect(try parse(.claude, claude, ["GROK_HOOK_EVENT": ""]).run == "run")
    // Claude Code started from Grok's shell, not called by Grok.
    let shell = ["GROK_SESSION_ID": "other", "GROK_AGENT": "1"]
    #expect(try parse(.claude, claude, shell).run == "run")
    #expect(throws: (any Error).self) { try parse(.claude, claude, grok) }
    var payload = claude
    payload["hookEventName"] = "user_prompt_submit"
    #expect(throws: (any Error).self) { try parse(.claude, payload, [:]) }
    let cursor = ["hook_event_name": "beforeSubmitPrompt", "conversation_id": "run"]
    #expect(try parse(.cursor, cursor, grok).run == "run")
  }

  @Test func nativeEventIdentities() throws {
    func parse(_ tool: AgentHookTool, _ fields: [String: String]) throws -> AgentCommand {
      try AgentHookInput.command(
        data: JSONSerialization.data(withJSONObject: fields), pid: 42, tool: tool)
    }
    for (tool, key, kind) in [
      (AgentHookTool.gemini, "session_id", "ToolPermission"),
      (.copilot, "sessionId", "permission_prompt"), (.copilot, "sessionId", "elicitation_dialog"),
    ] {
      var input = [key: "run", "hook_event_name": "Notification", "notification_type": kind]
      let command = try parse(tool, input)
      #expect(command.waiting && command.run == "run")
      input["notification_type"] = "unknown"
      #expect(throws: (any Error).self) { try parse(tool, input) }
    }
    #expect(
      try parse(.cursor, ["hook_event_name": "sessionEnd", "session_id": "run"]).run == "run")
    #expect(throws: (any Error).self) {
      try parse(.cursor, ["hook_event_name": "stop", "generation_id": "run"])
    }
    #expect(throws: (any Error).self) {
      try parse(.gemini, ["hook_event_name": "BeforeAgent", "session_id": "../bad"])
    }
  }
}
