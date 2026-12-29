import AppKit
import Carbon.HIToolbox

public enum ShortcutAction: String, Codable, CaseIterable, Identifiable, Sendable {
  case toggle, startDefault, stop, start15, start60, toggleDisplay, openMenu
  public var id: String { rawValue }
  public var label: String {
    switch self {
    case .toggle: String(localized: "Start or stop")
    case .startDefault: String(localized: "Start with default duration")
    case .stop: String(localized: "Stop all & pause automation")
    case .start15: String(localized: "Keep awake for 15 minutes")
    case .start60: String(localized: "Keep awake for 1 hour")
    case .toggleDisplay: String(localized: "Toggle display sleep while awake")
    case .openMenu: String(localized: "Open menu bar menu")
    }
  }
}

public struct AwakeShortcut: Codable, Equatable, Sendable {
  public var keyCode: Int
  public var modifiers: Int
  public var keyName: String
  public init(keyCode: Int, modifiers: Int, keyName: String) {
    self.keyCode = keyCode
    self.modifiers = modifiers
    self.keyName = keyName
  }
  public var isValid: Bool {
    (0..<128).contains(keyCode) && modifiers & ~(cmdKey | controlKey | optionKey | shiftKey) == 0
      && modifiers & (cmdKey | controlKey) != 0 && !keyName.isEmpty && keyName.count <= 40
      && !keyName.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
  }
  public var displayName: String {
    [(controlKey, "⌃"), (optionKey, "⌥"), (shiftKey, "⇧"), (cmdKey, "⌘")]
      .filter { modifiers & $0.0 != 0 }.map(\.1).joined() + keyName
  }
  static let defaults: [ShortcutAction: AwakeShortcut] = [
    .toggle: .init(keyCode: kVK_ANSI_D, modifiers: cmdKey | controlKey | optionKey, keyName: "D")
  ]
  var chord: GlobalShortcuts.Shortcut { .init(keyCode: keyCode, modifiers: modifiers) }

  init?(event: NSEvent) {
    guard event.type == .keyDown, !event.isARepeat else { return nil }
    let flags = event.modifierFlags
    let modifiers =
      (flags.contains(.command) ? cmdKey : 0) | (flags.contains(.control) ? controlKey : 0)
      | (flags.contains(.option) ? optionKey : 0) | (flags.contains(.shift) ? shiftKey : 0)
    self.init(keyCode: Int(event.keyCode), modifiers: modifiers, keyName: Self.name(event))
    guard isValid else { return nil }
  }
  // Key-name lookup adapted from CodesWhat/Mouthtype, Scott Benson, MIT.
  private static func name(_ event: NSEvent) -> String {
    // not localized: the key name is saved in settings with the shortcut.
    let special: [UInt16: String] = [
      36: "Return", 48: "Tab", 49: "Space", 51: "Delete", 53: "Escape", 71: "Clear",
      76: "Keypad Enter", 114: "Help", 115: "Home", 116: "Page Up", 117: "Forward Delete",
      119: "End", 121: "Page Down", 123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
    if let name = special[event.keyCode] { return name }
    let functions: [UInt16] = [
      122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90,
    ]
    if let index = functions.firstIndex(of: event.keyCode) { return "F\(index + 1)" }
    if let characters = event.charactersIgnoringModifiers, !characters.isEmpty,
      !characters.unicodeScalars.contains(where: {
        CharacterSet.controlCharacters.contains($0) || (0xF700...0xF8FF).contains($0.value)
      })
    {
      return characters.uppercased()
    }
    return "Key \(event.keyCode)"  // not localized: saved in settings
  }
}

@MainActor protocol ShortcutRegistering: AnyObject {
  /// `quietly` leaves a refusal out of the log, for a combination already known to be refused.
  func register(
    _ shortcut: GlobalShortcuts.Shortcut, quietly: Bool, action: @escaping @MainActor () -> Void
  ) -> Bool
  func unregisterAll()
}

extension ShortcutRegistering {
  func register(_ shortcut: GlobalShortcuts.Shortcut, action: @escaping @MainActor () -> Void)
    -> Bool
  {
    register(shortcut, quietly: false, action: action)
  }
}

@MainActor final class ShortcutBindings {
  private let registrar: any ShortcutRegistering
  private var installed = false
  private var handler: (@MainActor (ShortcutAction) -> Void)?
  private(set) var configuration: [ShortcutAction: AwakeShortcut] = [:]
  /// The saved set last dealt with, so a refresh that changes nothing stays quiet.
  private var saved: [ShortcutAction: AwakeShortcut]?
  init(registrar: any ShortcutRegistering) { self.registrar = registrar }

