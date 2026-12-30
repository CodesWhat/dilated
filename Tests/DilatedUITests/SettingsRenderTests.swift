// Offscreen rendering pattern adapted from CodesWhat/Mouthtype, Scott Benson, MIT.
import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

@MainActor struct SettingsRenderTests {
  @Test func unreadableSettingsShowRecoveryWithoutChangingTheOriginalFile() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("settings.json")
    let original = Data("broken".utf8)
    try original.write(to: file)
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let size = SettingsTheme.windowSize
    let view = NSHostingView(
      rootView: SettingsContent(model: model, navigation: .loaded()).frame(
        width: size.width, height: size.height))
    view.setFrameSize(size)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= 900 && bitmap.pixelsHigh >= 620)
    #expect(model.settingsRecoveryIssue != nil && model.engine.holds.isEmpty)
    #expect(try Data(contentsOf: file) == original)
    if let output = ProcessInfo.processInfo.environment["DILATED_SETTINGS_PREVIEWS"] {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(
        to: destination.appendingPathComponent("settings-recovery.png"))
    }
  }
  @Test func closedLidSettingsRenderWithoutInstallingOrStartingTheHelper() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.start(duration: 3600)
    let view = NSHostingView(
      rootView: ClosedLidSettings(model: model).padding(28).frame(width: 660)
        .background(DesignPalette.bg).foregroundStyle(DesignPalette.ink)
        .font(DesignFont.sans(13)))
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= 660)
    #expect(model.closedLid.state == nil)
    #expect(!model.engine.desiredState.closedLid)
    if let output = ProcessInfo.processInfo.environment["DILATED_SETTINGS_PREVIEWS"] {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(
        to: destination.appendingPathComponent("closed-lid-settings.png"))
    }
  }
  @Test(arguments: [false, true])
  func batteryAndSafetyRendersTheHeatStopInLightAndDark(dark: Bool) throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let navigation = SettingsNavigation.loaded()
    navigation.show(.safety)
    // Tall enough to show the whole page, at the narrowest width the window allows.
    let size = NSSize(width: SettingsTheme.minimumSize.width, height: 1100)
    let view = NSHostingView(
      rootView: SettingsContent(model: model, navigation: navigation)
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, dark ? .dark : .light))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered,
      defer: false)
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = view
    view.setFrameSize(size)
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(!window.isVisible)
    #expect(bitmap.pixelsWide >= 860)
    if let output = ProcessInfo.processInfo.environment["DILATED_SETTINGS_PREVIEWS"] {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(
        to: destination.appendingPathComponent(dark ? "safety-dark.png" : "safety-light.png"))
    }
  }

  /// The pages shown in the README. Set `DILATED_SETTINGS_PREVIEWS` to write them out.
  @Test(arguments: [
    (SettingsPage.overview, "overview"), (.keepAwake, "keep-awake"),
    (.triggers, "triggers"), (.safety, "safety"),
  ])
  func readmePagesRenderAtTheDefaultWindowSize(page: SettingsPage, name: String) throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.settings.onboardingComplete = true
    model.settings.defaultMinutes = 15
    model.stopAll()
    let navigation = SettingsNavigation.loaded()
    navigation.show(page)
    let size = SettingsTheme.windowSize
    let view = NSHostingView(
      rootView: SettingsContent(model: model, navigation: navigation)
        .frame(width: size.width, height: size.height)
        .environment(\.colorScheme, .light).environment(\.controlActiveState, .key)
        .environment(\.appearsActive, true))
    let window = NSWindow(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered,
      defer: false)
    window.appearance = NSAppearance(named: .aqua)
    window.contentView = view
    view.setFrameSize(size)
    view.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    window.makeFirstResponder(nil)
    RunLoop.main.run(until: Date().addingTimeInterval(0.1))
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(!window.isVisible && model.engine.holds.isEmpty)
    #expect(bitmap.pixelsWide >= 900 && bitmap.pixelsHigh >= 620)
    if let output = ProcessInfo.processInfo.environment["DILATED_SETTINGS_PREVIEWS"] {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(
        to: destination.appendingPathComponent("readme-\(name).png"))
    }
  }

  @Test func triggerEditorRendersRealConditionsWithoutStartingAHold() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let bluetooth = try #require(BluetoothDeviceIdentity(address: "01:23:45:67:89:ab"))
    var rule = TriggerRule(
      name: "Editor on AC",
      criteria: [
        .remoteSession(kind: .either),
        .application(bundleID: "com.apple.TextEdit", frontmostOnly: true), .power(onBattery: false),
        .schedule(.init(weekdays: [2, 3, 4, 5, 6], startMinute: 540, endMinute: 1020)),
        .volume(path: "/"), .cpu(percent: 20, atLeast: true), .idle(seconds: 300, atLeast: false),
        .bluetooth(device: bluetooth, name: "Saved studio device"),
      ])
    rule.closedLid = true
    let view = NSHostingView(rootView: TriggerRuleEditor(rule: rule, save: { _ in }, remove: {}))
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= 560 && bitmap.pixelsHigh >= 600)
    if let output = ProcessInfo.processInfo.environment["DILATED_SETTINGS_PREVIEWS"] {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(
        to: destination.appendingPathComponent("trigger-editor.png"))
    }
  }

  @Test func savedClosedLidTriggerControlsRenderWithoutArmingOrStartingAHelper() throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    let view = NSHostingView(
      rootView: TriggersSettings(model: model).padding(28).frame(width: 700))
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= 700)
    #expect(model.armedClosedLidTriggers.isEmpty && model.engine.holds.isEmpty)
    #expect(model.closedLid.state == nil && !model.closedLid.pendingEnable)
  }

  @Test func customGlyphControlsRenderWithAnImportedImage() throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let bundled = try #require(Glyph.bugEyes.image(frame: "on0"))
    let bitmap = try #require(bundled.representations.last as? NSBitmapImageRep)
    let data = try #require(bitmap.representation(using: .png, properties: [:]))
    model.settings.customGlyph = try CustomGlyphStore(directory: directory).save(
      data, name: "Imported eyes")
    model.settings.customIdleGlyph = try CustomGlyphStore(directory: directory).save(
      data, name: "Idle eyes")
    model.settings.useCustomGlyph = true
    let view = NSHostingView(
      rootView: CustomGlyphSettingsView(model: model).padding(28).frame(width: 700))
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let image = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: image)
    #expect(image.pixelsWide >= 700)
    #expect(model.settings.useCustomGlyph && model.engine.holds.isEmpty)
  }

  @Test func notificationAndSoundControlsRenderWithoutPromptingOrPlaying() throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let view = NSHostingView(
      rootView: FeedbackSettingsView(model: model).padding(28).frame(width: 700))
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= 700)
    #expect(!model.settings.feedback.notifications && !model.settings.feedback.startSound)
    #expect(model.engine.holds.isEmpty && !model.feedback.requestingPermission)
  }

  @Test func eventActionsRenderWithoutRunningAnything() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = FakeEventRunner()
    runner.files = ["notify.sh"]
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, eventRunner: runner)
    defer { model.shutdown() }
    model.settings.eventActions = [
      .init(event: .holdStarted, kind: .shortcut, name: "Lights on"),
      .init(event: .holdEnded, kind: .script, name: "notify.sh"),
      .init(event: .closedLidStopped, kind: .script, name: "gone.sh"),
    ]
    model.eventActionIssue = "gone.sh: It isn't in the scripts folder, or it isn't executable."
    for dark in [false, true] {
      let view = NSHostingView(
        rootView: EventActionSettings(model: model).padding(28).frame(width: 660)
          .background(DesignPalette.bg).foregroundStyle(DesignPalette.ink)
          .font(DesignFont.sans(13)).environment(\.colorScheme, dark ? .dark : .light))
      view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      view.setFrameSize(view.fittingSize)
      view.layoutSubtreeIfNeeded()
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      #expect(bitmap.pixelsWide >= 660 && bitmap.pixelsHigh >= 200)
      if let output = ProcessInfo.processInfo.environment["DILATED_SETTINGS_PREVIEWS"] {
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:])).write(
          to: destination.appendingPathComponent(
            dark ? "event-actions-dark.png" : "event-actions-light.png"))
      }
    }
    #expect(runner.runs.isEmpty && model.engine.holds.isEmpty)
  }

  @Test func driveAliveSettingsRenderWithWritesDisabled() throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.settings.driveAlive.volumes = [
      .init(id: "test-mode-always", name: "Always", path: "/Volumes/NotMountedA", mode: .always),
      .init(id: "test-mode-awake", name: "Awake", path: "/Volumes/NotMountedB", mode: .awakeOnly),
    ]
    let view = NSHostingView(
      rootView: DriveAliveSettingsView(model: model).padding(28).frame(width: 700))
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= 700)
    #expect(!model.settings.driveAlive.enabled && model.engine.holds.isEmpty)
  }

  @Test func historyRendersActiveAndCompletedReasonsAlongsidePowerEvents() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var history = SessionHistory()
    history.recordPowerEvent(
      .init(
        kind: .wake, at: Date(), cause: "LidOpen", assertionTypes: ["PreventUserIdleSystemSleep"],
        holdLabels: ["Build"]))
    try HistoryStore(directory: directory).save(history)
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.start(duration: 60)
    model.stopAll()
    model.start(duration: 120)
    let view = NSHostingView(rootView: HistorySettings(model: model).padding(28).frame(width: 700))
    view.setFrameSize(view.fittingSize)
    view.layoutSubtreeIfNeeded()
    let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
    view.cacheDisplay(in: view.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= 700)
    #expect(model.history.records.count == 1 && model.history.active.count == 1)
    #expect(model.history.powerEvents == history.powerEvents)
  }

  private func historyTexts(_ model: AppModel) throws -> [String] {
    try HistorySettings(model: model).inspect().findAll(ViewType.Text.self).compactMap {
      try? $0.string()
    }
  }

  @Test func damagedSleepAndWakeLogShowsItsMessageAndClearButton() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("malformed log\n".utf8).write(
      to: directory.appendingPathComponent("history-power.jsonl"))
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let issue = try #require(model.history.powerIssue)
    let texts = try historyTexts(model)
    #expect(texts.contains(issue))
    #expect(
      texts.contains(
        "Clear the damaged sleep and wake log to resume recording. You can still use and export awake history."
      ))
    #expect(!texts.contains { $0.hasPrefix("No sleep or wake events") })
    _ = try HistorySettings(model: model).inspect().find(
      button: "Clear damaged sleep and wake log…")
  }

  @Test(arguments: [false, true])
  func emptySleepAndWakeHistoryExplainsWhetherRecordingIsOn(recording: Bool) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.settings.powerHistoryEnabled = recording
    let on = "No sleep or wake events recorded yet."
    let off = "Turn on sleep and wake recording to add events here."
    let texts = try historyTexts(model)
    #expect(texts.contains(recording ? on : off))
    #expect(!texts.contains(recording ? off : on))
    #expect(throws: (any Error).self) {
      try HistorySettings(model: model).inspect().find(
        button: "Clear damaged sleep and wake log…")
    }
  }

  @Test(arguments: [25, 26])
  func sleepAndWakeHistoryOffersMoreOnlyAboveTwentyFiveEvents(count: Int) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var history = SessionHistory()
    for index in 0..<count {
      history.recordPowerEvent(
        .init(
          kind: .wake, at: Date().addingTimeInterval(Double(index - count)),
          cause: "Cause \(index)",
          assertionTypes: []))
    }
    try HistoryStore(directory: directory).save(history)
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let texts = try historyTexts(model)
    // A row's layout alternatives each repeat its text, so count distinct details.
    #expect(Set(texts.filter { $0.contains("Cause: ") }).count == 25)
    // Newest first, so only the oldest event falls past the first page.
    #expect(texts.contains { $0.contains("Cause: Cause \(count - 1)\n") })
    #expect(texts.contains { $0.contains("Cause: Cause 0\n") } == (count == 25))
    let more = try? HistorySettings(model: model).inspect().find(button: "Show more events")
    #expect((more != nil) == (count > 25))
  }

  @Test func settingsRenderInLightAndDarkWithoutShowingAWindow() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.begin()
    model.settings.onboardingComplete = true
    model.start(duration: 3600)
    for dark in [false, true] {
      let size = SettingsTheme.windowSize
      let view = NSHostingView(
        rootView: SettingsContent(model: model, navigation: .loaded())
          .frame(width: size.width, height: size.height)
          .environment(\.colorScheme, dark ? .dark : .light))
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered,
        defer: false)
      window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.contentView = view
      view.setFrameSize(size)
      view.layoutSubtreeIfNeeded()
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
      #expect(!window.isVisible)
      #expect(bitmap.pixelsWide >= 900 && bitmap.pixelsHigh >= 620)
      if let output = ProcessInfo.processInfo.environment["DILATED_SETTINGS_PREVIEWS"] {
        let destination = URL(fileURLWithPath: output)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        try #require(bitmap.representation(using: .png, properties: [:])).write(
          to: destination.appendingPathComponent(dark ? "settings-dark.png" : "settings-light.png"))
      }
    }
  }
}
