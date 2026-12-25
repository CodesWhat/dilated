import XCTest

/// The same packaged app launched in German. Expected text is read by English key from the
/// bundle's compiled German table, so rewording a translation doesn't break these tests.
/// Nothing here starts a hold: each duration prompt is cancelled.
/// CI-only, like `DilatedSmokeTests`.
@MainActor
final class DilatedGermanSmokeTests: DilatedSmokeTestCase {
  /// Keys whose German is the same word as the English, so they can't be told apart by value.
  private static let sameInGerman: Set<String> = ["Automation"]

  private var strings: [String: String] = [:]

  override var languageArguments: [String] {
    ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
  }

  override func setUp() async throws {
    try await super.setUp()
    let table = Self.appURL().appending(path: "Contents/Resources/de.lproj/Localizable.strings")
    strings = try XCTUnwrap(
      NSDictionary(contentsOf: table) as? [String: String], "No German table at \(table.path)")
    keepAwakeTitle = try german("Keep Awake")
  }

  private func german(_ key: String) throws -> String {
    let value = try XCTUnwrap(strings[key], "No German for \(key)")
    if !Self.sameInGerman.contains(key) {
      XCTAssertNotEqual(value, key, "German for \(key) is still the English")
    }
    return value
  }

  private func attachScreenshot(of element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = "de " + name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testMenuShowsItsMainItemsInGerman() throws {
    openMenu()
    attachScreenshot(of: statusMenu, named: "status menu")
    for key in Self.menuItems {
      XCTAssertTrue(statusMenuItem(try german(key)).exists, "Menu item \(key) is missing")
    }
  }

  func testEverySettingsPageHasItsGermanHeading() throws {
    openMenu()
    statusMenuItem(try german("Settings…")).click()
    let window = app.windows[try german("Dilated Settings")]
    XCTAssertTrue(window.waitForExistence(timeout: 15), "The Settings window never appeared")
    window.buttons["settings.Overview"].click()
    for (index, page) in Self.pages.enumerated() {
      if index > 0 { app.typeKey(.downArrow, modifierFlags: []) }
      let heading = window.staticTexts["pane." + page]
      XCTAssertTrue(heading.waitForExistence(timeout: 5), page)
      let value = heading.value as? String ?? ""
      // The page draws its heading in capitals.
      XCTAssertEqual(value.isEmpty ? heading.label : value, try german(page).uppercased(), page)
      attachScreenshot(of: window, named: "settings \(page)")
    }
  }

  func testForADurationPromptIsGermanAndCancels() throws {
    try checkPrompt(
      item: "For a duration…", message: "Keep awake for",
      detail: "Enter 90m, 2h30, for 1 hour or until 5pm.")
  }

  func testUntilATimePromptIsGermanAndCancels() throws {
    try checkPrompt(
      item: "Until a time…", message: "Keep awake until",
      detail: "Enter a time such as 17:00, 5pm or tomorrow 9am. A past time means tomorrow.")
  }

  /// Opens a prompt from the "Keep awake for" submenu, reads it and cancels it.
  private func checkPrompt(item: String, message: String, detail: String) throws {
    openMenu()
    statusMenuItem(try german("Keep awake for")).click()
    let choice = statusMenuItem(try german(item))
    XCTAssertTrue(choice.wait(for: \.isHittable, toEqual: true, timeout: 5), item)
    choice.click()
    let alert = app.dialogs.firstMatch
    XCTAssertTrue(alert.waitForExistence(timeout: 10), "\(item) opened no prompt")
    attachScreenshot(of: alert, named: "prompt \(message)")
    for key in [message, detail] {
      let texts = Self.spellings(of: try german(key))
      let shown = alert.staticTexts.matching(
        NSPredicate(format: "value IN %@ OR label IN %@", texts, texts))
      XCTAssertTrue(shown.firstMatch.exists, "The prompt is missing \(key)")
    }
    XCTAssertTrue(alert.buttons[keepAwakeTitle].exists, "The prompt has no Keep Awake button")
    let cancel = alert.buttons[try german("Cancel")]
    XCTAssertTrue(cancel.exists, "The prompt has no Cancel button")
    cancel.click()
    XCTAssertTrue(alert.waitForNonExistence(timeout: 5), "The prompt didn't close")
    // With a hold running this item reads Stop, so finding Keep Awake shows none started.
    openMenu()
    attachScreenshot(of: statusMenu, named: "status menu after \(message)")
  }
}
