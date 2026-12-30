// Offscreen rendering pattern follows SettingsRenderTests.
import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import Testing

@testable import DilatedUI

/// Draws every page, every Settings pane and search, without showing a window, at the window's opening and
/// minimum sizes. `DILATED_SETTINGS_PREVIEWS` writes the PNGs out and `DILATED_PREVIEW_HOME` points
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
      list: { [] }, isRunning: { _ in false }, observeTermination: { _, _ in {} })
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
    // scripts/render-german.sh runs these with German loaded and keeps the light set.
    let german = Bundle.main.preferredLocalizations.first == "de"
    if let output = Self.environment["DILATED_SETTINGS_PREVIEWS"], !(german && dark) {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(
        to: destination.appendingPathComponent(
          "\(name)-\(german ? "de-" : "")\(dark ? "dark" : "light").png"))
    }
  }

  /// What a page is drawn with. Every value is made up; nothing comes from this Mac's use.
  struct Scene: CustomTestStringConvertible, Sendable {
    enum Holds { case none, timed, indefinite, mixed }
    var name: String
    var page = SettingsPage.overview
    var holds = Holds.none
    var week = false
    var triggers = false
    var agents = false
    var testDescription: String { name }
  }

  nonisolated static let scenes: [Scene] = [
    .init(name: "awake-timed", holds: .timed, week: true, triggers: true),
    .init(name: "awake-mixed", holds: .mixed, week: true, triggers: true),
    .init(name: "awake-indefinite", holds: .indefinite, week: true),
    .init(name: "asleep"),
    .init(name: "history-week", page: .statistics, holds: .timed, week: true),
    .init(name: "history-empty", page: .statistics),
    .init(name: "triggers-four", page: .triggers, holds: .mixed, triggers: true),
    .init(name: "agents-mixed", page: .agents, holds: .mixed, agents: true),
    .init(name: "lid-holds", page: .closedLid, holds: .mixed, triggers: true),
  ]

  private func weekOfHistory(now: Date) -> SessionHistory {
    var history = SessionHistory()
    var engine = WakeEngine()
    let calendar = Calendar.current
    let hoursByDaysAgo: [(Int, Double)] = [
      (6, 1.4), (5, 0.9), (4, 6.2), (3, 7.4), (2, 5.1), (1, 3.3), (0, 2.1),
    ]
    for (back, hours) in hoursByDaysAgo {
      let day = calendar.startOfDay(
        for: calendar.date(byAdding: .day, value: -back, to: now) ?? now)
      // Today's sessions end before now, however early the run is.
      let length = back == 0 ? min(hours * 3600, now.timeIntervalSince(day) / 2) : hours * 3600
      let start = back == 0 ? day.addingTimeInterval(length / 4) : day.addingTimeInterval(32_400)
      guard
        let hold = try? engine.start(
          source: back % 2 == 0 ? .trigger : .manual,
          label: back % 2 == 0 ? "Weekday build" : "Manual timer", now: start)
      else { continue }
      engine.stop(id: hold.id, now: start)
      history.receive(
        [
          .init(hold: hold, at: start),
          .init(
            hold: hold, at: start.addingTimeInterval(length),
            endReason: back % 2 == 0 ? .conditionEnded : .expired),
        ], now: now)
    }
    return history
  }

  private func draw(_ scene: Scene, dark: Bool) async throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let home = directory.appendingPathComponent("home")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    if scene.week {
      try HistoryStore(directory: directory).save(weekOfHistory(now: Date()))
    }
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: false, batteryPercent: 84) }, assertions: Quiet())
    defer { model.shutdown() }
    model.runningApps = .init(
      list: { [] }, isRunning: { _ in false }, observeTermination: { _, _ in {} })
    let feedback = SilentFeedback()
    model.feedback = FeedbackController(service: feedback, sounds: feedback)
    model.settings.onboardingComplete = true
    model.settings.presets = [30, 60, 120, 240]
    if scene.triggers {
      var studio = TriggerRule(
        name: "On the studio display",
        criteria: [
          .displays(minimum: 1, maximum: 32, externalOnly: true), .power(onBattery: false),
        ])
      studio.enabled = true
      var network = TriggerRule(
        name: "Home network", criteria: [.wifi(ssid: Data("Home".utf8))])
      network.enabled = false
      for rule in [
        TriggerRule(
          name: "Weekday build",
          criteria: [
            scene.holds == .mixed ? .power(onBattery: false) : .process(name: "make")
          ]),
        studio,
        TriggerRule(
          name: "Video export",
          criteria: [.process(name: "ffmpeg"), .cpu(percent: 40, atLeast: true)]),
        network,
      ] {
        try model.saveTrigger(rule)
      }
    }
    switch scene.holds {
    case .none: break
    case .timed: model.start(duration: 7200)
    case .indefinite: model.start()
    case .mixed:
      model.start(duration: 7200)
      let response = await model.control(
        .init(action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 4200))
      #expect(response.ok)
      var inputs = TriggerInputs()
      inputs.power = .init(onBattery: false)
      model.reconcileTriggers(inputs)
    }
    if scene.agents {
      let executable = AgentSettings.executable
      try AgentHookInstallation(
        settingsURL: home.appendingPathComponent(".claude/settings.json"), executable: executable,
        tool: .claude
      ).install()
      try AgentHookInstallation(
        settingsURL: home.appendingPathComponent(".codex/hooks.json"), executable: executable,
        tool: .codex
      ).install()
      var gemini = AgentHookInstallation(
        settingsURL: home.appendingPathComponent(".gemini/settings.json"),
        executable: URL(fileURLWithPath: "/usr/bin/true"), tool: .gemini)
      // The system volume is read-only, and this render isn't about that.
      gemini.isOnReadOnlyVolume = { _ in false }
      try gemini.install()
    }
    let window = SettingsTheme.windowSize
    for (suffix, size) in [
      ("", window), ("-min", SettingsTheme.minimumSize),
      ("-full", NSSize(width: window.width, height: 1800)),
    ] {
      let navigation = SettingsNavigation.loaded()
      navigation.show(scene.page)
      var content = SettingsContent(model: model, navigation: navigation)
      Self.fake(&content)
      content.agentHome = home
      try render(
        content.frame(width: size.width, height: size.height), size: size, dark: dark,
        name: scene.name + suffix)
    }
  }

  @Test(arguments: scenes, [false, true])
  func state(_ scene: Scene, dark: Bool) async throws {
    try await draw(scene, dark: dark)
  }

  /// The two window sizes, plus a tall frame that shows what is below the fold.
  private func renderScreen(
    _ prepare: (SettingsNavigation) -> Void, model: AppModel, dark: Bool, name: String
  ) throws {
    let window = SettingsTheme.windowSize
    for (suffix, size) in [
      ("", window), ("-min", SettingsTheme.minimumSize),
      ("-full", NSSize(width: window.width, height: 2400)),
    ] {
      let navigation = SettingsNavigation.loaded()
      prepare(navigation)
      var content = SettingsContent(model: model, navigation: navigation)
      Self.fake(&content)
      if suffix == "-full" { content.panelHeight = size.height }
      // An empty home, so the agent rows don't show this Mac's setup.
      content.agentHome = model.endpoint.stateDirectory.appendingPathComponent("home")
      try render(
        content.frame(width: size.width, height: size.height), size: size, dark: dark,
        name: name + suffix)
    }
  }

  /// Nothing drawn comes from this Mac: power requests, volumes and the lock delay are made up.
  private static func fake(_ content: inout SettingsContent) {
    content.inspector = fakeInspector
    content.drives = { [] }
    content.lockDelay = { .immediate }
  }

  private static func fakeInspector() -> AwakeInspectorModel {
    AwakeInspectorModel(read: {
      .init(
        appPID: 1,
        assertions: [
          .init(
            pid: 1, processName: "Dilated", type: "PreventUserIdleSystemSleep", name: "Build",
            ours: true),
          .init(
            pid: 2, processName: "Music", type: "PreventUserIdleSystemSleep",
            name: "Playing audio", ours: false),
          .init(
            pid: 0, processName: "powerd", type: "PreventUserIdleDisplaySleep", name: "Display on",
            ours: false),
        ], summary: [:])
    })
  }

  private static func slug(_ page: SettingsPage) -> String {
    (page.isPane ? "pane-" : "page-")
      + String(localized: page.title).lowercased().replacingOccurrences(of: " ", with: "-")
  }

  @Test(arguments: SettingsPage.mainPages + SettingsPage.panes, [false, true])
  func screen(_ page: SettingsPage, dark: Bool) throws {
    try withModel { model in
      try renderScreen({ $0.show(page) }, model: model, dark: dark, name: Self.slug(page))
    }
  }

  @Test(
    arguments: [("search-results", String(localized: "Battery")), ("search-none", "qqzzqq")],
    [false, true])
  func search(_ search: (name: String, query: String), dark: Bool) throws {
    try withModel { model in
      #expect(
        SettingsSearch.results(search.query, model: model).isEmpty == (search.name == "search-none")
      )
      try renderScreen(
        {
          $0.show(.general)
          $0.query = search.query
        }, model: model, dark: dark, name: search.name)
    }
  }

  @Test(arguments: [false, true])
  func welcome(dark: Bool) throws {
    try withModel(onboarded: false) { model in
      try renderScreen({ _ in }, model: model, dark: dark, name: "welcome")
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
