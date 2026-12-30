import Foundation
import Testing

@testable import DilatedControl

struct AgentAdapterTests {
  @Test func codexConfigurationPreservesExistingHooksAndUsesInterruptTimeout() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "adapter-config-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let url = directory.appendingPathComponent("hooks.json")
    let original = Data(
      #"{"description":"keep","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo user"}]}]}}"#
        .utf8)
    try original.write(to: url)
    let installation = AgentHookInstallation(
      settingsURL: url,
      executable: URL(fileURLWithPath: "/Applications/Dilated's App.app/Contents/MacOS/dilated"),
      tool: .codex)
    try installation.install()
    #expect(try installation.health() == .installed)
    let root = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    let hooks = try #require(root["hooks"] as? [String: [[String: Any]]])
    #expect(
      Set(hooks.keys)
        == Set([
          "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop", "Interrupt",
          "SessionEnd",
        ]))
    for event in ["Interrupt", "SessionEnd"] {
      let handlers = try #require(hooks[event]?.first?["hooks"] as? [[String: Any]])
      #expect(handlers.first?["timeout"] as? Int == 3)
      #expect((handlers.first?["command"] as? String)?.contains("codex-hook") == true)
    }
    let installed = try Data(contentsOf: url)
    try installation.install()
    #expect(try Data(contentsOf: url) == installed)
    try installation.remove()
    #expect(
      (try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? NSDictionary)
        == (try JSONSerialization.jsonObject(with: original) as? NSDictionary))
  }

  @Test func interruptIsSpecificToCodexAndClaudeAndEndHasNoPid() throws {
    let data = Data(#"{"session_id":"run1","hook_event_name":"Interrupt"}"#.utf8)
    for tool in [AgentHookTool.codex, .claude] {
      let command = try AgentHookInput.command(data: data, pid: 42, tool: tool)
      #expect(command.verb == .end && command.agent == tool.rawValue && command.pid == nil)
    }
    #expect(throws: (any Error).self) {
      try AgentHookInput.command(data: data, pid: 42, tool: .gemini)
    }
  }

  @Test func codexPermissionRequestWaitsUntilToolCompletes() throws {
    let fixtures: [(String, AgentCommand.Verb, Bool)] = [
      ("UserPromptSubmit", .begin, false), ("PermissionRequest", .renew, true),
      ("PostToolUse", .renew, false), ("Stop", .end, false),
    ]
    for (event, verb, waiting) in fixtures {
      let data = try JSONSerialization.data(withJSONObject: [
        "session_id": "codex-run", "hook_event_name": event,
      ])
      let command = try AgentHookInput.command(data: data, pid: 42, tool: .codex)
      #expect(command.run == "codex-run" && command.verb == verb && command.waiting == waiting)
      #expect(command.decidedByHook && command.pid == (verb == .end ? nil : 42))
    }
  }

  @Test func openCodePromptEventsMapToWaitingAndWorking() throws {
    let fixtures: [(String, AgentCommand.Verb, Bool)] = [
      ("UserPromptSubmit", .begin, false), ("PromptWaiting", .renew, true),
      ("PromptReplied", .renew, false), ("Stop", .end, false),
    ]
    for (event, verb, waiting) in fixtures {
      let data = try JSONSerialization.data(withJSONObject: [
        "session_id": "ses_123", "hook_event_name": event,
      ])
      let command = try AgentHookInput.command(data: data, pid: 42, tool: .opencode)
      #expect(command.run == "ses_123" && command.verb == verb && command.waiting == waiting)
      #expect(command.decidedByHook && command.pid == (verb == .end ? nil : 42))
    }
  }
}
