import XCTest

/// Launches the built `build/Dilated.app` against a disposable state directory with onboarding
/// marked complete, then checks the status item, its menu, the Settings window and Quit.
/// The bundle is a release-style build with updates disabled, and nothing here clicks an item
/// that installs the closed-lid permission, registers a login item or starts a hold.
/// CI-only: these tests drive the real menu bar, so run them by hand only on a machine you are not using.
@MainActor
final class DilatedSmokeTests: XCTestCase {
  private static let menuItems = [
    "Keep Awake", "Keep awake for", "Why is my Mac awake?", "Settings…", "About Dilated",
    "Quit Dilated",
  ]

  private var app: XCUIApplication!
  private var stateDirectory: URL!

  /// `DILATED_APP_PATH` (passed as `TEST_RUNNER_DILATED_APP_PATH` to xcodebuild) overrides the default of `build/Dilated.app` at the repo root.
  private static func appURL() -> URL {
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

  private var statusItem: XCUIElement {
    app.descendants(matching: .statusItem).firstMatch
  }

  /// The app menu bar carries its own Settings… and Quit Dilated, so a bare `app.menuItems[title]`
  /// matches twice. Take the one in the open status item menu, which is the hittable copy.
  private func statusMenuItem(_ title: String) -> XCUIElement {
    let matches = app.menuItems.matching(NSPredicate(format: "title == %@", title))
    return matches.allElementsBoundByIndex.first(where: \.isHittable) ?? matches.firstMatch
  }

  private func openMenu() {
    XCTAssertTrue(statusItem.waitForExistence(timeout: 30), "The status item never appeared")
    statusItem.click()
    XCTAssertTrue(
      statusMenuItem("Quit Dilated").waitForExistence(timeout: 10), "The menu never opened")
  }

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

  func testQuitFromTheMenuEndsTheApp() {
    openMenu()
    statusMenuItem("Quit Dilated").click()
    XCTAssertTrue(app.wait(for: .notRunning, timeout: 15), "Dilated didn't quit")
  }
}
