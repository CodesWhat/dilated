import Foundation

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
    case .sleep: String(localized: "Sleep")
    case .lock: String(localized: "Lock screen")
    case .displayOff: String(localized: "Turn off display")
    case .screenSaver: String(localized: "Start screen saver")
    }
  }
  public var armedTitle: String {
    switch self {
    case .sleep: String(localized: "Sleep when idle is armed")
    case .lock: String(localized: "Lock when idle is armed")
    case .displayOff: String(localized: "Display off when idle is armed")
    case .screenSaver: String(localized: "Screen saver when idle is armed")
    }
  }
  public var cancelTitle: String {
    switch self {
    case .sleep: String(localized: "Cancel sleep when idle")
    case .lock: String(localized: "Cancel lock when idle")
    case .displayOff: String(localized: "Cancel display off when idle")
    case .screenSaver: String(localized: "Cancel screen saver when idle")
    }
  }
  public var cancelledMessage: String {
    switch self {
    case .sleep: String(localized: "Sleep when idle cancelled.")
    case .lock: String(localized: "Lock when idle cancelled.")
    case .displayOff: String(localized: "Display off when idle cancelled.")
    case .screenSaver: String(localized: "Screen saver when idle cancelled.")
    }
  }
  public var armFailure: String {
    switch self {
    case .sleep: String(localized: "Couldn't arm sleep when idle.")
    case .lock: String(localized: "Couldn't arm lock when idle.")
    case .displayOff: String(localized: "Couldn't arm display off when idle.")
    case .screenSaver: String(localized: "Couldn't arm screen saver when idle.")
    }
  }
  public var failure: String {
    switch self {
    case .sleep: String(localized: "Couldn't sleep when idle")
    case .lock: String(localized: "Couldn't lock the screen when idle")
    case .displayOff: String(localized: "Couldn't turn off the display when idle")
    case .screenSaver: String(localized: "Couldn't start the screen saver when idle")
    }
  }
}
