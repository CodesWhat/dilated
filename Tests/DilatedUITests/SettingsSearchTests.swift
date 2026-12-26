import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import Testing

@testable import DilatedUI

@MainActor struct SettingsSearchTests {
  /// Every row title the window had at ce30533, before the pages moved.
  private static var titlesBefore: [String] {
    var titles = [
      "Launch at login", "Keep awake at launch", "Keep awake after wake", "Show in Dock",
      "Menu bar clicks", "Global shortcut", "Move preferences to another Mac", "Keep awake for",
      "Duration presets", "Allow display sleep", "Start screen saver while keeping awake",
      "Screen saver after", "Lock when the screen saver starts", "Battery floor",
      "Ignore battery floor on AC", "Stop when the Mac gets too hot", "Override Low Power Mode",
      "Stop when the Mac sleeps", "Stop when switching users", "Resume when you return",
      "Stop when the screen locks", "Stop when switching to battery", "Preview", "Active PNG",
      "Idle PNG (optional)", "Animation", "Show session time", "Time format", "Seconds",
      "End-time clock", "Time text size", "Dim the glyph when idle", "Start or stop",
      "Start with default duration", "Stop all & pause automation", "Keep awake for 15 minutes",
      "Keep awake for 1 hour", "Toggle display sleep for active holds", "Open menu bar menu",
      "Show notifications", "Session starts", "Session ends", "Trigger starts", "Trigger ends",
      "Safety stops", "Include agent and script activity", "Remind me while awake",
      "Warn before a timed hold ends", "Warning lead time", "Start", "End", "Extend",
      "Enable Keep Drives Awake", "Write interval", "Default for volumes",
      "Allow automation links", "Automation paused", "Active power assertions", "Power source",
      "Battery", "Export diagnostics", "Reset preferences", "Website", "Privacy policy",
      "Source on GitHub", "Report an issue", "License", "Third-party notices", "Permission",
      "Check permission", "Restore normal sleep", "Power setting", "Lid",
      "Closed-lid battery floor", "Maximum time closed on battery", "Require a power adapter",
      "Play a sound when closed-lid stops", "Allow closed-lid automation links",
      "Enable triggers", "Automation running", "Triggers couldn't be loaded",
      "Closed-lid automation off", "Save awake history", "Record sleep and wake",
      "Keep recent history",
    ]
    #if !MAS_CHANNEL
      titles += [
        "App updates", "Check automatically", "Mouse jiggler", "Command line tool",
        "Release while waiting for input", "Old helper removed",
        "Start screen saver when the lid closes", "Lock delay", "Claude Code hooks",
        "Codex hooks", "OpenCode plugin", "Gemini CLI hooks", "Copilot CLI hooks",
        "Cursor hooks", "Grok Build CLI hooks",
      ]
    #endif
    return titles
  }

  /// What the redesign renamed. Each old setting has to be listed under its new name.
  private static let renamed = [
    "Launch at login": "Open at login", "Keep awake at launch": "Keep awake when Dilated opens",
    "Keep awake after wake": "Keep awake after waking",
    "Menu bar clicks": "Click the menu bar icon to", "Global shortcut": "Shortcut",
    "Battery floor": "The battery gets low",
    "Ignore battery floor on AC": "Ignore the battery limit on power",
    "Stop when the Mac gets too hot": "It gets too hot",
    "Override Low Power Mode": "Low Power Mode is on",
    "Stop when the Mac sleeps": "It goes to sleep", "Stop when switching users": "You switch users",
    "Stop when the screen locks": "The screen locks",
    "Stop when switching to battery": "It's unplugged",
    "Show session time": "Show the time by the icon",
    "Dim the glyph when idle": "Dim when Dilated isn't keeping it awake",
    "Toggle display sleep for active holds": "Toggle display sleep while awake",
    "Enable Keep Drives Awake": "Keep drives awake",
    "Closed-lid battery floor": "Stop at this battery level",
    "Maximum time closed on battery": "Longest time on battery",
    "Require a power adapter": "Only when plugged in",
    "Play a sound when closed-lid stops": "Play a sound when it stops",
    "Automation running": "Stop all and pause automation",
    "Closed-lid automation off": "Closed lid is off for this trigger",
  ]

  @Test func noSettingFromTheOldPagesIsMissing() {
    let listed = Set(SettingRow.all.map(\.title))
    for title in Self.titlesBefore {
      #expect(listed.contains(Self.renamed[title] ?? title), "\(title)")
    }
    for old in Self.renamed.keys {
      #expect(Self.titlesBefore.contains(old) && !listed.contains(old), "\(old)")
    }
    #expect(SettingRow.all.count == Set(SettingRow.all).count)
  }

  @Test func matchingIgnoresCaseAndAccents() {
    let german = Locale(identifier: "de_DE")
    #expect(SettingsSearch.matches("MENU", "Menu bar clicks"))
    #expect(SettingsSearch.matches("ubersicht", "Übersicht", locale: german))
    #expect(SettingsSearch.matches("ÜBER", "uber", locale: german))
    #expect(!SettingsSearch.matches("battery", "Menu bar clicks"))
  }

