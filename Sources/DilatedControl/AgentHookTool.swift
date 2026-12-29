import Foundation

public enum AgentHookTool: String, CaseIterable, Sendable {
  case claude, codex, opencode, gemini, antigravity, copilot, cursor, grok

  public var title: String {
    switch self {
    case .claude: "Claude Code"  // not localized: product name
    case .codex: "Codex"  // not localized: product name
    case .opencode: "OpenCode"  // not localized: product name
    case .gemini: "Gemini CLI"  // not localized: product name
    case .antigravity: "Antigravity"  // not localized: product name
    case .copilot: "Copilot CLI"  // not localized: product name
    case .cursor: "Cursor"  // not localized: product name
    case .grok: "Grok Build CLI"  // not localized: product name
    }
  }
  public var commandName: String { rawValue + "-hook" }
  public var settingsPath: String? {
    switch self {
    case .claude: ".claude/settings.json"
    case .codex: ".codex/hooks.json"
    case .opencode: nil
    case .gemini: ".gemini/settings.json"
    case .antigravity: ".gemini/config/hooks.json"
    case .copilot: ".copilot/hooks/dilated.json"
    case .cursor: ".cursor/hooks.json"
    case .grok: ".grok/hooks/dilated.json"
    }
  }
  /// The hook input field that names the turn, for tools whose hooks report one.
  var turnKey: String? {
    switch self {
    case .claude: "prompt_id"
    case .codex: "turn_id"
    case .grok: "promptId"
    default: nil
    }
  }
  var usesFlatHooks: Bool { self == .copilot || self == .cursor }
  /// True when the event holds handlers itself, without matcher groups. Antigravity rejects its
  /// whole file if one of its flat events is grouped.
  func listsHandlers(for event: String) -> Bool {
    usesFlatHooks || (self == .antigravity && event != "PostToolUse")
  }
  /// The top-level key that holds Dilated's events. Antigravity names each entry after its owner.
  var hooksKey: String { self == .antigravity ? "dilated" : "hooks" }
  var commandField: String { self == .copilot ? "bash" : "command" }
  var timeoutField: String { self == .copilot ? "timeoutSec" : "timeout" }
  static let waitingNotifications = [
    "permission_prompt", "idle_prompt", "elicitation", "elicitation_dialog",
    "elicitation_url_dialog",
  ]
  static let copilotWaitingNotifications = ["permission_prompt", "elicitation_dialog"]
  static let grokWaitingNotifications = ["permission_prompt", "elicitation_dialog"]
  var events: [String] {
    switch self {
    case .claude:
      [
        "UserPromptSubmit", "PreToolUse", "PostToolUse", "Notification", "Stop", "StopFailure",
        "Interrupt", "SessionEnd",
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
    // No PreToolUse, where an empty reply can deny the tool.
    case .antigravity: ["PreInvocation", "PostInvocation", "PostToolUse", "Stop"]
    case .copilot: ["UserPromptSubmit", "PostToolUse", "notification", "Stop", "SessionEnd"]
    case .cursor: ["beforeSubmitPrompt", "postToolUse", "stop", "sessionEnd"]
    // No PreToolUse, which can block a tool. Grok Build before 1.0.4 skips events it doesn't know.
    case .grok:
      [
        "UserPromptSubmit", "PostToolUse", "PostToolUseFailure", "Notification", "Stop",
        "StopFailure", "StopCancelled", "SessionEnd",
      ]
    }
  }
  func matcher(for event: String) -> String? {
    switch (self, event) {
    case (.claude, "Notification"): Self.waitingNotifications.joined(separator: "|")
    case (.gemini, "Notification"): "ToolPermission"
    case (.antigravity, "PostToolUse"): ""
    case (.copilot, "notification"): Self.copilotWaitingNotifications.joined(separator: "|")
    case (.grok, "Notification"):
      (Self.grokWaitingNotifications + ["idle_prompt"]).joined(separator: "|")
    default: nil
    }
  }
  func timeout(for event: String) -> Int {
    if self == .gemini { return event == "SessionEnd" ? 3_000 : 10_000 }
    if self == .copilot && event == "SessionEnd" { return 1 }
    return self == .codex && ["Interrupt", "SessionEnd"].contains(event) ? 3 : 10
  }
}
