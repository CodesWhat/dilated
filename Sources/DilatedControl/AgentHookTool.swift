import Foundation

public enum AgentHookTool: String, CaseIterable, Sendable {
  case claude, codex, opencode

  public var title: String {
    switch self {
    case .claude: "Claude Code"
    case .codex: "Codex"
    case .opencode: "OpenCode"
    }
  }
  public var commandName: String { rawValue + "-hook" }
  static let waitingNotifications = [
    "permission_prompt", "idle_prompt", "elicitation", "elicitation_dialog",
    "elicitation_url_dialog",
  ]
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
    }
  }
  func matcher(for event: String) -> String? {
    self == .claude && event == "Notification"
      ? Self.waitingNotifications.joined(separator: "|") : nil
  }
  func timeout(for event: String) -> Int {
    self == .codex && ["Interrupt", "SessionEnd"].contains(event) ? 3 : 10
  }
}
