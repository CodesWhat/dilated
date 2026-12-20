import AppKit
import DilatedCore
import DilatedUpdates
import Foundation
import Testing

@testable import DilatedUI

@MainActor private func makeModel(
  updater: AppUpdater? = nil,
  directory: URL = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString)
) -> (AppModel, URL) {
  _ = NSApplication.shared
  return (
    AppModel(endpoint: .init(stateDirectory: directory), power: { .init() }, updater: updater),
    directory
  )
}

@MainActor private func titles(_ menu: NSMenu) -> [String] { menu.items.map(\.title) }

@MainActor private func item(_ menu: NSMenu, _ title: String) -> NSMenuItem? {
  menu.items.first { $0.title == title }
}

@MainActor private func invoke(_ item: NSMenuItem) {
  _ = item.target?.perform(item.action, with: item)
}

@MainActor private func keepAwakeFor(_ menu: NSMenu) throws -> NSMenu {
  try #require(item(menu, "Keep awake for")?.submenu)
}

@MainActor private func appsSubmenu(_ model: AppModel) throws -> NSMenu {
  let menu = AwakeMenu.make(model: model, openSettings: {})
  return try #require(item(try keepAwakeFor(menu), "While an app runs")?.submenu)
}

@MainActor private func triggersSubmenu(
  _ model: AppModel, openTriggers: @escaping () -> Void = {}
) throws -> NSMenu {
  try #require(
    item(AwakeMenu.make(model: model, openSettings: {}, openTriggers: openTriggers), "Triggers")?
      .submenu)
}

@MainActor private final class RunningAppFixture {
  var apps: [RunningApp] = []
  var running: Set<pid_t> = []
  private var handlers: [Int: @MainActor @Sendable (pid_t) -> Void] = [:]
  private var next = 0
  private(set) var registrations = 0
  private(set) var cancellations = 0
  var observers: Int { handlers.count }

  var source: RunningAppSource {
    RunningAppSource(
      list: { self.apps }, isRunning: { self.running.contains($0) },
      observeTermination: { handler in
        let key = self.next
        self.next += 1
        self.registrations += 1
        self.handlers[key] = handler
        return {
          if self.handlers.removeValue(forKey: key) != nil { self.cancellations += 1 }
        }
      })
  }

  func add(_ pid: pid_t, _ name: String, regular: Bool = true, frontmost: Bool = false) {
    apps.append(
      RunningApp(
        pid: pid, name: name, bundleID: "test.\(name)", isRegular: regular,
        isFrontmost: frontmost))
    running.insert(pid)
  }

  func terminate(_ pid: pid_t) {
    running.remove(pid)
    for handler in Array(handlers.values) { handler(pid) }
  }
}

@MainActor struct MenuQuickActionTests {
  @Test func choosingAPresetFromKeepAwakeForStartsATimedHold() throws {
    let (model, directory) = makeModel()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let menu = AwakeMenu.make(model: model, openSettings: {})
    let durations = try keepAwakeFor(menu)
    let minutes = try #require(model.settings.presets.first)
    #expect(model.engine.holds.isEmpty)
    invoke(try #require(item(durations, AwakeMenu.durationTitle(minutes))))
    let hold = try #require(model.engine.holds.first)
    let expiry = try #require(hold.expiry)
    #expect(expiry.timeIntervalSince(hold.createdAt) == Double(minutes * 60))
  }

  @Test func runningAppListKeepsRegularAppsFrontmostFirstCappedAndWithoutDilated() {
    var apps = (0..<15).map {
      RunningApp(
        pid: pid_t(100 + $0), name: "App \(String(format: "%02d", 14 - $0))", bundleID: "app.\($0)",
        isRegular: true, isFrontmost: $0 == 7)
    }
    apps.append(
      RunningApp(
        pid: 900, name: "Agent", bundleID: "agent", isRegular: false, isFrontmost: false))
    apps.append(
      RunningApp(
        pid: 901, name: "Dilated", bundleID: "self.bundle", isRegular: true, isFrontmost: false))
    apps.append(
      RunningApp(
        pid: 902, name: "Same pid", bundleID: "other", isRegular: true, isFrontmost: false))
    let list = RunningApp.menuList(apps, ownPID: 902, ownBundleID: "self.bundle")
    #expect(list.count == 12)
    #expect(list.first?.pid == 107)
    #expect(!list.contains { [900, 901, 902].contains($0.pid) })
    let rest = list.dropFirst().map(\.name)
    #expect(rest == rest.sorted())
  }

  @Test func menuListsOnlyRegularAppsInTheWhileAnAppRunsSubmenu() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    let fixture = RunningAppFixture()
    for index in 0..<15 { fixture.add(pid_t(100 + index), "Regular \(index)") }
    fixture.add(500, "Background helper", regular: false)
    model.runningApps = fixture.source
    let apps = try appsSubmenu(model)
    #expect(apps.items.count == 12)
    #expect(!titles(apps).contains("Background helper"))
    fixture.apps = []
    #expect(titles(try appsSubmenu(model)) == ["No apps running"])
  }

