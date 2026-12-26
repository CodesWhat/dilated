import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

@MainActor struct SettingsPassTests {
  private final class Quiet: AssertionControlling {
    let activeTypes: Set<String> = []
    func synchronize(holds: [Hold], now: Date) throws {}
    func releaseAll() {}
  }

  @Test func menuBarShowsClockOptionsOnlyForVisibleEndTimes() throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: Quiet())
    defer { model.shutdown() }

    func labels() throws -> Set<String> {
      let view = MenuBarSettings(model: model)
      return Set(try view.inspect().findAll(ViewType.Text.self).compactMap { try? $0.string() })
    }

    model.settings.countdownFormat = .endTime
    model.settings.countdown = false
    let hidden = try labels()
    #expect(hidden.isSuperset(of: ["Idle", "Active", "Show the time by the icon"]))
    #expect(
      hidden.isDisjoint(with: ["Time format", "Seconds", "End-time clock", "Time text size"]))

    model.settings.countdown = true
    let visible = try labels()
    #expect(visible.isSuperset(of: ["Time format", "Seconds", "End-time clock", "Time text size"]))

    model.settings.countdownFormat = .clock
    let duration = try labels()
    #expect(duration.contains("Seconds"))
    #expect(!duration.contains("End-time clock"))
  }

  @Test(arguments: [true, false])
  func pausedLinksRespectTheLinkSwitch(enabled: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: Quiet())
    defer { model.shutdown() }
    model.settings.urlAutomation = enabled
    for running in [false, true] {
      for action in ["awake", "stop", "toggle"] {
        model.stopAll()
        if running { model.start(duration: 900) }
        let before = model.engine.holds
        #expect(before.count == (running ? 1 : 0))
        await model.openURL(try #require(URL(string: "dilated://\(action)")))
        #expect(model.engine.automationPaused)
        if enabled && action != "awake" {
          #expect(model.engine.holds.isEmpty)
        } else {
          #expect(model.engine.holds.map(\.id) == before.map(\.id))
          #expect(model.engine.holds.map(\.expiry) == before.map(\.expiry))
        }
      }
    }
  }

  @Test func endAndGlobalStopHaveDifferentScopes() throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: Quiet())
    defer { model.shutdown() }
    model.start(duration: 3600)
    model.automaticStart(label: "Build")
    let view = OverviewSettings(model: model, navigation: SettingsNavigation())
    try #require(model.engine.holds.count == 2)
    try view.inspect().find(ViewType.Button.self) {
      (try? $0.accessibilityLabel().string()) == "End Build"
    }.tap()
    #expect(model.engine.holds.map(\.label) == ["Manual timer"])
    #expect(!model.engine.automationPaused)
    model.automaticStart(label: "Build")
    try #require(model.engine.holds.count == 2)
    try TriggersSettings(model: model).inspect().find(button: "Stop all & pause automation").tap()
    #expect(model.engine.holds.isEmpty && model.engine.automationPaused)
    model.start(duration: 900)
    #expect(model.engine.holds.count == 1 && model.engine.automationPaused)
    model.resumeAutomation()
    #expect(!model.engine.automationPaused)
  }

  @Test func previewMatchesSavedPresetOrdering() {
    #expect(
      AppModel.presetValues("60, 1, 60, 90")?.map(AwakeMenu.durationTitle) == [
        "1 minute", "1 hour", "90 minutes",
      ])
    for invalid in ["", "30,", "0", "10081", "x", "1,2,3,4,5,6,7,8,9,10,11"] {
      #expect(AppModel.presetValues(invalid) == nil)
    }
  }

  @Test func firstConditionDoesNotAddPowerOrLoseLoadDwell() {
    let load = TriggerCriterion.cpu(percent: 20, atLeast: true)
    let rule = TriggersSettings.newRule(load)
    #expect(rule.criteria == [load])
    #expect(rule.dwellSeconds == 30)
    #expect(TriggersSettings.newRule(.mirrored(true)).dwellSeconds == 0)
  }

  @Test func volumeGrouping() {
    for path in ["/Volumes/Remote", "/Network/Server", "/Volumes/My USB"] {
      #expect(
        DriveAliveSettingsView.isPrimary(
          path: path, internalDisk: false, removable: true, local: true))
    }
    #expect(
      !DriveAliveSettingsView.isPrimary(
        path: "/Volumes/Recovery", internalDisk: true, removable: false, local: true))
    #expect(
      DriveAliveSettingsView.isPrimary(
        path: "/Volumes/Music", internalDisk: nil, removable: false, local: false))
    for path in ["/", "/System/Volumes/VM", "/Library/Developer/CoreSimulator/Volumes/iOS"] {
      #expect(
        !DriveAliveSettingsView.isPrimary(
          path: path, internalDisk: false, removable: true, local: true))
    }
  }

  @Test func sidebarAndPanelHaveEveryScreenOnce() {
    #if MAS_CHANNEL
      let pages: [SettingsPage] = [.overview, .triggers, .closedLid, .statistics]
    #else
      let pages: [SettingsPage] = [.overview, .triggers, .agents, .closedLid, .statistics]
    #endif
    #expect(SettingsPage.mainPages == pages)
    #expect(SettingsPage.panes.count == 9)
    let screens = SettingsPage.mainPages + SettingsPage.panes
    #expect(Set(screens.map { String(localized: $0.title) }).count == screens.count)
    #expect(SettingsPage.inspector.screen == .overview)
    #expect(SettingsPage.automation.screen == .advanced)
    #expect(SettingsPage.allCases.allSatisfy { screens.contains($0.screen) || $0 == .agents })
  }
}