  @Test func resultsCoverTitlesAndDetailsAndNameTheirScreen() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(SettingsSearch.results("", model: model).isEmpty)
    #expect(SettingsSearch.results("  ", model: model).isEmpty)
    #expect(SettingsSearch.results("qqzzqq", model: model).isEmpty)
    #expect(SettingsSearch.results("battery limit on power", model: model) == [.ignoreFloorOnAC])
    #expect(SettingsSearch.results("lock screen", model: model).contains(.lockWithScreenSaver))
    #expect(SettingsSearch.results("warning lead", model: model).map(\.page) == [.notifications])
    // A status row is only offered while there is something to report.
    #expect(!SettingsSearch.results("Automation paused", model: model).contains(.automationPaused))
    model.stopAll()
    #expect(SettingsSearch.results("Automation paused", model: model).contains(.automationPaused))
  }

  @Test func hiddenSettingsScrollToTheOneThatShowsThem() {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(SettingsSearch.anchor(.timeTextSize, model: model) == .sessionTime)
    #expect(SettingsSearch.anchor(.activePNG, model: model) == .customPNGs)
    model.settings.countdown = true
    #expect(SettingsSearch.anchor(.timeTextSize, model: model) == .timeTextSize)
  }

  @Test func showingARowOpensItsScreenAndClearsTheQuery() {
    let navigation = SettingsNavigation()
    navigation.show(.menuBar)
    navigation.query = "dim"
    navigation.show(.menuBar, row: .dimIdle)
    #expect(navigation.pane == .menuBar && navigation.target == .dimIdle)
    #expect(navigation.query.isEmpty && navigation.page == .overview)
    navigation.show(SettingRow.closedLidFloor.page, row: .closedLidFloor)
    #expect(navigation.pane == nil && navigation.page == .closedLid)
    navigation.show(.automation)
    #expect(navigation.pane == .advanced)
    navigation.show(.inspector)
    #expect(navigation.pane == nil && navigation.page == .overview)
  }

  #if DEBUG
    private final class Rows { var value: [RenderedSettingRow] = [] }

    private func rendered(_ model: AppModel, _ destination: SettingsPage) throws
      -> [RenderedSettingRow]
    {
      let navigation = SettingsNavigation()
      navigation.show(destination)
      var content = SettingsContent(model: model, navigation: navigation)
      content.inspector = {
        AwakeInspectorModel(read: { .init(appPID: 1, assertions: [], summary: [:]) })
      }
      let rows = Rows()
      let size = NSSize(width: 1200, height: 4000)
      let host = NSHostingView(
        rootView: content.frame(width: size.width, height: size.height)
          .onPreferenceChange(RenderedSettingRows.self) { value in
            MainActor.assumeIsolated { rows.value = value }
          })
      let window = NSWindow(
        contentRect: NSRect(origin: .zero, size: size), styleMask: [], backing: .buffered,
        defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      defer { window.close() }
      host.setFrameSize(size)
      for _ in 0..<3 {
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      }
      return rows.value
    }

    /// The rows that are data, not settings, on a model with one manual hold and one trigger.
    private static let dataRows: Set<String> = [
      "Manual timer", "Weekday build", "Closed lid",
    ]

    @Test func everyRowOnEveryScreenIsSearchable() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = UISmokeIsolation.makeModel(
        endpoint: .init(stateDirectory: directory), power: { .init(onBattery: true) })
      defer { model.shutdown() }
      model.settings.onboardingComplete = true
      model.settings.countdown = true
      model.settings.countdownFormat = .endTime
      var rule = TriggerRule(name: "Weekday build", criteria: [.process(name: "make")])
      rule.closedLid = true
      try model.saveTrigger(rule)
      model.start(duration: 3600)

      var seen: Set<SettingRow> = []
      for screen in SettingsPage.mainPages + SettingsPage.panes {
        let rows = try rendered(model, screen)
        #expect(!rows.isEmpty, "\(screen.rawValue)")
        // The pane is drawn over its page, so the page's rows are reported too.
        let under = screen.isPane ? try rendered(model, .overview).map(\.title) : []
        for item in rows where !(screen.isPane && under.contains(item.title)) {
          guard let row = item.row else {
            if screen == .overview || screen == .triggers || screen == .closedLid {
              #expect(
                Self.dataRows.contains(item.title) || item.title.hasPrefix("Awake for "),
                "\(screen.rawValue): \(item.title)")
            } else if screen != .driveAlive && screen != .statistics {
              Issue.record("\(screen.rawValue) has an unlisted row: \(item.title)")
            }
            continue
          }
          seen.insert(row)
          #expect(row.page == screen, "\(item.title)")
          #expect(SettingRow.all.contains(row), "\(item.title)")
          #expect(
            SettingsSearch.results(row.title, model: model).contains(row)
              || !SettingsSearch.isOffered(row, model: model), "\(item.title)")
        }
      }
      // What a fixed state can't show: status rows, and pieces behind a disclosure.
      let conditional: Set<SettingRow> = [
        .automationPaused, .restoreTriggers, .sleepRecovery, .oldHelper, .powerSetting, .lid,
        .commandLineExamples, .activePNG, .idlePNG, .checkAutomatically,
      ]
      let unseen = Set(SettingRow.all).subtracting(seen).subtracting(conditional)
      #expect(unseen.isEmpty, "\(unseen.map(\.title).sorted())")
    }
  #endif
}
