import DilatedCore

extension HoldSource {
  /// The name the Overview and Statistics pages show for where a hold came from.
  var displayName: String {
    switch self {
    case .manual: "Manual"
    case .cli: "Command line"
    case .lease: "Agent lease"
    case .runner: "Command"
    case .url: "Automation link"
    case .trigger: "Trigger"
    case .shortcut: "Shortcut"
    case .appleScript: "AppleScript"
    }
  }
}
