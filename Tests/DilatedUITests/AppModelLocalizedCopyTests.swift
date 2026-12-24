import AppKit
import CoreLocation
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// Error and status copy moved into the string catalog. The English these paths show doesn't move.
@MainActor struct AppModelLocalizedCopyTests {
  private func stateDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  private func message(of body: () throws -> Void) -> String? {
    do { try body() } catch { return error.localizedDescription }
    return nil
  }

  private func asyncMessage(of body: () async throws -> Void) async -> String? {
    do { try await body() } catch { return error.localizedDescription }
    return nil
  }

  @Test func unreadableSettingsRefuseChangesWithTheRecoveryMessage() async throws {
    let directory = try stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try Data("broken".utf8).write(to: directory.appendingPathComponent("settings.json"))
    let input = directory.appendingPathComponent("input")
    try Data("x".utf8).write(to: input)
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let refusal = "Couldn't read settings. Open Settings to recover before starting a hold."
    #expect(message { try model.setTriggersEnabled(true) } == refusal)
    #expect(message { try model.setScriptDisplayAwake(true) } == refusal)
    #expect(message { try model.extendAutomationHold(id: UUID(), seconds: 60) } == refusal)
    #expect(message { try model.leaveWhenIdle() } == refusal)
    #expect(message { try model.setFeedbackSound(.awake, for: .start) } == refusal)
    #expect(
      await asyncMessage { try await model.importFeedbackSound(from: input, for: .start) }
        == refusal)
    #expect(await asyncMessage { try await model.importCustomGlyph(from: input) } == refusal)
  }

  @Test func healthyModelsExplainWhatCannotBeDone() async throws {
    let directory = try stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, closedLid: inertClosedLid())
    defer { model.shutdown() }
    #expect(message { _ = try model.resetUnreadableSettings() } == "Settings don't need recovery.")
    #expect(
      message { try model.restoreTriggerBackup(confirmed: true) }
        == "Triggers don't need recovery.")
    model.toggleDisplaySleep()
    #expect(model.message == "Start an awake hold first.")
    #expect(
      await asyncMessage { try await model.armClosedLidTrigger(id: UUID()) }
        == "Enable this trigger and its closed-lid option first.")
    for index in 1...100 {
      try model.saveTrigger(
        TriggerRule(name: "Rule \(index)", criteria: [.power(onBattery: false)]))
    }
    #expect(
      message {
        try model.saveTrigger(TriggerRule(name: "Extra", criteria: [.power(onBattery: false)]))
      } == "Keep up to 100 triggers.")
  }

  #if !MAS_CHANNEL
    @Test func invalidAgentWaitIsReported() throws {
      let directory = try stateDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      model.settings.agentWaitMinutes = 5000
      #expect(model.message == "Couldn't save settings: Choose 1 to 1,440 minutes, or Off.")
    }
  #endif

  @Test func shortcutRollbackFailureKeepsBothReasons() throws {
    let directory = try stateDirectory()
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer {
      model.shutdown()
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try? FileManager.default.removeItem(at: directory)
    }
    model.onShortcutAssignment = { _ in
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o500], ofItemAtPath: directory.path)
      return "Taken."
    }
    let failure = message {
      try model.assignShortcut(
        .init(keyCode: 0, modifiers: 4096 | 2048, keyName: "A"), to: .toggle)
    }
    #expect(failure?.hasPrefix("Taken. Couldn't restore saved shortcuts: ") == true)
  }

  @Test(arguments: [
    (WiFiPermission.notDetermined, "Allow Location access to read Wi-Fi network names."),
    (.allowed, "Location access allowed."),
    (
      .denied,
      "Location access denied. Allow Dilated in Privacy & Security → Location Services."
    ),
    (.restricted, "Location access is restricted on this Mac."),
    (.disabled, "Location Services is off. Enable it in Privacy & Security → Location Services."),
  ])
  func locationStatusCopyIsUnchanged(permission: WiFiPermission, copy: String) {
    #expect(permission.message == copy)
  }

  @Test func downloadTargetProblemsAreExplained() throws {
    let directory = try stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("file")
    try Data("x".utf8).write(to: file)
    let link = directory.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
    #expect(
      message { _ = try NativeDownloadScanner.read(.init(url: directory, mode: .file)) }
        == "Choose a file or a browser's partial download package.")
    #expect(
      message { _ = try NativeDownloadScanner.read(.init(url: file, mode: .folder)) }
        == "The selected download folder is unavailable.")
    #expect(
      message { _ = try NativeDownloadScanner.read(.init(url: link, mode: .file)) } != nil)
  }

  @Test func feedbackValidationCopyIsUnchanged() {
    var settings = FeedbackSettings()
    settings.expiryMinutes = 0
    #expect(settings.validationMessage == "Choose an expiry warning from 1 minute to 24 hours.")
    settings = FeedbackSettings()
    settings.startChoice = .custom(id: UUID(), name: "")
    #expect(settings.validationMessage == "The custom sound name is invalid.")
  }

  @Test func menuListsHoldsWithTheirRemainingTime() throws {
    _ = NSApplication.shared
    let directory = try stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.start()
    for minutes in 1...6 { model.start(duration: Double(minutes * 3600)) }
    #expect(model.statusText == "Awake indefinitely")
    let menu = AwakeMenu.make(model: model, openSettings: {})
    let reasons = try #require(menu.items.first { $0.title == "Awake reasons" }?.submenu)
    let titles = reasons.items.map(\.title)
    #expect(titles.contains { $0.hasPrefix("End ") && $0.hasSuffix("(Indefinite)") })
    #expect(titles.contains { $0.hasPrefix("End ") && $0.hasSuffix(" left)") })
    #expect(titles.last == "1 more in Settings…")
  }

  @Test func shortcutDurationProblemsAreExplained() async {
    let service = AutomationService()
    #expect(
      await asyncMessage { _ = try await service.start(phrase: "30m", minutes: 20) }
        == "Choose a duration phrase or minutes, not both.")
    #expect(
      await asyncMessage { _ = try await service.start(phrase: nil, minutes: -1) }
        == "Duration must be positive and no more than ten years. Leave it empty for indefinite.")
  }

  @Test(arguments: [
    (HelperClientError.disconnected, "Closed-lid stopped. Enable closed-lid again to continue."),
    (.timedOut, "Closed-lid didn't respond in time. Its safety lease will expire."),
    (.invalidReply, "Closed-lid returned an invalid reply."),
    (.helperUpdate, "Closed-lid needs an update. Restart Dilated."),
    (.rejected("Refused."), "Refused."),
  ])
  func closedLidErrorCopyIsUnchanged(error: HelperClientError, copy: String) {
    #expect(error.localizedDescription == copy)
  }

  @Test func mainMenuTitlesAreUnchanged() throws {
    let app = NSApplication.shared
    let previous = app.mainMenu
    defer { app.mainMenu = previous }
    ApplicationDelegate().installMainMenu()
    let menus = try #require(app.mainMenu).items.compactMap(\.submenu)
    var expected = ["About Dilated", "Settings…"]
    #if !MAS_CHANNEL
      expected.append("Check for Updates…")
    #endif
    expected += ["Open Menu Bar Menu", "", "Quit Dilated"]
    #expect(menus.first?.items.map(\.title) == expected)
    #expect(menus.last?.title == "Edit")
    #expect(menus.last?.items.map(\.title) == ["Undo", "Cut", "Copy", "Paste", "Select All"])
  }
}