  nonisolated static func validationError(_ configuration: [ShortcutAction: AwakeShortcut])
    -> String?
  {
    guard configuration.values.allSatisfy(\.isValid) else {
      return String(localized: "Include Control or Command with a key. Record another shortcut.")
    }
    guard Set(configuration.values.map(\.chord)).count == configuration.count else {
      return String(localized: "That shortcut is already assigned to another Dilated action.")
    }
    return nil
  }
  func update(
    _ configuration: [ShortcutAction: AwakeShortcut],
    action: @escaping @MainActor (ShortcutAction) -> Void
  ) -> String? {
    if let error = Self.validationError(configuration) { return error }
    if installed && self.configuration == configuration {
      saved = configuration
      return nil
    }
    let previous = self.configuration
    let previousHandler = handler
    registrar.unregisterAll()
    var failed: ShortcutAction?
    for kind in ShortcutAction.allCases {
      guard let shortcut = configuration[kind] else { continue }
      if !registrar.register(shortcut.chord, action: { action(kind) }) {
        failed = kind
        break
      }
    }
    if let failed {
      registrar.unregisterAll()
      var restored: [ShortcutAction: AwakeShortcut] = [:]
      for kind in ShortcutAction.allCases {
        guard let shortcut = previous[kind] else { continue }
        if registrar.register(shortcut.chord, action: { previousHandler?(kind) }) {
          restored[kind] = shortcut
        }
      }
      self.configuration = restored
      installed = true
      // Something that was active is gone now, so the next refresh tries the saved set again.
      if restored != previous { saved = nil }
      let rollback =
        restored == previous
        ? String(localized: "Your previous shortcuts are unchanged.")
        : String(localized: "Some previous shortcuts could not be restored.")
      let name = configuration[failed]?.displayName ?? String(localized: "Shortcut")
      return String(localized: "\(name) is unavailable. \(rollback)")
    }
    self.configuration = configuration
    saved = configuration
    handler = action
    installed = true
    return nil
  }
  /// Registers saved shortcuts and keeps every one that works. Edits go through `update`.
  func apply(
    saved configuration: [ShortcutAction: AwakeShortcut],
    action: @escaping @MainActor (ShortcutAction) -> Void
  ) -> String? {
    if saved == configuration { return nil }
    saved = configuration
    if let error = Self.validationError(configuration) { return error }
    registrar.unregisterAll()
    var active: [ShortcutAction: AwakeShortcut] = [:]
    for kind in ShortcutAction.allCases {
      guard let shortcut = configuration[kind] else { continue }
      if registrar.register(shortcut.chord, action: { action(kind) }) {
        active[kind] = shortcut
      }
    }
    self.configuration = active
    handler = action
    installed = true
    return refusal
  }
  /// Names the saved shortcuts that aren't active, or nil when they all are.
  var refusal: String? {
    guard let saved, Self.validationError(saved) == nil else { return nil }
    let refused = ShortcutAction.allCases.compactMap { kind -> String? in
      guard let shortcut = saved[kind], configuration[kind] != shortcut else { return nil }
      return shortcut.displayName
    }
    guard let first = refused.first else { return nil }
    if refused.count == 1 {
      return configuration.isEmpty
        ? String(localized: "\(first) is unavailable.")
        : String(localized: "\(first) is unavailable. Your other shortcuts still work.")
    }
    let names = refused.formatted(.list(type: .and))
    return configuration.isEmpty
      ? String(localized: "\(names) are unavailable.")
      : String(localized: "\(names) are unavailable. Your other shortcuts still work.")
  }
  /// Tries each refused saved shortcut again, since the app holding it may have let go. The working
  /// ones stay registered. True when any registered.
  @discardableResult func retryRefused() -> Bool {
    guard installed, let saved, let handler, Self.validationError(saved) == nil else {
      return false
    }
    var registered = false
    for kind in ShortcutAction.allCases {
      guard let shortcut = saved[kind], configuration[kind] == nil,
        !configuration.values.contains(where: { $0.chord == shortcut.chord })
      else { continue }
      if registrar.register(shortcut.chord, quietly: true, action: { handler(kind) }) {
        configuration[kind] = shortcut
        registered = true
      }
    }
    return registered
  }
  func suspend() {
    registrar.unregisterAll()
    installed = false
    saved = nil
  }
  func stop() {
    suspend()
    configuration = [:]
    handler = nil
  }
}
