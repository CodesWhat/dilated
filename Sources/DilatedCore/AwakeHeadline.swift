import Foundation

/// What the running holds add up to. The Awake page, the menu and the widget all say this.
public enum AwakeHeadline: Equatable, Sendable {
  case asleep
  /// `untilStopped` is false when nothing needs stopping: every open-ended hold ends by itself, such
  /// as a trigger's, or the latest deadline is one that gets renewed.
  case indefinite(untilStopped: Bool)
  case until(Date)

  /// Open-ended wins, otherwise the latest deadline. A deadline that gets renewed isn't an end, so
  /// it reads as open-ended too.
  public init(holds: [Hold]) {
    let open = holds.filter { $0.expiry == nil }
    if !open.isEmpty {
      self = .indefinite(untilStopped: open.contains { !Self.endsItself($0) })
    } else if let end = holds.compactMap(\.expiry).max() {
      self =
        holds.contains { $0.expiry == end && !$0.deadlineRenews }
        ? .until(end) : .indefinite(untilStopped: false)
    } else {
      self = .asleep
    }
  }

  private static func endsItself(_ hold: Hold) -> Bool {
    switch hold.source {
    case .trigger: true
    // A manual hold with any other label waits for an app or a download.
    case .manual: !["Keep awake", "Widget", "Control Center"].contains(hold.label)
    default: false
    }
  }
}

extension Hold {
  private static let agentLabelStart = "Agent "
  private static let hookLabelEnd = " · decided by: hook"

  /// What `dilated agent` accepts for `--agent` and `--run`: ASCII letters, digits, hyphens and
  /// underscores, up to `limit` of them.
  public static func isAgentIdentifier(_ value: String, limit: Int) -> Bool {
    !value.isEmpty && value.utf8.count <= limit
      && value.utf8.allSatisfy {
        ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A)
          || $0 == 0x2D || $0 == 0x5F
      }
  }
  public static func isAgentName(_ value: String) -> Bool {
    isAgentIdentifier(value, limit: 32)
  }

  /// The label `dilated agent begin` gives its lease. It's saved and matched, so it stays English.
  public static func agentLabel(_ agent: String) -> String { agentLabelStart + agent }
  /// The same, for a lease a coding agent's hook started.
  public static func agentHookLabel(_ agent: String) -> String { agentLabel(agent) + hookLabelEnd }

  /// Agent and `dilated run` deadlines are renewals, not the time the work ends.
  public var deadlineRenews: Bool {
    if source == .runner { return true }
    guard source == .lease, label.hasPrefix(Self.agentLabelStart) else { return false }
    var name = label.dropFirst(Self.agentLabelStart.count)
    if name.hasSuffix(Self.hookLabelEnd) { name = name.dropLast(Self.hookLabelEnd.count) }
    return Self.isAgentName(String(name))
  }
}
