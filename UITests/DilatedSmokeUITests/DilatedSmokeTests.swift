import XCTest

/// Shared launch, teardown and status menu lookups for the smoke classes. It has no tests itself.
///
/// Launches the built `build/Dilated.app` against a disposable state directory with onboarding
/// marked complete. The subclasses check the status item, its menu, the Settings window and Quit.
/// The bundle is a release-style build with updates disabled, and nothing here clicks an item
/// that installs the closed-lid permission, registers a login item or starts a hold.
/// CI-only: these tests drive the real menu bar, so run them by hand only on a machine you are not using.
@MainActor
class DilatedSmokeTestCase: XCTestCase {
  static let menuItems = [
    "Keep Awake", "Keep awake for", "Why is my Mac awake?", "Settings…", "About Dilated",
    "Quit Dilated",
  ]
  static let pages = [
    "Overview", "Why Awake", "History", "General", "Menu Bar", "Keep Awake",
    "Battery & Safety", "Closed Lid", "Keyboard Shortcuts", "Notifications & Sounds",
    "Triggers", "Keep Drives Awake", "Automation", "Advanced", "About",
  ]

  var app: XCUIApplication!
  private var stateDirectory: URL!
  /// The "Keep Awake" item's title in the launched language, which is how the status menu is found.
  var keepAwakeTitle = "Keep Awake"
  /// Set on the command line, so the runner's own language doesn't decide what the app shows.
  var languageArguments: [String] { ["-AppleLanguages", "(en)"] }

  /// `DILATED_APP_PATH` (passed as `TEST_RUNNER_DILATED_APP_PATH` to xcodebuild) overrides the default of `build/Dilated.app` at the repo root.
  static func appURL() -> URL {
    if let path = ProcessInfo.processInfo.environment["DILATED_APP_PATH"], !path.isEmpty {
      return URL(fileURLWithPath: path)
    }
    return URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "build/Dilated.app", directoryHint: .isDirectory)
  }

  override func setUp() async throws {
    continueAfterFailure = false
    stateDirectory = FileManager.default.temporaryDirectory
      .appending(path: "dilated-ui-smoke-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: stateDirectory, withIntermediateDirectories: true)
    try Data(#"{"onboardingComplete":true}"#.utf8)
      .write(to: stateDirectory.appending(path: "settings.json"))
    let url = Self.appURL()
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: url.path), "No built app at \(url.path)")
    app = XCUIApplication(url: url)
    app.launchArguments = languageArguments
    app.launchEnvironment["DILATED_STATE_DIR"] = stateDirectory.path
    // Skips the helper migration and permission probe, and never opens the app group.
    app.launchEnvironment["DILATED_UI_SMOKE"] = "1"
    app.launch()
  }

  override func tearDown() async throws {
    if app?.state != .notRunning { app?.terminate() }
    if let stateDirectory {
      try? FileManager.default.removeItem(at: stateDirectory)
    }
  }

  var statusItem: XCUIElement {
    app.descendants(matching: .statusItem).firstMatch
  }

  /// The open status item menu. The app menu bar carries its own About Dilated, Settings… and
  /// Quit Dilated, so a query over `app.menuItems` can land on the wrong copy. "Keep Awake" and
  /// "Why is my Mac awake?" exist only in the status menu, so the menu that contains "Keep Awake"
  /// is the status menu, and every lookup is scoped to it.
  var statusMenu: XCUIElement {
    app.menus.containing(NSPredicate(format: "title == %@", keepAwakeTitle)).firstMatch
  }

  /// German puts a non-breaking space before "…", and XCUITest reports it as a plain one.
  static func spellings(of text: String) -> [String] {
    [text, text.replacingOccurrences(of: "\u{00A0}", with: " ")]
  }

  /// A descendant of the status menu with this title. There's no fallback: if the status menu lost
  /// the item, the returned element doesn't exist and the assertion fails.
  func statusMenuItem(_ title: String) -> XCUIElement {
    statusMenu.menuItems.matching(NSPredicate(format: "title IN %@", Self.spellings(of: title)))
      .firstMatch
  }

  func openMenu() {
    XCTAssertTrue(statusItem.waitForExistence(timeout: 30), "The status item never appeared")
    statusItem.click()
    XCTAssertTrue(
      statusMenuItem(keepAwakeTitle).waitForExistence(timeout: 10), "The status menu never opened")
  }
}

@MainActor
final class DilatedSmokeTests: DilatedSmokeTestCase {

  func testStatusItemAppearsAndAppStaysRunning() {
    XCTAssertTrue(statusItem.waitForExistence(timeout: 30), "The status item never appeared")
    XCTAssertNotEqual(app.state, .notRunning)
  }

