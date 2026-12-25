// Offscreen rendering pattern follows SettingsRenderTests.
import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import Testing

@testable import DilatedUI

/// Draws every Settings page without showing a window. `DILATED_SETTINGS_PREVIEWS` writes the PNGs out,
/// `DILATED_PREVIEW_SIZE=min` draws them at the minimum window size, and `DILATED_PREVIEW_HOME` points
/// the agent hook rows at an empty home folder (run these tests on their own with it).
///
/// Not isolated: the drive list, the lock delay and the login item state are read from this Mac.
@MainActor @Suite(.serialized) struct ReadabilityRenderTests {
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

  private static var environment: [String: String] { ProcessInfo.processInfo.environment }
  private static var size: NSSize {
    environment["DILATED_PREVIEW_SIZE"] == "min"
      ? SettingsTheme.minimumSize : SettingsTheme.windowSize
  }

  private func makeModel(_ directory: URL, onboarded: Bool = true) throws -> AppModel {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    if let home = Self.environment["DILATED_PREVIEW_HOME"] {
      setenv("CFFIXED_USER_HOME", home, 1)
    }
    var history = SessionHistory()
    history.recordPowerEvent(
      .init(
        kind: .wake, at: Date(timeIntervalSince1970: 1_790_000_000), cause: "LidOpen",
        assertionTypes: ["PreventUserIdleSystemSleep"], holdLabels: ["Build"]))
    try HistoryStore(directory: directory).save(history)
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: true, batteryPercent: 72) }, assertions: Quiet())
    model.runningApps = .init(
      list: { [] }, isRunning: { _ in false }, observeTermination: { _ in {} })
    let feedback = SilentFeedback()
    model.feedback = FeedbackController(service: feedback, sounds: feedback)
    model.settings.onboardingComplete = onboarded
    try model.saveTrigger(TriggerRule(name: "Weekday build", criteria: [.process(name: "make")]))
    model.start(duration: 3600)
    return model
  }

  private func withModel(onboarded: Bool = true, _ body: (AppModel) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = try makeModel(directory, onboarded: onboarded)
    defer { model.shutdown() }
    try body(model)
  }

  private func render(_ root: some View, size: NSSize?, dark: Bool, name: String) throws {
    let view = NSHostingView(
      rootView: root.environment(\.colorScheme, dark ? .dark : .light)
        .environment(\.controlActiveState, .key).environment(\.appearsActive, true))
    view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    let target = size ?? view.fittingSize
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: target), styleMask: [], backing: .buffered,
      defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    view.setFrameSize(target)
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.15))
    window.makeFirstResponder(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(!window.isVisible)
    #expect(bitmap.pixelsWide >= Int(target.width) && bitmap.pixelsHigh >= Int(target.height))
    window.contentView = nil
    if let output = Self.environment["DILATED_SETTINGS_PREVIEWS"] {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(
        to: destination.appendingPathComponent("\(name)-\(dark ? "dark" : "light").png"))
    }
  }

  /// The window size, plus a tall frame that shows what is below the fold.
  private func renderPage(_ page: SettingsPage, model: AppModel, dark: Bool, name: String) throws {
    for (suffix, size) in [
      ("", Self.size), ("-full", NSSize(width: Self.size.width, height: 2400)),
    ] {
      let navigation = SettingsNavigation()
      navigation.show(page)
      var content = SettingsContent(model: model, solid: true, navigation: navigation)
      content.inspector = Self.fakeInspector
      try render(
        content.frame(width: size.width, height: size.height), size: size, dark: dark,
        name: name + suffix)
    }
  }

  /// The real inspector reads this Mac's power requests.
  private static func fakeInspector() -> AwakeInspectorModel {
    AwakeInspectorModel(read: {
      .init(
        appPID: 1,
        assertions: [
          .init(
            pid: 1, processName: "Dilated", type: "PreventUserIdleSystemSleep", name: "Build",
            ours: true),
          .init(
            pid: 0, processName: "powerd", type: "PreventUserIdleDisplaySleep", name: "Display on",
            ours: false),
        ], summary: [:])
    })
  }

  private static func slug(_ page: SettingsPage) -> String {
    page.rawValue.lowercased().replacingOccurrences(of: "&", with: "and")
      .replacingOccurrences(of: " ", with: "-")
  }

  @Test(arguments: SettingsPage.allCases, [false, true])
  func page(_ page: SettingsPage, dark: Bool) throws {
    try withModel { model in
      try renderPage(page, model: model, dark: dark, name: Self.slug(page))
    }
  }

  @Test(arguments: [false, true])
  func overviewWithTheFirstRunCard(dark: Bool) throws {
    try withModel(onboarded: false) { model in
      try renderPage(.overview, model: model, dark: dark, name: "overview-first-run")
    }
  }

  @Test(arguments: [false, true])
  func sheets(dark: Bool) throws {
    try withModel { model in
      var rule = TriggerRule(
        name: "Editor on AC",
        criteria: [
          .application(bundleID: "com.apple.TextEdit", frontmostOnly: true),
          .power(onBattery: false),
          .schedule(.init(weekdays: [2, 3, 4, 5, 6], startMinute: 540, endMinute: 1020)),
        ])
      rule.closedLid = true
      try render(
        TriggerRuleEditor(rule: rule, save: { _ in }, remove: {}), size: nil, dark: dark,
        name: "sheet-trigger-editor")
      var profile = SettingsProfile(settings: model.settings)
      profile.defaultMinutes = 60
      profile.countdown = true
      try render(
        SettingsProfilePreview(model: model, profile: profile, close: {}), size: nil, dark: dark,
        name: "sheet-import-preferences")
      try render(
        ShortcutRecorderView(model: model, action: .toggle), size: nil, dark: dark,
        name: "sheet-shortcut-recorder")
    }
  }
}
