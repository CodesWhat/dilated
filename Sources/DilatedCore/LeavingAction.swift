/// What happens once the last hold ends after someone picks an action under "When holds finish".
public enum LeavingAction: String, Codable, CaseIterable, Sendable {
  case sleep, lock
  case displayOff = "display-off"
  case screenSaver = "screen-saver"

  /// macOS has no public lock call, and the App Store build can't use the private one.
  public static var offered: [LeavingAction] {
    #if MAS_CHANNEL
      allCases.filter { $0 != .lock }
    #else
      allCases
    #endif
  }

  public var title: String {
    switch self {
    case .sleep: "Sleep"
    case .lock: "Lock screen"
    case .displayOff: "Turn off display"
    case .screenSaver: "Start screen saver"
    }
  }
  private var noun: String {
    switch self {
    case .sleep: "sleep"
    case .lock: "lock"
    case .displayOff: "display off"
    case .screenSaver: "screen saver"
    }
  }
  private var sentenceNoun: String { noun.prefix(1).uppercased() + noun.dropFirst() }
  public var armedTitle: String { "\(sentenceNoun) when idle is armed" }
  public var cancelTitle: String { "Cancel \(noun) when idle" }
  public var cancelledMessage: String { "\(sentenceNoun) when idle cancelled." }
  public var armFailure: String { "Couldn't arm \(noun) when idle." }
  public var failure: String {
    switch self {
    case .sleep: "Couldn't sleep when idle"
    case .lock: "Couldn't lock the screen when idle"
    case .displayOff: "Couldn't turn off the display when idle"
    case .screenSaver: "Couldn't start the screen saver when idle"
    }
  }
}
