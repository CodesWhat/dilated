import AppKit
import XCTest

/// Every alert and confirmation reachable without changing the Mac, opened in German the way a
/// person opens it and then cancelled. The states they need are files in the disposable state
/// directory and the smoke-only switches in `UISmokeIsolation`: nothing here reaches pmset, sudo,
/// login items or notifications.
@MainActor
final class DilatedGermanAlertTests: DilatedGermanTestCase {
  /// What a test's launch needs, by the test's name.
  private enum Scenario: String, CaseIterable {
    case battery = "testBatteryAlerts"
    case stuckSleep = "testStuckSleepAlerts"
    case saved = "testDeleteClearResetAndDownloadAlerts"
    case damagedTriggers = "testRestoreTriggersAndClearHistoryAlerts"
    case damagedSettings = "testResetUnreadableSettingsAlert"
    case alreadyRunning = "testStartupFailureAlert"
  }

  private var scenario: Scenario? { Scenario.allCases.first { name.contains($0.rawValue) } }
  /// The app's own lock, held so the launch finds Dilated already running.
  private var appLock: Int32 = -1

  override func seedState() throws {
    try super.seedState()
    switch scenario {
    case .battery:
      try writeState(#"{"onboardingComplete":true,"batteryFloor":20}"#, to: "settings.json")
    case .stuckSleep:
      try copyFixture("closed-lid-session.json", to: "closed-lid-session.json")
    case .saved:
      try copyFixture("triggers.json", to: "triggers.json")
      try writeState("damaged\n", to: "history-power.jsonl")
    case .damagedTriggers:
      try writeState("damaged", to: "triggers-v2.json")
      try FileManager.default.createDirectory(
        at: stateDirectory.appending(path: "trigger-backups"), withIntermediateDirectories: true)
      try copyFixture(
        "trigger-backup.json", to: "trigger-backups/triggers-v2-0000000000000001.json")
    case .damagedSettings:
      try writeState("damaged", to: "settings.json")
    case .alreadyRunning:
      appLock = open(stateDirectory.appending(path: "app.lock").path, O_CREAT | O_RDWR, 0o600)
      XCTAssertEqual(flock(appLock, LOCK_EX | LOCK_NB), 0, "Couldn't take the app lock")
    case nil:
      XCTFail("No scenario for \(name)")
    }
  }

  private func copyFixture(_ fixture: String, to file: String) throws {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .appending(path: "Fixtures/\(fixture)")
    try Data(contentsOf: source).write(to: stateDirectory.appending(path: file))
  }

  override func configure(_ app: XCUIApplication) {
    switch scenario {
    case .battery: app.launchEnvironment["DILATED_UI_SMOKE_BATTERY"] = "15"
    case .stuckSleep: app.launchEnvironment["DILATED_UI_SMOKE_STUCK_SLEEP"] = "1"
    // The folder chooser starts in the state directory, away from any protected folder.
    case .saved: app.launchArguments += ["-NSNavLastRootDirectory", stateDirectory.path]
    default: break
    }
  }

  override func tearDown() async throws {
    if appLock >= 0 { close(appLock) }
    try await super.tearDown()
  }

  // MARK: - Tests

  func testBatteryAlerts() throws {
    openMenu()
    statusMenuItem(keepAwakeTitle).click()
    let low = try german(
      "Battery is at %@%%. Start Anyway overrides the battery limit for this hold only."
    )
    .replacingOccurrences(of: "%@", with: "15").replacingOccurrences(of: "%%", with: "%")
    var alert = try check(
      "Start below your battery limit?", messages: [low], buttons: ["Cancel", "Start Anyway"])
    dismiss(alert, with: try german("Cancel"))

    // The closed-lid warning belongs to a running hold, so this one starts anyway.
    openMenu()
    statusMenuItem(keepAwakeTitle).click()
    alert = dialog(titled: try german("Start below your battery limit?"))
    dismiss(alert, with: try german("Start Anyway"))

    // With a hold running "Keep Awake" reads Stop, so find the menu by its other unique item.
    keepAwakeTitle = try german("Why is my Mac awake?")
    openMenu()
    let prefix = try XCTUnwrap(
      try german("Work with lid closed for %@").components(separatedBy: "%@").first)
    statusMenu.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", prefix)).firstMatch
      .click()
    alert = try check(
      "Keep working with the lid closed on battery?",
      messages: [
        try german(
          "Keep your Mac ventilated. Don't put it in a bag while it's working. Closed-lid mode replaces macOS sleep protections with Dilated's battery, temperature and time limits."
        )
      ], buttons: ["Cancel", "Enable Closed-Lid"])
    dismiss(alert, with: try german("Cancel"))
  }

  func testStuckSleepAlerts() throws {
    let reason = try german(
      "Closed-lid permission isn't available. Set it up again to continue.")
    var alert = try check(
      "Dilated couldn't turn sleep back on",
      messages: [
        try filled(
          "%@ Dilated keeps retrying. Restore normal sleep asks for your password. Updates stay blocked until sleep is confirmed normal.",
          with: reason)
      ], buttons: ["Restore Normal Sleep", "Not Now"], named: "restore failed")
    dismiss(alert, with: try german("Not Now"))

    openMenu()
    statusMenuItem(try german("Quit Dilated")).click()
    alert = try check(
      "Dilated couldn't turn sleep back on",
      messages: [
        try filled(
          "%@ If you quit now, your Mac may stay awake with the lid closed until sleep is restored.",
          with: reason)
      ], buttons: ["Keep Dilated Open", "Quit Anyway"], named: "quit anyway")
    dismiss(alert, with: try german("Keep Dilated Open"))
    XCTAssertNotEqual(app.state, .notRunning, "Dilated quit")
  }

  func testDeleteClearResetAndDownloadAlerts() throws {
    let window = try openSettings()
    window.buttons["settings.close"].click()

    window.buttons["settings.Triggers"].click()
    let more = window.descendants(matching: .any)
      .matching(
        NSPredicate(format: "label == %@", try filled("More for %@", with: "Smoke rule"))
      ).firstMatch
    XCTAssertTrue(more.waitForExistence(timeout: 5), "The rule has no More menu")
    more.click()
    try menuItem("Delete trigger…").click()
    var alert = try check(
      "Delete this trigger?", messages: ["Smoke rule"], buttons: ["Delete trigger", "Cancel"])
    dismiss(alert, with: try german("Cancel"))

    // The editor has its own delete button and confirmation.
    more.click()
    try menuItem("Edit").click()
    try button("Delete trigger…", in: window).click()
    alert = try check(
      "Delete this trigger?", messages: ["Smoke rule"], buttons: ["Delete trigger", "Cancel"],
      named: "delete from the editor")
    dismiss(alert, with: try german("Cancel"))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(window.sheets.firstMatch.waitForNonExistence(timeout: 5))

    window.buttons["settings.History"].click()
    try button("Clear history…", in: window).click()
    alert = try check(
      "Clear saved history?",
      messages: [
        try german(
          "Completed reasons are removed. Active reasons keep running and their history starts again now. Use the sleep and wake controls to clear the damaged log."
        )
      ], buttons: ["Clear history", "Cancel"], named: "clear history with a damaged log")
    dismiss(alert, with: try german("Cancel"))
    try button("Clear damaged sleep and wake log…", in: window).click()
    alert = try check(
      "Clear damaged sleep and wake log?",
      messages: [
        try german(
          "This deletes the saved sleep and wake log. Your awake history stays available.")
      ], buttons: ["Clear sleep and wake log", "Cancel"])
    dismiss(alert, with: try german("Cancel"))

    window.buttons["settings.Settings"].click()
    window.buttons["settings.Advanced"].click()
    try button("Reset preferences…", in: window).click()
    alert = try check(
      "Reset preferences?",
      messages: [
        try german(
          "Your current settings are saved privately first. Running holds, triggers and history are kept. Review Battery and safety afterwards."
        )
      ], buttons: ["Reset settings", "Cancel"])
    dismiss(alert, with: try german("Cancel"))

    try checkFolderDownloadPrompt()
  }

  func testRestoreTriggersAndClearHistoryAlerts() throws {
    let window = try openSettings()
    window.buttons["settings.close"].click()
    window.buttons["settings.Triggers"].click()
    try button("Restore last good…", in: window).click()
    // The backup's date sits between the question's two halves.
    let question = try XCTUnwrap(
      try german("Restore 1 automation rule saved %@?").components(separatedBy: "%@").last)
    var alert = try check(
      "Restore automation rules?",
      messages: [
        question,
        try german("The unreadable file stays beside it, renamed, and isn't deleted."),
      ], buttons: ["Restore", "Cancel"])
    dismiss(alert, with: try german("Cancel"))

    window.buttons["settings.History"].click()
    try button("Clear history…", in: window).click()
    alert = try check(
      "Clear saved history?",
      messages: [
        try german(
          "Completed reasons and sleep and wake events are removed. Active reasons keep running and their history starts again now."
        )
      ], buttons: ["Clear history", "Cancel"])
    dismiss(alert, with: try german("Cancel"))
  }

  /// Unreadable settings bring the window up on their own.
  func testResetUnreadableSettingsAlert() throws {
    let window = app.windows[try german("Dilated Settings")]
    XCTAssertTrue(window.waitForExistence(timeout: 30), "The Settings window never appeared")
    try button("Reset unreadable settings…", in: window).click()
    let alert = try check(
      "Reset unreadable settings?",
      messages: [
        try german(
          "Your previous file will be saved privately before defaults are written. Saved timers won't restart. Review Battery and safety before keeping your Mac awake again."
        )
      ], buttons: ["Reset settings", "Cancel"])
    dismiss(alert, with: try german("Cancel"))
  }

  /// The one alert with nothing to cancel: its OK button ends the launch.
  func testStartupFailureAlert() throws {
    let alert = try check(
      "Dilated couldn't start",
      messages: [try german("Dilated is already running for this state directory.")],
      buttons: [], untranslated: ["OK"])
    alert.buttons["OK"].click()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "Dilated didn't quit")
  }

