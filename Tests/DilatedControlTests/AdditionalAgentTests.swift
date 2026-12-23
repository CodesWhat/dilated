import Foundation
import Testing

@testable import DilatedControl

struct AdditionalAgentTests {
  @Test(arguments: [AgentHookTool.gemini, .copilot, .cursor])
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
    let group: [String: Any] = tool == .gemini ? ["hooks": [custom]] : custom
    var seed: [String: Any] = ["extra": 42, "hooks": [event: [group]]]
    if tool != .gemini { seed["version"] = 1 }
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
        == Data((tool == .copilot ? "" : "{}\n").utf8))
    let moved = AgentHookInstallation(
      settingsURL: file, executable: home.appendingPathComponent("moved"), tool: tool)
    #expect(try moved.health() == .drifted)
    try moved.install()
    #expect(try moved.health() == .installed)
    try moved.remove()
    let restored = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? NSDictionary
    #expect(restored == NSDictionary(dictionary: seed))
    let invalid = Data((tool == .gemini ? #"{"hooks":[]}"# : #"{"version":2}"#).utf8)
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