  func testMenuShowsItsMainItems() {
    openMenu()
    for title in Self.menuItems {
      XCTAssertTrue(statusMenuItem(title).exists, "Menu item \(title) is missing")
    }
  }

  func testSettingsWindowOpensFromTheMenu() {
    openMenu()
    statusMenuItem("Settings…").click()
    XCTAssertTrue(
      app.windows["Dilated Settings"].waitForExistence(timeout: 15),
      "The Settings window never appeared")
  }

  func testSettingsKeyboardNavigationAtMinimumSize() {
    openMenu()
    statusMenuItem("Settings…").click()
    let window = app.windows["Dilated Settings"]
    XCTAssertTrue(window.waitForExistence(timeout: 15))
    XCTAssertEqual(window.frame.width, 900, accuracy: 2)
    func checkPage(_ page: String) {
      let heading = window.staticTexts["pane." + page]
      XCTAssertTrue(heading.waitForExistence(timeout: 5), page)
      let row = window.buttons["settings." + page]
      XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5), page)
      XCTAssertTrue(row.isSelected, page)
    }
    func walk(_ pages: [String], each: (String) -> Void = { _ in }) {
      checkPage(pages[0])
      for page in pages.dropFirst() {
        app.typeKey(.downArrow, modifierFlags: [])
        checkPage(page)
        each(page)
      }
      for page in pages.dropLast().reversed() {
        app.typeKey(.upArrow, modifierFlags: [])
        checkPage(page)
      }
    }
    // "Settings…" opens the panel over the Awake page.
    XCTAssertTrue(window.staticTexts["pane.General"].waitForExistence(timeout: 5))
    app.typeKey(.escape, modifierFlags: [])
    XCTAssertTrue(window.staticTexts["pane.General"].waitForNonExistence(timeout: 5))
    window.buttons["settings.Overview"].click()
    walk(["Overview", "Triggers", "Agents", "Closed Lid", "History"])

    window.buttons["settings.Settings"].click()
    window.buttons["settings.General"].click()
    walk([
      "General", "Keep Awake", "Battery & Safety", "Menu Bar", "Keyboard Shortcuts",
      "Notifications & Sounds", "Keep Drives Awake", "Advanced", "About",
    ]) { page in
      guard page == "Keyboard Shortcuts" else { return }
      window.buttons["shortcut.toggle"].click()
      let sheet = window.sheets.firstMatch
      XCTAssertTrue(sheet.waitForExistence(timeout: 5))
      app.typeKey(.escape, modifierFlags: [])
      XCTAssertTrue(sheet.waitForNonExistence(timeout: 5))
      window.buttons["settings.Keyboard Shortcuts"].click()
    }
    window.buttons["settings.close"].click()
    XCTAssertTrue(window.staticTexts["pane.General"].waitForNonExistence(timeout: 5))
  }

  func testQuitFromTheMenuEndsTheApp() {
    openMenu()
    statusMenuItem("Quit Dilated").click()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "Dilated didn't quit")
  }

  /// A Mac where sleep was never disabled and closed-lid was never set up, with the closed-lid
  /// service running over a runner that refuses like a missing sudo rule.
  private func relaunchAsFreshMac() async throws {
    app.terminate()
    app.launchEnvironment["DILATED_UI_SMOKE_FRESH_MAC"] = "1"
    app.launch()
    XCTAssertTrue(statusItem.waitForExistence(timeout: 30), "The status item never appeared")
    // Long enough for the service's first reading, which is what used to refuse the quit.
    try await Task.sleep(for: .seconds(3))
  }

  private func openSettings() -> XCUIElement {
    openMenu()
    statusMenuItem("Settings…").click()
    let window = app.windows["Dilated Settings"]
    XCTAssertTrue(window.waitForExistence(timeout: 15), "The Settings window never appeared")
    return window
  }

  private func assertQuitsPromptly() {
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 8), "Dilated didn't quit")
  }

  func testFreshMacQuitsFromTheMenu() async throws {
    try await relaunchAsFreshMac()
    openMenu()
    statusMenuItem("Quit Dilated").click()
    assertQuitsPromptly()
  }

  func testFreshMacQuitsWithCommandQ() async throws {
    try await relaunchAsFreshMac()
    _ = openSettings()
    app.typeKey("q", modifierFlags: .command)
    assertQuitsPromptly()
  }

  func testFreshMacQuitsWithCommandQWhileASheetIsOpen() async throws {
    try await relaunchAsFreshMac()
    let window = openSettings()
    window.buttons["settings.Keyboard Shortcuts"].click()
    let record = window.buttons["shortcut.toggle"]
    XCTAssertTrue(record.waitForExistence(timeout: 5))
    record.click()
    XCTAssertTrue(window.sheets.firstMatch.waitForExistence(timeout: 5))
    app.typeKey("q", modifierFlags: .command)
    assertQuitsPromptly()
  }
}