  // MARK: - Helpers

  private func checkFolderDownloadPrompt() throws {
    openMenu()
    statusMenuItem(try german("Keep awake for")).click()
    let choice = statusMenuItem(try german("While a folder downloads…"))
    XCTAssertTrue(choice.wait(for: \.isHittable, toEqual: true, timeout: 5))
    choice.click()
    let panel = app.descendants(matching: .any).matching(identifier: "open-panel").firstMatch
    XCTAssertTrue(panel.waitForExistence(timeout: 15), "No folder chooser opened")
    attachScreenshot(of: panel, named: "folder chooser")
    let message = try german(
      "Watch .crdownload, .part, .download and .partial items in this folder.")
    XCTAssertTrue(
      text(message, in: panel).exists, "The folder chooser is missing its message")
    let choose = try button("Choose", in: panel)
    assertNotCutOff(choose, title: try german("Choose"))
    choose.click()
    let alert = try check(
      "Keep awake while downloading",
      messages: [
        try german(
          "End this hold after the download stops changing for this many seconds (5–3600). A stalled download also ends the hold. Other awake holds keep running."
        )
      ], buttons: ["Keep Awake", "Cancel"])
    XCTAssertEqual(
      alert.textFields.firstMatch.label, try german("Seconds without download activity"))
    dismiss(alert, with: try german("Cancel"))
  }

