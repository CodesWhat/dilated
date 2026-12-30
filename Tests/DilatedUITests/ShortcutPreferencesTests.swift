import AppKit
import Carbon.HIToolbox
import DilatedControl
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct ShortcutPreferencesTests {
  private var first: AwakeShortcut {
    .init(keyCode: kVK_F19, modifiers: cmdKey | controlKey, keyName: "F19")
  }
  private var second: AwakeShortcut {
    .init(keyCode: kVK_F20, modifiers: cmdKey | controlKey, keyName: "F20")
  }

  @Test func shortcutRowsExposeTheAssignedShortcutAsTheAccessibilityValue() {
    #expect(ShortcutsSettings.accessibilityValue(for: nil) == "Not assigned")
    #expect(ShortcutsSettings.accessibilityValue(for: first) == first.displayName)
  }

  @Test(arguments: [UInt16(kVK_Tab), UInt16(kVK_Return), UInt16(kVK_Space)])
  func recorderLeavesNavigationAndActivationKeysToTheSheet(key: UInt16) {
    for flags: NSEvent.ModifierFlags in [[], .shift] {
      #expect(ShortcutsSettings.passesRecorderKeyThrough(keyCode: key, modifiers: flags))
    }
    for flags: NSEvent.ModifierFlags in [.command, .control, .option] {
      #expect(!ShortcutsSettings.passesRecorderKeyThrough(keyCode: key, modifiers: flags))
    }
    #expect(!ShortcutsSettings.passesRecorderKeyThrough(keyCode: UInt16(kVK_ANSI_A), modifiers: []))
  }

  @Test func collisionsRestoreTheWorkingAssignmentsAndCallbacks() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    var oldCalls = 0
    var newCalls = 0
    #expect(bindings.update([.toggle: first]) { _ in oldCalls += 1 } == nil)
    registrar.reject = [second.chord]
    #expect(bindings.update([.stop: second]) { _ in newCalls += 1 } != nil)
    #expect(bindings.configuration == [.toggle: first])
    #expect(registrar.active.count == 1)
    registrar.active[first.chord]?()
    #expect(oldCalls == 1 && newCalls == 0)
    bindings.stop()
    #expect(registrar.active.isEmpty)
  }

  private var third: AwakeShortcut {
    .init(keyCode: kVK_F18, modifiers: cmdKey | controlKey, keyName: "F18")
  }

  @Test func savedShortcutsThatWorkStayActiveAndTheRefusedOneIsNamedOnce() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    var calls: [ShortcutAction] = []
    registrar.reject = [first.chord]
    let saved: [ShortcutAction: AwakeShortcut] = [.toggle: first, .stop: second]
    let message = bindings.apply(saved: saved) { calls.append($0) }
    #expect(
      message == "\(first.displayName) is unavailable. Your other shortcuts still work.")
    #expect(bindings.configuration == [.stop: second])
    registrar.active[second.chord]?()
    #expect(calls == [.stop])
    let count = registrar.registrationCount
    #expect(bindings.apply(saved: saved) { _ in } == nil)
    #expect(registrar.registrationCount == count)
    #expect(registrar.active.count == 1)
  }

  @Test func refusedSavedShortcutsAreAllNamed() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    registrar.reject = [first.chord]
    #expect(
      bindings.apply(saved: [.toggle: first]) { _ in }
        == "\(first.displayName) is unavailable.")
    registrar.reject = [first.chord, second.chord]
    let names = [first.displayName, second.displayName].formatted(.list(type: .and))
    #expect(
      bindings.apply(saved: [.toggle: first, .stop: second]) { _ in }
        == "\(names) are unavailable.")
    #expect(registrar.active.isEmpty)
    #expect(
      bindings.apply(saved: [.toggle: first, .stop: second, .start15: third]) { _ in }
        == "\(names) are unavailable. Your other shortcuts still work.")
    #expect(bindings.configuration == [.start15: third])
  }

  @Test func suspendingAppliesSavedShortcutsAgain() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    registrar.reject = [first.chord]
    let saved: [ShortcutAction: AwakeShortcut] = [.toggle: first, .stop: second]
    let message = bindings.apply(saved: saved) { _ in }
    bindings.suspend()
    #expect(registrar.active.isEmpty)
    #expect(bindings.apply(saved: saved) { _ in } == message)
    #expect(registrar.active.count == 1)
    registrar.reject = []
    bindings.suspend()
    #expect(bindings.apply(saved: saved) { _ in } == nil)
    #expect(registrar.active.count == 2)
  }

  @Test func aRefusedEditRestoresExactlyWhatWasActive() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    var calls: [ShortcutAction] = []
    registrar.reject = [first.chord]
    let saved: [ShortcutAction: AwakeShortcut] = [.toggle: first, .stop: second]
    _ = bindings.apply(saved: saved) { calls.append($0) }
    registrar.reject = [first.chord, third.chord]
    let error = bindings.update([.stop: second, .start15: third]) { _ in }
    #expect(error?.hasSuffix("Your previous shortcuts are unchanged.") == true)
    #expect(bindings.configuration == [.stop: second])
    #expect(registrar.active.count == 1)
    registrar.active[second.chord]?()
    #expect(calls == [.stop])
    let count = registrar.registrationCount
    #expect(bindings.apply(saved: saved) { _ in } == nil)
    #expect(registrar.registrationCount == count)
  }

  @Test func refreshingAfterAnEditKeepsItAndAFailedSaveBringsTheOldSetBack() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    let old: [ShortcutAction: AwakeShortcut] = [.toggle: first]
    let new: [ShortcutAction: AwakeShortcut] = [.toggle: second]
    #expect(bindings.apply(saved: old) { _ in } == nil)
    #expect(bindings.update(new) { _ in } == nil)
    let count = registrar.registrationCount
    #expect(bindings.apply(saved: new) { _ in } == nil)
    #expect(registrar.registrationCount == count)
    #expect(bindings.apply(saved: old) { _ in } == nil)
    #expect(bindings.configuration == old)
    #expect(Set(registrar.active.keys) == [first.chord])
  }

  @Test func removingARefusedShortcutCountsAsTheNewSavedSet() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    registrar.reject = [first.chord]
    _ = bindings.apply(saved: [.toggle: first, .stop: second]) { _ in }
    #expect(bindings.update([.stop: second]) { _ in } == nil)
    let count = registrar.registrationCount
    #expect(bindings.apply(saved: [.stop: second]) { _ in } == nil)
    #expect(registrar.registrationCount == count)
  }

  @Test func aRetryRegistersOnlyWhatWasRefusedAndLeavesTheRestAlone() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    var calls: [ShortcutAction] = []
    registrar.reject = [first.chord]
    let saved: [ShortcutAction: AwakeShortcut] = [.toggle: first, .stop: second]
    let message = bindings.apply(saved: saved) { calls.append($0) }
    #expect(bindings.refusal == message)
    let registrations = registrar.registrationCount
    let unregistrations = registrar.unregisterCount
    // Still held: one quiet try, and nothing changes.
    #expect(!bindings.retryRefused())
    #expect(registrar.registrationCount == registrations + 1)
    #expect(registrar.quietCount == 1)
    #expect(bindings.configuration == [.stop: second])
    #expect(bindings.refusal == message)
    registrar.reject = []
    #expect(bindings.retryRefused())
    #expect(registrar.quietCount == 2)
    #expect(bindings.configuration == saved)
    #expect(registrar.unregisterCount == unregistrations)
    registrar.active[first.chord]?()
    registrar.active[second.chord]?()
    #expect(calls == [.toggle, .stop])
    #expect(bindings.refusal == nil)
    #expect(!bindings.retryRefused())
    #expect(registrar.registrationCount == registrations + 2)
    #expect(bindings.apply(saved: saved) { _ in } == nil)
    #expect(registrar.registrationCount == registrations + 2)
  }

  @Test func aRetryDoesNothingWithoutAValidSavedSetInPlace() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    registrar.reject = [first.chord]
    func expectNothingTried() {
      let registrations = registrar.registrationCount
      #expect(!bindings.retryRefused())
      #expect(bindings.refusal == nil)
      #expect(registrar.registrationCount == registrations)
    }
    expectNothingTried()
    _ = bindings.apply(saved: [.toggle: first]) { _ in }
    bindings.suspend()
    registrar.reject = []
    expectNothingTried()
    #expect(bindings.apply(saved: [.toggle: first]) { _ in } == nil)
    // An invalid saved set leaves the old one active.
    #expect(bindings.apply(saved: [.stop: first, .start15: first]) { _ in } != nil)
    expectNothingTried()
    #expect(bindings.configuration == [.toggle: first])
    bindings.stop()
    expectNothingTried()
  }

  @Test func duplicateChordsAndUnmodifiedTypingKeysAreRejectedBeforeRegistration() {
    let registrar = ShortcutRegistrarFixture()
    let bindings = ShortcutBindings(registrar: registrar)
    #expect(bindings.update([.toggle: first, .stop: first]) { _ in } != nil)
    #expect(registrar.registrationCount == 0)
    #expect(!AwakeShortcut(keyCode: kVK_ANSI_A, modifiers: 0, keyName: "A").isValid)
    #expect(!AwakeShortcut(keyCode: -1, modifiers: cmdKey, keyName: "Bad").isValid)
    #expect(!AwakeShortcut(keyCode: 128, modifiers: cmdKey, keyName: "Bad").isValid)
  }

  @Test func failedPersistenceDoesNotInstallAnUnsavedShortcut() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try Data().write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    let model = AppModel(endpoint: .init(stateDirectory: file), power: { .init() })
    defer { model.shutdown() }
    var installed = 0
    model.onShortcutAssignment = { _ in
      installed += 1
      return nil
    }
    let before = model.settings.shortcuts
    #expect(throws: (any Error).self) { try model.assignShortcut(second, to: .stop) }
    #expect(installed == 0)
    #expect(model.settings.shortcuts == before)
  }

  @Test func invalidSavedShortcutDoesNotResetBatterySafetyPreferences() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    var settings = AppSettings()
    settings.batteryFloor = 30
    settings.shortcuts = [.toggle: .init(keyCode: -1, modifiers: cmdKey, keyName: "Invalid")]
    try JSONEncoder().encode(settings).write(to: directory.appendingPathComponent("settings.json"))
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: true, batteryPercent: 20) })
    defer { model.shutdown() }
    #expect(model.settings.batteryFloor == 30)
    #expect(model.engine.batteryFloor == 30)
    #expect(model.settings.shortcuts.isEmpty)
    #expect(model.message?.contains("shortcut") == true)
  }

  @Test func deniedAssignmentsDoNotChangeSavedPreferences() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let before = model.settings.shortcuts
    model.onShortcutAssignment = { _ in "Already in use" }
    #expect(throws: (any Error).self) { try model.assignShortcut(second, to: .stop) }
    #expect(model.settings.shortcuts == before)
    model.onShortcutAssignment = { _ in nil }
    try model.assignShortcut(second, to: .stop)
    let restored = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { restored.shutdown() }
    #expect(restored.settings.shortcuts[.stop] == second)
    try model.assignShortcut(nil, to: .toggle)
    #expect(model.settings.shortcuts[.toggle] == nil)
  }
}

@MainActor final class ShortcutRegistrarFixture: ShortcutRegistering {
  var active: [GlobalShortcuts.Shortcut: @MainActor () -> Void] = [:]
  var reject: Set<GlobalShortcuts.Shortcut> = []
  var registrationCount = 0
  var quietCount = 0
  var unregisterCount = 0
  func register(
    _ shortcut: GlobalShortcuts.Shortcut, quietly: Bool, action: @escaping @MainActor () -> Void
  ) -> Bool {
    registrationCount += 1
    if quietly { quietCount += 1 }
    guard !reject.contains(shortcut) else { return false }
    active[shortcut] = action
    return true
  }
  func unregisterAll() {
    unregisterCount += 1
    active = [:]
  }
}
