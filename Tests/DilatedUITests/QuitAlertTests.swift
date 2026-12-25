import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import Testing

@testable import DilatedUI

/// The first button is the safe choice. AppKit gives it Return, except that a button titled Cancel
/// gets Escape instead and leaves Return doing nothing. Either way Return never picks the other one.
@MainActor struct AlertBuilderTests {
  init() { _ = NSApplication.shared }

  private func expect(_ alert: NSAlert, message: String, buttons: [String], safeKey: String) {
    #expect(alert.messageText == message)
    #expect(alert.buttons.map(\.title) == buttons)
    #expect(alert.buttons.first?.keyEquivalent == safeKey)
    #expect(alert.buttons.dropFirst().allSatisfy { $0.keyEquivalent != "\r" })
  }

  @Test func belowTheBatteryFloorDefaultsToCancel() {
    let alert = ApplicationDelegate.belowBatteryFloorAlert("17")
    expect(
      alert, message: "Start below your battery floor?", buttons: ["Cancel", "Start Anyway"],
      safeKey: "\u{1B}")
    #expect(alert.informativeText.contains("Battery is at 17%."))
  }

  @Test func closedLidOnBatteryDefaultsToCancel() {
    let alert = ApplicationDelegate.closedLidBatteryAlert()
    expect(
      alert, message: "Keep working with the lid closed on battery?",
      buttons: ["Cancel", "Enable Closed-Lid"], safeKey: "\u{1B}")
    #expect(alert.informativeText.contains("Keep your Mac ventilated."))
  }

  @Test func aFailedQuitRestoreDefaultsToKeepingDilatedOpen() {
    let alert = ApplicationDelegate.quitAnywayAlert("The helper did not answer.")
    expect(
      alert, message: "Dilated couldn't turn sleep back on",
      buttons: ["Keep Dilated Open", "Quit Anyway"], safeKey: "\r")
    #expect(alert.informativeText.hasPrefix("The helper did not answer. If you quit now"))
  }

  @Test func aFailedLiveRestoreDefaultsToRestoringSleep() {
    let alert = ApplicationDelegate.restoreFailedAlert("The helper did not answer.")
    expect(
      alert, message: "Dilated couldn't turn sleep back on",
      buttons: ["Restore Normal Sleep", "Not Now"], safeKey: "\r")
    #expect(alert.informativeText.hasPrefix("The helper did not answer. Dilated keeps retrying."))
  }
}

/// What the stand-in for `runModal` saw.
@MainActor private final class ModalRecord {
  var runs = 0
  var insideTask: Bool?
  var vetoesTermination: Bool?
  var alert: NSAlert?
  var responses: [NSApplication.ModalResponse] = []

  func run(_ alert: NSAlert) -> NSApplication.ModalResponse {
    runs += 1
    insideTask = withUnsafeCurrentTask { $0 != nil }
    vetoesTermination = alert.window.preventsApplicationTerminationWhenModal
    self.alert = alert
    return .alertSecondButtonReturn
  }
}

@MainActor struct RunLoopAlertTests {
  init() { _ = NSApplication.shared }

  @Test func presentRunsTheAlertLaterAndHandsBackTheResponse() async {
    let record = ModalRecord()
    let made = NSAlert()
    made.window.preventsApplicationTerminationWhenModal = true
    RunLoopAlert.present {
      made
    } runModal: {
      record.run($0)
    } then: {
      record.responses.append($0)
    }
    #expect(record.runs == 0)
    await waitUntil { await MainActor.run { !record.responses.isEmpty } }
    #expect(record.responses == [.alertSecondButtonReturn])
    #expect(record.runs == 1 && record.alert === made)
    #expect(record.insideTask == false)
    #expect(record.vetoesTermination == false)
  }

  @Test func runReturnsTheResponseFromOutsideTheCallingTask() async {
    let record = ModalRecord()
    let response = await RunLoopAlert.run {
      NSAlert()
    } runModal: {
      record.run($0)
    }
    #expect(response == .alertSecondButtonReturn)
    #expect(record.runs == 1)
    #expect(record.insideTask == false)
    #expect(record.vetoesTermination == false)
  }
}

@MainActor private final class MenuProbe: NSObject {
  var quits = 0
  var others = 0
  @objc func quit() { quits += 1 }
  @objc func other() { others += 1 }
}

@MainActor struct QuitSheetTests {
  private let folders = TestFolders()

  private func model() -> AppModel {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    return AppModel(
      endpoint: .init(stateDirectory: folders.url("quit-sheet-")), power: { .init() },
      closedLid: inertClosedLid())
  }

  @Test func quittingDropsAnAttachedSheetAndDoesNothingWithoutOne() throws {
    let model = model()
    defer { model.shutdown() }
    let controller = SettingsWindow(model: model)
    defer {
      controller.stop()
      controller.close()
    }
    let window = try #require(controller.window)
    let epoch = controller.navigation.sheetEpoch
    model.shortcutRecording = true
    controller.dismissSheetsForQuit()
    #expect(controller.navigation.sheetEpoch == epoch && model.shortcutRecording)

    let sheet = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
    sheet.preventsApplicationTerminationWhenModal = true
    window.beginSheet(sheet)
    defer { if window.attachedSheet != nil { window.endSheet(sheet) } }
    #expect(window.attachedSheet === sheet)
    // A logout skips the Quit command, so the sheet mustn't veto it even before this.
    #expect(!sheet.preventsApplicationTerminationWhenModal)
    controller.dismissSheetsForQuit()
    #expect(window.attachedSheet == nil)
    #expect(controller.navigation.sheetEpoch == epoch + 1 && !model.shortcutRecording)
  }

  @Test func theRecorderLetsCommandQReachTheQuitCommandAndSwallowsOtherKeys() async throws {
    let model = model()
    defer { model.shutdown() }
    let probe = MenuProbe()
    let menu = NSMenu()
    let item = NSMenuItem()
    let submenu = NSMenu(title: "Test")
    for (title, action, key) in [
      ("Quit", #selector(MenuProbe.quit), "q"), ("Other", #selector(MenuProbe.other), "k"),
    ] {
      let entry = NSMenuItem(title: title, action: action, keyEquivalent: key)
      entry.target = probe
      submenu.addItem(entry)
    }
    item.submenu = submenu
    menu.addItem(item)
    let window = NSWindow(
      contentRect: .init(x: 0, y: 0, width: 460, height: 400), styleMask: .titled,
      backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let hosting = NSHostingView(rootView: ShortcutRecorderView(model: model, action: .startDefault))
    window.contentView = hosting
    defer { window.contentView = nil }
    hosting.layoutSubtreeIfNeeded()
    await waitUntil { await MainActor.run { model.shortcutRecording } }
    try #require(model.shortcutRecording)
    #expect(!window.isVisible)

    func press(_ characters: String, keyCode: UInt16) throws {
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: 0,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: keyCode))
      let previous = NSApp.mainMenu
      NSApp.mainMenu = menu
      defer { NSApp.mainMenu = previous }
      NSApp.sendEvent(event)
    }
    try press("q", keyCode: 12)
    #expect(probe.quits == 1)
    // Still recording, so the next combination is taken as the shortcut and goes no further.
    try press("k", keyCode: 40)
    #expect(probe.others == 0)
  }
}
