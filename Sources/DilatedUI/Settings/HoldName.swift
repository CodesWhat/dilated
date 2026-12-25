import DilatedControl
import DilatedCore
import Foundation

/// The names Dilated gives its own holds are saved in English, because the code matches and stores
/// them. This turns one into display text. Rule names and labels a person typed come back unchanged.
/// Never save, compare or send the result.
enum HoldName {
  /// `source` is nil where only the label was saved, as in the sleep and wake log.
  static func display(_ label: String, source: HoldSource?) -> String {
    resource(label, source: source).map { String(localized: $0) } ?? label
  }

  /// The catalog entry for a built-in label, or nil for anyone else's text.
  static func resource(_ label: String, source: HoldSource?) -> LocalizedStringResource? {
    func from(_ sources: HoldSource...) -> Bool { source.map(sources.contains) ?? true }
    switch label {
    case "Keep awake" where from(.manual): return "Keep awake"
    case "Manual timer" where from(.manual): return "Manual timer"
    case "Widget" where from(.manual): return "Widget"
    case "Control Center" where from(.manual): return "Control Center"
    case "At launch" where from(.cli): return "At launch"
    case "After wake" where from(.cli): return "After wake"
    case "Command line" where from(.cli, .lease, .runner): return "Command line"
    case "Automation link" where from(.url): return "Automation link"
    case "Shortcut" where from(.shortcut): return "Shortcut"
    case "AppleScript" where from(.appleScript): return "AppleScript"
    default: break
    }
    if from(.manual) {
      if let app = argument(of: label, in: { "While \($0) runs" }) { return "While \(app) runs" }
      if let file = argument(of: label, in: { "Download: \($0)" }) { return "Download: \(file)" }
    }
    if from(.lease), let agent = argument(of: label, in: AgentCommand.hookLabel(for:)) {
      return "Agent \(agent) · decided by: hook"
    }
    return nil
  }

  /// The text `label` carries where `pattern` puts its argument, or nil when it doesn't match.
  private static func argument(of label: String, in pattern: (String) -> String) -> String? {
    let parts = pattern("\0").split(separator: "\0", omittingEmptySubsequences: false)
    guard parts.count == 2, label.count > parts[0].count + parts[1].count,
      label.hasPrefix(parts[0]), label.hasSuffix(parts[1])
    else { return nil }
    return String(label.dropFirst(parts[0].count).dropLast(parts[1].count))
  }
}

extension Hold {
  var displayLabel: String { HoldName.display(label, source: source) }
}

extension SessionRecord {
  var displayLabel: String { HoldName.display(label, source: source) }
}