  @Test func choosingAnAppStartsOneHoldAndOnlyThatAppsQuitEndsIt() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    let fixture = RunningAppFixture()
    fixture.add(101, "Alpha", frontmost: true)
    fixture.add(102, "Beta")
    model.runningApps = fixture.source
    let apps = try appsSubmenu(model)
    #expect(titles(apps) == ["Alpha", "Beta"])
    invoke(try #require(item(apps, "Alpha")))
    invoke(try #require(item(apps, "Beta")))
    #expect(model.engine.holds.map(\.label) == ["While Alpha runs", "While Beta runs"])
    #expect(model.engine.holds.allSatisfy { $0.expiry == nil && $0.source == .manual })
    // Choosing an app that already has a hold doesn't add another.
    #expect(model.startAppRun(fixture.apps[0]) == model.appRunHoldID(pid: 101))
    #expect(model.engine.holds.count == 2)
    fixture.terminate(999)
    #expect(model.engine.holds.count == 2)
    fixture.terminate(101)
    #expect(model.engine.holds.map(\.label) == ["While Beta runs"])
    #expect(model.appRunHoldID(pid: 101) == nil)
    #expect(fixture.observers == 1)
  }

  @Test func stoppingTheHoldRemovesItsObserver() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    let fixture = RunningAppFixture()
    fixture.add(101, "Alpha")
    model.runningApps = fixture.source
    let id = try #require(model.startAppRun(fixture.apps[0]))
    #expect(fixture.observers == 1)
    model.stop(id: id)
    #expect(model.engine.holds.isEmpty)
    #expect(fixture.observers == 0 && fixture.registrations == fixture.cancellations)
    #expect(model.appRunHoldID(pid: 101) == nil)
  }

  @Test func chosenAppThatAlreadyQuitEndsTheHoldImmediately() {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    let fixture = RunningAppFixture()
    fixture.add(101, "Alpha")
    fixture.running.remove(101)
    model.runningApps = fixture.source
    _ = model.startAppRun(fixture.apps[0])
    #expect(model.engine.holds.isEmpty)
    #expect(model.appRunHoldID(pid: 101) == nil)
    #expect(fixture.observers == 0 && fixture.registrations == fixture.cancellations)
  }

  @Test func triggersSubmenuIsAbsentWithoutRules() {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    #expect(item(AwakeMenu.make(model: model, openSettings: {}), "Triggers") == nil)
  }

