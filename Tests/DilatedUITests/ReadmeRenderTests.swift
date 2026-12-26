// Draws the README pictures offscreen at 2x. Run scripts/render-readme.sh.
import AppKit
import DilatedControl
import DilatedCore
import ObjectiveC
import SwiftUI
import Testing

@testable import DilatedUI

#if !MAS_CHANNEL
  /// The real Settings window, title bar included, never ordered front, in English and light
  /// appearance with made-up data. `DILATED_README_PICTURES_DIR` is where the PNGs go. The rules,
  /// history and time of day match `DilatedReadmePictureTests`.
  @MainActor
  @Suite(
    .enabled(if: ProcessInfo.processInfo.environment["DILATED_README_PICTURES_DIR"] != nil))
  struct ReadmeRenderTests {
    private final class Quiet: AssertionControlling {
      let activeTypes: Set<String> = ["PreventUserIdleSystemSleep"]
      func synchronize(holds: [Hold], now: Date) throws {}
      func releaseAll() {}
    }
    private final class SilentFeedback: FeedbackService, FeedbackSoundPlaying {
      func authorization() async -> FeedbackAuthorization { .allowed }
      func requestAuthorization() async throws -> FeedbackAuthorization { .allowed }
      func send(_ notice: FeedbackNotice) async throws {}
      func cancel(_ ids: [UUID]) {}
      func play(_ choice: FeedbackSound) throws {}
      func stop() {}
    }

    private static let points = NSSize(width: 1200, height: 820)
    private static let scale = 2
    /// The window's corner radius, which the window server applies on screen.
    private static let cornerRadius: CGFloat = 16
    private static let root = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    @Test func pictures() async throws {
      let output = URL(
        fileURLWithPath: try #require(
          ProcessInfo.processInfo.environment["DILATED_README_PICTURES_DIR"]))
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
      // About three in the afternoon, whenever this runs. Etc zones count the other way.
      var utc = Calendar(identifier: .gregorian)
      utc.timeZone = .gmt
      let hoursFromGMT = (15 - utc.component(.hour, from: Date()) + 36) % 24 - 12
      setenv("TZ", hoursFromGMT == 0 ? "Etc/GMT" : String(format: "Etc/GMT%+d", -hoursFromGMT), 1)
      tzset()
      NSTimeZone.resetSystemTimeZone()

      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      NSApp.appearance = NSAppearance(named: .aqua)
      NSApp.applicationIconImage = try #require(
        NSImage(contentsOf: Self.root.appendingPathComponent("packaging/Dilated.icns")))
      let version = try #require(
        NSDictionary(contentsOf: Self.root.appendingPathComponent("packaging/Version.plist"))
          as? [String: Any])

      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      let home = directory.appendingPathComponent("home")
      defer { try? FileManager.default.removeItem(at: directory) }
      try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
      try Data(#"{"onboardingComplete":true}"#.utf8).write(
        to: directory.appendingPathComponent("settings.json"))
      try Data(Self.triggers.utf8).write(to: directory.appendingPathComponent("triggers.json"))
      try Data(try Self.exampleHistory().utf8).write(
        to: directory.appendingPathComponent("history.jsonl"))
      for (tool, path) in [
        (AgentHookTool.claude, ".claude/settings.json"), (.codex, ".codex/hooks.json"),
      ] {
        try AgentHookInstallation(
          settingsURL: home.appendingPathComponent(path), executable: AgentSettings.executable,
          tool: tool
        ).install()
      }

      let model = UISmokeIsolation.makeModel(
        endpoint: .init(stateDirectory: directory),
        power: { .init(onBattery: false) }, assertions: Quiet())
      defer { model.shutdown() }
      model.runningApps = .init(
        list: { [] }, isRunning: { _ in false }, observeTermination: { _ in {} })
      let feedback = SilentFeedback()
      model.feedback = FeedbackController(service: feedback, sounds: feedback)
      await model.closedLidPermission.refresh()

      let settings = SettingsWindow(model: model) { content in
        content.inspector = Self.inspector
        content.drives = { [] }
        content.lockDelay = { .immediate }
        content.agentHome = home
        content.bundleInfo = version
      }
      let window = try #require(settings.window)
      window.appearance = NSAppearance(named: .aqua)
      window.setContentSize(Self.points)
      settings.markPresented()
      defer { window.contentView = nil }

      // A page picked after the window is up takes keyboard focus, as a clicked row does.
      func picture(_ name: String) async throws {
        try await Task.sleep(for: .milliseconds(600))
        try Self.write(window, to: output.appendingPathComponent(name + ".png"))
      }
      try await Task.sleep(for: .milliseconds(300))
      for (page, name) in [
        (SettingsPage.triggers, "triggers"), (.agents, "agents"), (.statistics, "history"),
      ] {
        settings.navigate(to: page)
        try await picture(name)
      }
      for (downs, pane, name) in [
        (1, SettingsPage.keepAwake, "keep-awake"), (2, .safety, "battery-and-safety"),
      ] {
        settings.navigate(to: .general)
        try await Task.sleep(for: .milliseconds(400))
        // The panel opens in its search field. Tab moves to the list, the arrow keys move down it.
        for key in [Key.tab] + Array(repeating: .down, count: downs) {
          try Self.press(key, in: window)
          try await Task.sleep(for: .milliseconds(150))
        }
        #expect(settings.navigation.pane == pane)
        try await picture(name)
        settings.navigation.closePanel()
        try await Task.sleep(for: .milliseconds(200))
      }
      model.start(duration: 7200)
      #expect(model.engine.holds.count == 1)
      settings.navigate(to: .overview)
      // A few seconds into the timer, as in the app.
      try await Task.sleep(for: .seconds(2))
      model.tick()
      try await picture("awake")
      #expect(!window.isVisible)
    }

    private enum Key { case tab, down }

    private static func press(_ key: Key, in window: NSWindow) throws {
      let characters = key == .tab ? "\t" : "\u{F701}"
      let event = try #require(
        NSEvent.keyEvent(
          with: .keyDown, location: .zero,
          modifierFlags: key == .tab ? [] : [.numericPad, .function],
          timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
          context: nil, characters: characters, charactersIgnoringModifiers: characters,
          isARepeat: false, keyCode: key == .tab ? 48 : 125))
      window.sendEvent(event)
    }

    /// The window is never on screen, so its buttons would draw as inactive. It answers that it's
    /// key while `body` draws, and only then. Changing the window's class instead would break the
    /// key value observers on it.
    private static func asKey(_ window: NSWindow, _ body: () -> Void) throws {
      let yes: @convention(block) (AnyObject) -> Bool = { _ in true }
      let replacement = imp_implementationWithBlock(yes)
      var originals: [(Method, IMP)] = []
      defer {
        for (method, original) in originals { method_setImplementation(method, original) }
        imp_removeBlock(replacement)
      }
      for name in ["isKeyWindow", "isMainWindow", "_hasActiveAppearance"] {
        let method = try #require(class_getInstanceMethod(type(of: window), Selector((name))))
        originals.append((method, method_setImplementation(method, replacement)))
      }
      body()
    }

    /// The content view's superview draws the title bar and its three buttons.
    private static func write(_ window: NSWindow, to file: URL) throws {
      let frame = try #require(window.contentView?.superview)
      #expect(frame.bounds.size == points)
      frame.layoutSubtreeIfNeeded()
      let width = Int(points.width) * scale
      let height = Int(points.height) * scale
      let blank = try #require(
        NSBitmapImageRep(
          bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
          samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .calibratedRGB,
          bytesPerRow: 0, bitsPerPixel: 0)?.retagging(with: .sRGB))
      blank.size = points
      try asKey(window) { frame.cacheDisplay(in: frame.bounds, to: blank) }
      let source = try #require(blank.cgImage)
      let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
      let context = try #require(
        CGContext(
          data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
          space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
      let bounds = CGRect(x: 0, y: 0, width: width, height: height)
      let radius = cornerRadius * CGFloat(scale)
      context.addPath(
        CGPath(roundedRect: bounds, cornerWidth: radius, cornerHeight: radius, transform: nil))
      context.clip()
      context.draw(source, in: bounds)
      let image = try #require(context.makeImage())
      try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        .write(to: file)
    }

    /// Two made-up apps, shown as apps rather than unnamed processes.
    private static func inspector() -> AwakeInspectorModel {
      AwakeInspectorModel(
        read: {
          .init(
            appPID: 1,
            assertions: [
              .init(
                pid: 501, processName: "Music", type: "PreventUserIdleSystemSleep",
                name: "Playing audio", ours: false),
              .init(
                pid: 502, processName: "Keynote", type: "PreventUserIdleDisplaySleep",
                name: "Presenting a slideshow", ours: false),
            ], summary: [:])
        }, executablePath: { "/Applications/\($0).app" })
    }

    /// Four rules in the app's `triggers.json` format.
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

    /// Sessions over the last seven days, oldest first. Times are hours of the day.
    private static func exampleHistory() throws -> String {
      var calendar = Calendar(identifier: .gregorian)
      calendar.timeZone = .current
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
        let midnight = try #require(calendar.date(byAdding: .day, value: -day.ago, to: today))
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
#endif
