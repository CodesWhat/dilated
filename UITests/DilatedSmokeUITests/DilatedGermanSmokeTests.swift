import XCTest

/// The same packaged app launched in German. Expected text is read by English key from the
/// bundle's compiled German table, so rewording a translation doesn't break these tests.
/// It has no tests itself. CI-only, like `DilatedSmokeTests`.
@MainActor
class DilatedGermanTestCase: DilatedSmokeTestCase {
  private(set) var strings: [String: String] = [:]

  override var languageArguments: [String] {
    ["-AppleLanguages", "(de)", "-AppleLocale", "de_DE"]
  }

  override func setUp() async throws {
    try await super.setUp()
    keepAwakeTitle = try german("Keep Awake")
  }

  override func seedState() throws {
    try super.seedState()
    // Read before the launch, so a seeding subclass can use German text too.
    let table = Self.appURL().appending(path: "Contents/Resources/de.lproj/Localizable.strings")
    strings = try XCTUnwrap(
      NSDictionary(contentsOf: table) as? [String: String], "No German table at \(table.path)")
  }

  func german(_ key: String) throws -> String {
    let value = try XCTUnwrap(strings[key], "No German for \(key)")
    XCTAssertNotEqual(value, key, "German for \(key) is still the English")
    return value
  }

  func attachScreenshot(of element: XCUIElement, named name: String) {
    let attachment = XCTAttachment(screenshot: element.screenshot())
    attachment.name = "de " + name
    attachment.lifetime = .keepAlways
    add(attachment)
  }
}

/// The menu, the pages and the duration prompts. Nothing here starts a hold: each prompt is
/// cancelled.
@MainActor
final class DilatedGermanSmokeTests: DilatedGermanTestCase {
  /// The English title of each page and pane whose identifier isn't already that title.
  private static let titles = [
    "Overview": "Awake", "Closed Lid": "Closed lid", "Keep Awake": "Keep awake",
    "Battery & Safety": "Battery and safety", "Menu Bar": "Menu bar",
    "Keyboard Shortcuts": "Shortcuts", "Notifications & Sounds": "Notifications",
    "Keep Drives Awake": "Drives",
  ]

  func testMenuShowsItsMainItemsInGerman() throws {
    openMenu()
    attachScreenshot(of: statusMenu, named: "status menu")
    for key in Self.menuItems {
      XCTAssertTrue(statusMenuItem(try german(key)).exists, "Menu item \(key) is missing")
    }
  }

  func testEveryPageAndSettingsPaneHasItsGermanHeading() throws {
    openMenu()
    statusMenuItem(try german("Settings…")).click()
    let window = app.windows[try german("Dilated Settings")]
    XCTAssertTrue(window.waitForExistence(timeout: 15), "The Settings window never appeared")
    // "Settings…" opens the panel, which covers the sidebar.
    window.buttons["settings.close"].click()
    XCTAssertTrue(window.staticTexts["pane.General"].waitForNonExistence(timeout: 5))
    for page in Self.mainPages {
      let row = window.buttons["settings." + page]
      row.click()
      XCTAssertEqual(row.label, try german(Self.titles[page] ?? page), page)
      if page == "Overview" {
        // The Awake page has no title. Its heading is what the Mac is doing.
        let statement = heading(page, in: window)
        XCTAssertTrue(statement.waitForExistence(timeout: 5), page)
        let shown = statement.label + " " + (statement.value as? String ?? "")
        for key in ["Dilated isn't keeping your Mac awake", "Ready when you are"] {
          XCTAssertTrue(shown.contains(try german(key)), "The Awake page is missing \(key)")
        }
      } else {
        try checkTitle(page, in: window)
      }
      attachScreenshot(of: window, named: "page \(page)")
    }
    window.buttons["settings.Settings"].click()
    for pane in Self.panes {
      window.buttons["settings." + pane].click()
      try checkTitle(pane, in: window)
      attachScreenshot(of: window, named: "settings \(pane)")
    }
  }

  private func checkTitle(_ page: String, in window: XCUIElement) throws {
    let heading = window.staticTexts["pane." + page]
    XCTAssertTrue(heading.waitForExistence(timeout: 5), page)
    let value = heading.value as? String ?? ""
    XCTAssertEqual(
      value.isEmpty ? heading.label : value, try german(Self.titles[page] ?? page), page)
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
