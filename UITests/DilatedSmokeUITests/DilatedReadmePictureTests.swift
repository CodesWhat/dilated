import AppKit
import XCTest

/// Takes the README pictures from the packaged app, in English, light appearance, with a
/// 1200 x 820 window and example data written here. Every name in it is made up.
///
/// Runs only when `DILATED_README_PICTURES` is 1, which the workflow sets for a manual run. Each
/// picture is attached to the result bundle as "readme <name>".
@MainActor
final class DilatedReadmePictureTests: DilatedSmokeTestCase {
  private static let size = CGSize(width: 1200, height: 820)

  /// Hours from GMT that make it about three in the afternoon for the app, whenever CI runs, so
  /// today's example sessions are in the past and fall on today.
  private let hoursFromGMT: Int = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = .gmt
    return (15 - calendar.component(.hour, from: Date()) + 36) % 24 - 12
  }()

  override var languageArguments: [String] {
    [
      "-AppleLanguages", "(en)", "-AppleLocale", "en_US",
      // Light appearance for this app only, without touching the runner's setting.
      "-NSRequiresAquaSystemAppearance", "YES",
      // No scroll bars in the pictures unless something is scrolling.
      "-AppleShowScrollBars", "WhenScrolling", "--settings",
    ]
  }

  override func setUp() async throws {
    try XCTSkipUnless(
      ProcessInfo.processInfo.environment["DILATED_README_PICTURES"] == "1",
      "The README pictures are taken only on a manual run")
    try await super.setUp()
  }

  override func configure(_ app: XCUIApplication) {
    app.launchEnvironment["DILATED_UI_SMOKE_FULL_SIZE"] = "1"
    // Etc zones count the other way: Etc/GMT-3 is three hours ahead of GMT.
    app.launchEnvironment["TZ"] =
      hoursFromGMT == 0 ? "Etc/GMT" : String(format: "Etc/GMT%+d", -hoursFromGMT)
  }

  override func seedState() throws {
    try super.seedState()
    try writeState(Self.triggers, to: "triggers.json")
    try writeState(try exampleHistory(), to: "history.jsonl")
  }

  func testReadmePictures() throws {
    let window = try openWindow()
    show("Overview", in: window)
    attach(window, named: "awake idle")

    openMenu()
    attach(statusMenu.screenshot().pngRepresentation, named: "status menu")
    app.typeKey(.escape, modifierFlags: [])

    for (page, name) in [
      ("Triggers", "triggers"), ("Agents", "agents"), ("Closed Lid", "closed lid"),
      ("History", "history"),
    ] {
      show(page, in: window)
      attach(window, named: name)
    }

    window.buttons["settings.Settings"].click()
    for (pane, name) in [
      ("General", "settings general"), ("Keep Awake", "settings keep awake"),
      ("Battery & Safety", "settings battery and safety"),
    ] {
      show(pane, in: window)
      attach(window, named: name)
    }
    window.buttons["settings.close"].click()

    show("Overview", in: window)
    window.buttons["Keep awake: 2 hours"].click()
    let stop = window.buttons["Stop all & pause automation"]
    XCTAssertTrue(stop.waitForExistence(timeout: 5), "The timer never started")
    attach(window, named: "awake timer")
    stop.click()
    XCTAssertTrue(stop.waitForNonExistence(timeout: 5), "The timer didn't stop")
  }

  func testReadmeFirstLaunchPicture() throws {
    app.terminate()
    try writeState(#"{"onboardingComplete":false}"#, to: "settings.json")
    app.launch()
    let window = try openWindow()
    XCTAssertTrue(window.buttons["Look around"].waitForExistence(timeout: 5))
    // The app only asks macOS to activate it, which a launch from the test runner may not get.
    app.activate()
    // The pointer may still rest on the status item, showing its tooltip over the window.
    window.coordinate(withNormalizedOffset: CGVector(dx: 0.75, dy: 0.9)).hover()
    let tooltip = app.helpTags.firstMatch
    XCTAssertTrue(tooltip.waitForNonExistence(timeout: 10), "A tooltip stayed")
    // A tooltip the accessibility tree doesn't list still needs a moment to fade.
    Thread.sleep(forTimeInterval: 1)
    attach(window, named: "first launch")
  }

  private func openWindow() throws -> XCUIElement {
    let window = app.windows["Dilated Settings"]
    XCTAssertTrue(window.waitForExistence(timeout: 30), "The window never appeared")
    // A screen too small for the size is reported without giving up the other pictures.
    continueAfterFailure = true
    XCTAssertEqual(window.frame.width, Self.size.width, accuracy: 2)
    XCTAssertEqual(window.frame.height, Self.size.height, accuracy: 2)
    continueAfterFailure = false
    return window
  }

  private func show(_ page: String, in window: XCUIElement) {
    let row = window.buttons["settings." + page]
    XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 5), page)
    row.click()
    XCTAssertTrue(heading(page, in: window).waitForExistence(timeout: 5), page)
  }

  private func attach(_ window: XCUIElement, named name: String) {
    let shot = window.screenshot()
    let png = Self.clearingCorners(of: shot.image, width: window.frame.width)
    XCTAssertNotNil(png, "Couldn't process the picture of \(name)")
    attachSize(of: shot.image, points: window.frame.size, named: name)
    attach(png ?? shot.pngRepresentation, named: name)
  }

  /// Says in the log and the result bundle whether this picture came out at 2x.
  private func attachSize(of image: NSImage, points: CGSize, named name: String) {
    guard let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
    let scale = String(format: "%.2f", CGFloat(pixels.width) / points.width)
    let text =
      "readme \(name): \(pixels.width) x \(pixels.height) pixels, "
      + "\(Int(points.width)) x \(Int(points.height)) points, \(scale)x"
    print(text)
    let attachment = XCTAttachment(string: text)
    attachment.name = "readme " + name + " size"
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func attach(_ png: Data, named name: String) {
    let attachment = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
    attachment.name = "readme " + name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  /// A window's screenshot is a rectangle, black outside the rounded corners. This makes the
  /// dark pixels connected to each corner transparent. Nothing in the light window is that dark
  /// near a corner, even dimmed behind the Settings panel.
  private static func clearingCorners(of image: NSImage, width points: CGFloat) -> Data? {
    guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
      let space = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: source.width, height: source.height, bitsPerComponent: 8,
        bytesPerRow: source.width * 4, space: space,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    let width = source.width
    let height = source.height
    context.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let data = context.data else { return nil }
    let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
    let reach = min(Int(32 * CGFloat(width) / points), width / 2, height / 2)
    for (cornerX, cornerY) in [
      (0, 0), (width - 1, 0), (0, height - 1), (width - 1, height - 1),
    ] {
      var waiting = [(cornerX, cornerY)]
      while let (x, y) = waiting.popLast() {
        guard x >= 0, x < width, y >= 0, y < height, abs(x - cornerX) < reach,
          abs(y - cornerY) < reach
        else { continue }
        let at = (y * width + x) * 4
        guard pixels[at + 3] != 0, max(pixels[at], pixels[at + 1], pixels[at + 2]) < 96
        else { continue }
        for channel in 0..<4 { pixels[at + channel] = 0 }
        waiting += [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)]
      }
    }
    return context.makeImage().flatMap {
      NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
    }
  }

  /// Four rules in the app's `triggers.json` format. Each has a condition no CI Mac meets, so
  /// none of them starts a hold.
  private static let triggers = """
    [
      {"id":"00000000-0000-4000-8000-000000000001","name":"Video export","enabled":true,
       "criteria":[{"process":{"name":"ffmpeg"}}],
       "displayAwake":false,"lowPowerOverride":false,"dwellSeconds":0,"graceSeconds":60},
      {"id":"00000000-0000-4000-8000-000000000002","name":"Studio hours","enabled":true,
       "criteria":[
         {"schedule":{"_0":{"weekdays":[2,3,4,5,6],"startMinute":540,"endMinute":1080}}},
         {"volume":{"path":"/Volumes/Studio"}}],
       "displayAwake":false,"lowPowerOverride":false,"dwellSeconds":0,"graceSeconds":0},
      {"id":"00000000-0000-4000-8000-000000000003","name":"Presenting","enabled":true,
       "criteria":[{"audioOutput":{"uid":"example-speaker","name":"Meeting Room Speaker"}}],
       "displayAwake":true,"lowPowerOverride":false,"dwellSeconds":0,"graceSeconds":0},
      {"id":"00000000-0000-4000-8000-000000000004","name":"Nightly backup","enabled":false,
       "criteria":[{"volume":{"path":"/Volumes/Backup"}}],
       "displayAwake":false,"lowPowerOverride":false,"dwellSeconds":0,"graceSeconds":0}
    ]
    """

  /// A finished session as the app saves it, one JSON object per line of `history.jsonl`.
  private struct Session: Encodable {
    var id = UUID()
    var holdID = UUID()
    let source: String
    let label: String
    let startedAt: Date
    let lastObservedAt: Date
    let endedAt: Date
    let endReason: String
  }

  /// Sessions over the last seven days, oldest first. Times are hours of the app's day.
  private func exampleHistory() throws -> String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = try XCTUnwrap(TimeZone(secondsFromGMT: hoursFromGMT * 3600))
    let today = calendar.startOfDay(for: Date())
    let manual = ("manual", "Manual timer", "expired")
    let claude = ("lease", "Agent claude · decided by: hook", "stopped")
    let codex = ("lease", "Agent codex · decided by: hook", "stopped")
    let export = ("trigger", "Video export", "conditionEnded")
    let build = ("cli", "Release build", "stopped")
    let days: [(ago: Int, sessions: [((String, String, String), Double, Double)])] = [
      (6, [(manual, 9, 1), (claude, 13, 2.25)]),
      (5, [(export, 10, 3.5), (build, 15.5, 0.5)]),
      (4, [(claude, 9.5, 4), (manual, 16, 2)]),
      (3, [(manual, 11, 1)]),
      (2, [(codex, 8.5, 2.5), (export, 13, 1.75), (claude, 17, 3)]),
      (1, [(build, 10, 0.75), (claude, 11.5, 5)]),
      (0, [(manual, 9, 1.5), (claude, 11, 1.25), (codex, 13.25, 0.75)]),
    ]
    let encoder = JSONEncoder()
    var lines = ""
    for day in days {
      let midnight = try XCTUnwrap(calendar.date(byAdding: .day, value: -day.ago, to: today))
      for (kind, hour, length) in day.sessions {
        let start = midnight.addingTimeInterval(hour * 3600)
        let end = start.addingTimeInterval(length * 3600)
        let line = try encoder.encode(
          Session(
            source: kind.0, label: kind.1, startedAt: start, lastObservedAt: end, endedAt: end,
            endReason: kind.2))
        lines += String(decoding: line, as: UTF8.self) + "\n"
      }
    }
    return lines
  }
}
