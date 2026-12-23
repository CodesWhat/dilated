import Foundation

public enum AgentHookTool: String, CaseIterable, Sendable {
  case claude, codex, opencode, gemini, copilot, cursor

  public var title: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .opencode: "OpenCode"
    case .gemini: "Gemini CLI"
    case .copilot: "Copilot CLI"
    case .cursor: "Cursor"
    }
  }
  public var commandName: String { rawValue + "-hook" }
  public var settingsPath: String? {
    switch self {
    case .claude: ".claude/settings.json"
    case .codex: ".codex/hooks.json"
    case .opencode: nil
    case .gemini: ".gemini/settings.json"
    case .copilot: ".copilot/hooks/dilated.json"
    case .cursor: ".cursor/hooks.json"
    }
  }
  var usesFlatHooks: Bool { self == .copilot || self == .cursor }
  var commandField: String { self == .copilot ? "bash" : "command" }
  var timeoutField: String { self == .copilot ? "timeoutSec" : "timeout" }
  static let waitingNotifications = [
    "permission_prompt", "idle_prompt", "elicitation", "elicitation_dialog",
    "elicitation_url_dialog",
  ]
  static let copilotWaitingNotifications = ["permission_prompt", "elicitation_dialog"]
  var events: [String] {
    switch self {
    case .claude:
      [
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "StopFailure",
        "SessionEnd",
      ]
    case .codex:
      [
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "PermissionRequest", "Stop", "Interrupt",
        "SessionEnd",
      ]
    case .opencode:
      [
        "UserPromptSubmit", "PreToolUse", "PromptWaiting", "PromptReplied", "Stop", "StopFailure",
        "SessionEnd",
      ]
    case .gemini: ["BeforeAgent", "AfterTool", "Notification", "AfterAgent", "SessionEnd"]
    case .copilot: ["UserPromptSubmit", "PostToolUse", "notification", "Stop", "SessionEnd"]
    case .cursor: ["beforeSubmitPrompt", "postToolUse", "stop", "sessionEnd"]
    }
  }
  func matcher(for event: String) -> String? {
    switch (self, event) {
    case (.claude, "Notification"): Self.waitingNotifications.joined(separator: "|")
    case (.gemini, "Notification"): "ToolPermission"
    case (.copilot, "notification"): Self.copilotWaitingNotifications.joined(separator: "|")
    default: nil
    }
  }
  func timeout(for event: String) -> Int {
    if self == .gemini { return event == "SessionEnd" ? 3_000 : 10_000 }
    if self == .copilot && event == "SessionEnd" { return 1 }
    return self == .codex && ["Interrupt", "SessionEnd"].contains(event) ? 3 : 10
  }
}