  @Test func togglingATriggerFromTheMenuPersists() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    let rule = TriggerRule(
      name: "Studio", criteria: [.audioOutput(uid: "test-output", name: "Speakers")])
    try model.saveTrigger(rule)
    let row = try #require(item(try triggersSubmenu(model), "Studio"))
    #expect(row.state == .on)
    invoke(row)
    #expect(model.triggerRules.first?.enabled == false)
    let stored = try TriggerStore(directory: directory).load()
    #expect(stored.first?.enabled == false)
    #expect(try #require(item(try triggersSubmenu(model), "Studio")).state == .off)
  }

  @Test func rowToggleKeepsFocusOwnershipChangedAfterTheMenuWasBuilt() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    var rule = TriggerRule(
      name: "Studio", criteria: [.audioOutput(uid: "test-output", name: "Speakers")])
    rule.enabled = false
    rule.focusControlled = false
    try model.saveTrigger(rule)
    let row = try #require(item(try triggersSubmenu(model), "Studio"))
    // Focus takes the rule (enables it, marks it Focus-controlled) while the menu is open.
    try model.applyFocusRule(id: rule.id)
    invoke(row)
    let stored = try #require(model.triggerRules.first)
    #expect(stored.enabled)
    #expect(stored.focusControlled)
  }

  @Test func rowToggleAfterTheRuleWasRemovedSavesNothing() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    let rule = TriggerRule(
      name: "Studio", criteria: [.audioOutput(uid: "test-output", name: "Speakers")])
    try model.saveTrigger(rule)
    let row = try #require(item(try triggersSubmenu(model), "Studio"))
    model.removeTrigger(id: rule.id)
    invoke(row)
    #expect(model.triggerRules.isEmpty)
  }

  @Test func updateTriggerEditsOnlyTheIntendedFieldOfTheStoredRule() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    var rule = TriggerRule(
      name: "Studio", criteria: [.audioOutput(uid: "test-output", name: "Speakers")])
    rule.enabled = false
    rule.focusControlled = false
    try model.saveTrigger(rule)
    // Focus takes the rule after a view rendered its copy; the pause must not undo that.
    try model.applyFocusRule(id: rule.id)
    let until = Date().addingTimeInterval(300)
    try model.updateTrigger(id: rule.id) { $0.pausedUntil = until }
    let stored = try #require(model.triggerRules.first)
    #expect(stored.enabled)
    #expect(stored.focusControlled)
    #expect(stored.pausedUntil == until)
  }

  @Test func updateTriggerAfterTheRuleWasRemovedSavesNothing() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    let rule = TriggerRule(
      name: "Studio", criteria: [.audioOutput(uid: "test-output", name: "Speakers")])
    try model.saveTrigger(rule)
    model.removeTrigger(id: rule.id)
    try model.updateTrigger(id: rule.id) { $0.enabled = false }
    #expect(model.triggerRules.isEmpty)
  }

  @Test func triggersSubmenuUsesTheCurrentTimeForPauseStatus() async throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    var rule = TriggerRule(
      name: "Studio", criteria: [.audioOutput(uid: "test-output", name: "Speakers")])
    // Still in the future relative to the cached model.now, already past by the wall clock.
    rule.pausedUntil = model.now.addingTimeInterval(0.05)
    try model.saveTrigger(rule)
    try await Task.sleep(nanoseconds: 150_000_000)
    let submenu = try triggersSubmenu(model)
    #expect(item(submenu, "Studio") != nil)
    #expect(item(submenu, "Resume triggers") == nil)
  }

  @Test func pauseAllForAnHourPausesEnabledRulesAndTheEvaluatorSkipsThem() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    let active = TriggerRule(
      name: "Studio", criteria: [.audioOutput(uid: "test-output", name: "Speakers")])
    var off = TriggerRule(
      name: "Editor", criteria: [.application(bundleID: "test.editor", frontmostOnly: false)])
    off.enabled = false
    try model.saveTrigger(active)
    try model.saveTrigger(off)
    var input = TriggerInputs()
    input.audioOutputUID = "test-output"
    model.reconcileTriggers(input)
    #expect(model.engine.holds.count == 1)
    invoke(try #require(item(try triggersSubmenu(model), "Pause all for 1 hour")))
    let paused = try #require(
      model.triggerRules.first { $0.id == active.id }.flatMap(\.pausedUntil))
    #expect(abs(paused.timeIntervalSinceNow - 3600) < 5)
    #expect(model.triggerRules.first { $0.id == off.id }?.pausedUntil == nil)
    #expect(try TriggerStore(directory: directory).load().first?.pausedUntil != nil)
    model.reconcileTriggers(input)
    #expect(model.engine.holds.isEmpty)
    let again = try triggersSubmenu(model)
    #expect(item(again, "Studio") == nil)
    #expect(titles(again).contains { $0.hasPrefix("Studio (paused until") })
    invoke(try #require(item(again, "Resume triggers")))
    #expect(model.triggerRules.first { $0.id == active.id }?.pausedUntil == nil)
    #expect(model.triggerRules.first { $0.id == off.id }?.enabled == false)
    model.reconcileTriggers(input)
    #expect(model.engine.holds.count == 1)
  }

  @Test func masterItemAppliesTheTriggersSwitchAndEditOpensTheTriggersPage() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    try model.saveTrigger(
      TriggerRule(name: "Studio", criteria: [.audioOutput(uid: "u", name: "Speakers")]))
    var opened = 0
    let submenu = try triggersSubmenu(model, openTriggers: { opened += 1 })
    let master = try #require(item(submenu, "Triggers on"))
    #expect(master.state == .on && model.settings.triggersEnabled)
    invoke(master)
    #expect(!model.settings.triggersEnabled)
    invoke(try #require(item(submenu, "Edit Triggers…")))
    #expect(opened == 1)
  }

  @Test func triggersSubmenuCapsTheRuleListAtEight() throws {
    let (model, directory) = makeModel()
    defer { try? FileManager.default.removeItem(at: directory) }
    defer { model.shutdown() }
    for index in 0..<10 {
      try model.saveTrigger(
        TriggerRule(name: "Rule \(index)", criteria: [.audioOutput(uid: "u\(index)", name: "Out")]))
    }
    let submenu = try triggersSubmenu(model)
    #expect(titles(submenu).filter { $0.hasPrefix("Rule ") }.count == 8)
    #expect(item(submenu, "2 more in Settings…") != nil)
  }

  #if MAS_CHANNEL
    @Test func masMenuHasNoUpdateItem() {
      let (model, directory) = makeModel()
      defer { try? FileManager.default.removeItem(at: directory) }
      defer { model.shutdown() }
      #expect(
        !titles(AwakeMenu.make(model: model, openSettings: {})).contains { $0.contains("Update") })
    }
  #else
    @Test func foundUpdateShowsInTheMenuAboveSettingsAndRevertsWhenFinished() throws {
      let driver = MenuUpdateDriver()
      let updater = AppUpdater(driver: driver, activity: { .idle })
      let (model, directory) = makeModel(updater: updater)
      defer { try? FileManager.default.removeItem(at: directory) }
      defer { model.shutdown() }
      updater.start()
      var menu = AwakeMenu.make(model: model, openSettings: {})
      #expect(item(menu, "Update Available…") == nil)
      let check = try #require(item(menu, "Check for Updates…"))
      let settingsIndex = try #require(titles(menu).firstIndex(of: "Settings…"))
      #expect(try #require(titles(menu).firstIndex(of: "Check for Updates…")) > settingsIndex)
      #expect(check.isEnabled)
      driver.delegate?.updateAvailable()
      menu = AwakeMenu.make(model: model, openSettings: {})
      #expect(item(menu, "Check for Updates…") == nil)
      let found = try #require(item(menu, "Update Available…"))
      let foundSettingsIndex = try #require(titles(menu).firstIndex(of: "Settings…"))
      #expect(try #require(titles(menu).firstIndex(of: "Update Available…")) < foundSettingsIndex)
      invoke(found)
      #expect(driver.checks == 1)
      driver.delegate?.updateFinished(error: nil)
      menu = AwakeMenu.make(model: model, openSettings: {})
      #expect(item(menu, "Update Available…") == nil)
      #expect(item(menu, "Check for Updates…") != nil)
    }

    @Test func openMenuRetitlesTheUpdateItemWhenAnUpdateArrives() {
      let driver = MenuUpdateDriver()
      let updater = AppUpdater(driver: driver, activity: { .idle })
      let (model, directory) = makeModel(updater: updater)
      defer { try? FileManager.default.removeItem(at: directory) }
      defer { model.shutdown() }
      updater.start()
      let menu = AwakeMenu.make(model: model, openSettings: {})
      var changes = 0
      model.onChange = { changes += 1 }
      driver.delegate?.updateAvailable()
      #expect(changes > 0)
      AwakeMenu.refreshStatus(in: menu, model: model)
      #expect(item(menu, "Update Available…") != nil)
    }
  #endif
}

#if !MAS_CHANNEL
  @MainActor private final class MenuUpdateDriver: UpdateDriving {
    weak var delegate: (any UpdateDriverDelegate)?
    var onChange: (() -> Void)?
    var canCheckForUpdates = true
    var automaticallyChecksForUpdates = false
    var checks = 0
    func start() throws {}
    func checkForUpdates() { checks += 1 }
  }
#endif
