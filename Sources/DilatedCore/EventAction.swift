import Foundation

/// A Shortcut or script to run when something happens on this Mac.
public struct EventAction: Codable, Equatable, Identifiable, Sendable {
  public enum Event: String, Codable, CaseIterable, Sendable {
    case holdStarted = "hold-started"
    case holdEnded = "hold-ended"
    case closedLidStopped = "closed-lid-stopped"
    case agentFinished = "agent-finished"

    /// Agent activity is only tracked by the direct download.
    public static var offered: [Event] {
      #if MAS_CHANNEL
        allCases.filter { $0 != .agentFinished }
      #else
        allCases
      #endif
    }
    public var title: String {
      switch self {
      case .holdStarted: String(localized: "A hold starts")
      case .holdEnded: String(localized: "A hold ends")
      case .closedLidStopped: String(localized: "Closed-lid mode stops")
      case .agentFinished: String(localized: "An agent finishes")
      }
    }
  }
  public enum Kind: String, Codable, CaseIterable, Sendable {
    case shortcut, script
    public var title: String {
      self == .shortcut
        ? String(localized: "Run a Shortcut") : String(localized: "Run a script")
    }
  }

  public static let limit = 20
  public static let nameLimit = 200

  public var id: UUID
  public var event: Event
  public var kind: Kind
  public var name: String

  public init(id: UUID = UUID(), event: Event, kind: Kind, name: String) {
    self.id = id
    self.event = event
    self.kind = kind
    self.name = name
  }

  public var validationMessage: String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.count <= Self.nameLimit else {
      return String(localized: "Use a name of 1 to 200 characters.")
    }
    guard !name.unicodeScalars.contains(where: { $0.properties.generalCategory == .control })
    else { return String(localized: "A name can't contain control characters.") }
    guard kind == .script else { return nil }
    guard !name.contains("/"), !name.hasPrefix(".") else {
      return String(localized: "Choose a visible file in the scripts folder.")
    }
    // The closed-lid setup's script changes sleep settings. The disk ignores case, so this does too.
    guard name.lowercased() != LiveUserScriptLauncher.scriptName else {
      return String(localized: "\(LiveUserScriptLauncher.scriptName) belongs to closed-lid mode.")
    }
    return nil
  }

  public static func validationMessage(for actions: [EventAction]) -> String? {
    guard actions.count <= limit else {
      return String(localized: "Keep up to \(String(limit)) event actions.")
    }
    guard Set(actions.map(\.id)).count == actions.count else {
      return String(localized: "Two event actions share an ID.")
    }
    return actions.lazy.compactMap(\.validationMessage).first
  }

  /// Reads a saved list one entry at a time, so a bad entry can't take the others, or the settings
  /// around them, with it.
  public static func saved<Key: CodingKey>(
    in container: KeyedDecodingContainer<Key>, forKey key: Key
  ) -> [EventAction] {
    var result: [EventAction] = []
    for entry in (try? container.decode([SavedEntry].self, forKey: key)) ?? [] {
      guard let action = entry.action, action.validationMessage == nil,
        !result.contains(where: { $0.id == action.id })
      else { continue }
      result.append(action)
    }
    return Array(result.prefix(limit))
  }

  private struct SavedEntry: Decodable {
    let action: EventAction?
    init(from decoder: any Decoder) throws { action = try? EventAction(from: decoder) }
  }
}
