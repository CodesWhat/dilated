import DilatedCore

extension HoldSource {
  /// The name the Awake and History pages show for where a hold came from.
  var displayName: String {
    switch self {
    case .manual: String(localized: "Manual")
    case .cli: String(localized: "Command line")
    case .lease: String(localized: "Agent session")
    case .runner: String(localized: "Command")
    case .url: String(localized: "Automation link")
    case .trigger: String(localized: "Trigger")
    case .shortcut: String(localized: "Shortcut")
    case .appleScript: String(localized: "AppleScript")
    }
  }

  var symbol: String {
    switch self {
    case .manual: "clock"
    case .cli, .runner: "chevron.left.forwardslash.chevron.right"
    case .lease: "terminal"
    case .url: "link"
    case .trigger: "bolt"
    case .shortcut: "square.stack.3d.up"
    case .appleScript: "applescript"
    }
  }
}
