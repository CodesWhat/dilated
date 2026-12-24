import DilatedCore

extension HoldSource {
  /// The name the Overview and History pages show for where a hold came from.
  var displayName: String {
    switch self {
    case .manual: String(localized: "Manual")
    case .cli: String(localized: "Command line")
    case .lease: String(localized: "Agent lease")
    case .runner: String(localized: "Command")
    case .url: String(localized: "Automation link")
    case .trigger: String(localized: "Trigger")
    case .shortcut: String(localized: "Shortcut")
    case .appleScript: String(localized: "AppleScript")
    }
  }
}