  private func openSettings() throws -> XCUIElement {
    openMenu()
    statusMenuItem(try german("Settings…")).click()
    let window = app.windows[try german("Dilated Settings")]
    XCTAssertTrue(window.waitForExistence(timeout: 15), "The Settings window never appeared")
    return window
  }

  private func filled(_ key: String, with value: String) throws -> String {
    try german(key).replacingOccurrences(of: "%@", with: value)
  }

  private func titled(_ title: String) -> NSPredicate {
    let spellings = Self.spellings(of: title)
    return NSPredicate(format: "title IN %@ OR label IN %@", spellings, spellings)
  }

  private func button(_ key: String, in element: XCUIElement) throws -> XCUIElement {
    let button = element.buttons.matching(titled(try german(key))).firstMatch
    XCTAssertTrue(button.waitForExistence(timeout: 5), "No button for \(key)")
    return button
  }

  private func menuItem(_ key: String) throws -> XCUIElement {
    let item = app.menuItems.matching(titled(try german(key))).firstMatch
    XCTAssertTrue(item.waitForExistence(timeout: 5), "No menu item for \(key)")
    return item
  }

  /// Text containing `expected`, with its non-breaking spaces kept or reported as plain ones.
  private func textPredicate(_ expected: String) -> NSPredicate {
    NSCompoundPredicate(
      orPredicateWithSubpredicates: Self.spellings(of: expected).map {
        NSPredicate(format: "value CONTAINS %@ OR label CONTAINS %@", $0, $0)
      })
  }

  private func text(_ expected: String, in element: XCUIElement) -> XCUIElement {
    element.staticTexts.matching(textPredicate(expected)).firstMatch
  }

  /// The alert or confirmation with this title, whether a sheet or a window of its own. A sheet
  /// over a sheet is inside it, so the last match is the one in front.
  private func dialog(titled title: String) -> XCUIElement {
    let dialogs = app.descendants(matching: .any)
      .matching(
        NSPredicate(
          format: "elementType == %lu OR elementType == %lu",
          XCUIElement.ElementType.sheet.rawValue, XCUIElement.ElementType.dialog.rawValue)
      )
      .containing(textPredicate(title))
    XCTAssertTrue(dialogs.firstMatch.waitForExistence(timeout: 30), "No alert titled \(title)")
    return dialogs.element(boundBy: max(0, dialogs.count - 1))
  }

  /// `messages` and `untranslated` are shown text; `title` and `buttons` are catalog keys.
  @discardableResult
  private func check(
    _ title: String, messages: [String], buttons: [String], untranslated: [String] = [],
    named name: String? = nil
  ) throws -> XCUIElement {
    let alert = dialog(titled: try german(title))
    attachScreenshot(of: alert, named: "alert \(name ?? title)")
    for message in messages {
      XCTAssertTrue(text(message, in: alert).exists, "\(title) is missing: \(message)")
    }
    for expected in try buttons.map({ try german($0) }) + untranslated {
      let button = alert.buttons.matching(titled(expected)).firstMatch
      XCTAssertTrue(button.exists, "\(title) has no \(expected) button")
      assertNotCutOff(button, title: expected)
    }
    return alert
  }

  /// The accessibility tree has the whole title even when it's drawn truncated, so this compares
  /// the button's width with the title's width in the alert's button font.
  private func assertNotCutOff(_ button: XCUIElement, title: String) {
    let needed = (title as NSString).size(
      withAttributes: [.font: NSFont.systemFont(ofSize: NSFont.systemFontSize)]
    ).width
    XCTAssertGreaterThanOrEqual(button.frame.width, needed.rounded(.down), "\(title) is cut off")
  }

  private func dismiss(_ alert: XCUIElement, with title: String) {
    let button = alert.buttons.matching(titled(title)).firstMatch
    button.click()
    XCTAssertTrue(button.waitForNonExistence(timeout: 5), "The alert didn't close")
  }
}
