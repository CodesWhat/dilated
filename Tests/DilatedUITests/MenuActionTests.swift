import AppKit
import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor private func item(_ menu: NSMenu, _ title: String) throws -> NSMenuItem {
  try #require(menu.items.first { $0.title == title }, "no menu item titled \(title)")
}

@MainActor private func invoke(_ item: NSMenuItem) {
  _ = item.target?.perform(item.action, with: item)
}

@MainActor private func submenu(_ model: AppModel, _ title: String) throws -> NSMenu {
  try #require(try item(AwakeMenu.make(model: model, openSettings: {}), title).submenu)
}

/// A model over a temporary folder whose closed-lid power and permission are fakes.
@MainActor private struct Fixture {
  let model: AppModel
  let directory: URL
  let power = MenuLidPower()

  init(permission: ClosedLidPermissionModel? = nil) {
    _ = NSApplication.shared
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let controller = ClosedLidController(
      transport: LocalClosedLidTransport(
        power: power,
        environment: { .init(powerSource: .ac, thermal: .nominal, lidClosed: false) },
        tickInterval: .seconds(3600)),
      expectedBuild: { LocalClosedLidTransport.buildIdentity })
    model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, closedLid: controller,
      closedLidPermission: permission ?? readyPermissionModel())
  }
  func close() {
    model.shutdown()
    try? FileManager.default.removeItem(at: directory)
  }
}

@MainActor struct MenuActionTests {
  @Test(arguments: [("+15 minutes", 900.0), ("+1 hour", 3600.0)])
  func extendingTheOnlyTimerMovesItsDeadline(title: String, seconds: Double) throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    model.start(duration: 600)
    let before = try #require(model.engine.holds.first?.expiry)
    let extend = try submenu(model, "Extend")
    #expect(extend.items.map(\.title) == ["+15 minutes", "+1 hour"])
    invoke(try item(extend, title))
    #expect(model.engine.holds.first?.expiry == before.addingTimeInterval(seconds))
  }

  @Test func withTwoTimersEachTitleNamesItsHoldAndExtendsOnlyThatOne() async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    model.start(duration: 600)
    #expect(await model.control(.init(action: .start, label: "Build", duration: 1200)).ok)
    let holds = model.engine.holds
    try #require(holds.map(\.label) == ["Manual timer", "Build"])
    let extend = try submenu(model, "Extend")
    #expect(
      extend.items.map(\.title) == [
        "Manual timer: +15 minutes", "Manual timer: +1 hour", "Build: +15 minutes",
        "Build: +1 hour",
      ])
    invoke(try item(extend, "Build: +15 minutes"))
    #expect(
      model.engine.holds.map(\.expiry) == [
        holds[0].expiry, holds[1].expiry?.addingTimeInterval(900),
      ])
    invoke(try item(extend, "Manual timer: +1 hour"))
    #expect(
      model.engine.holds.map(\.expiry) == [
        holds[0].expiry?.addingTimeInterval(3600), holds[1].expiry?.addingTimeInterval(900),
      ])
  }

  @Test func allowDisplaySleepTogglesTheManualHoldBothWays() async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    model.start()
    #expect(await model.control(.init(action: .runner, duration: 30)).ok)
    let manual = try #require(model.engine.holds.first { $0.source == .manual })
    let other = try #require(model.engine.holds.first { $0.id != manual.id })
    func row() throws -> NSMenuItem {
      try item(
        AwakeMenu.make(model: model, openSettings: {}),
        "Allow display sleep for \(manual.displayLabel)")
    }
    func displayAwake(_ id: UUID) -> Bool? {
      model.engine.holds.first { $0.id == id }?.displayAwake
    }
    model.setDisplayAwake(id: manual.id, enabled: true)
    #expect(try row().state == .off)
    invoke(try row())
    #expect(displayAwake(manual.id) == false)
    #expect(displayAwake(other.id) == other.displayAwake)
    #expect(try row().state == .on)
    invoke(try row())
    #expect(displayAwake(manual.id) == true)
  }

  @Test func workWithLidClosedTurnsItOnAndOff() async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    model.start()
    let id = try #require(model.engine.holds.first?.id)
    let title = "Work with lid closed for \(try #require(model.engine.holds.first).displayLabel)"
    func row() throws -> NSMenuItem {
      try item(AwakeMenu.make(model: model, openSettings: {}), title)
    }
    #expect(try row().state == .off && row().isEnabled)
    invoke(try row())
    try await stallTolerantWait { model.closedLid.active && !model.closedLid.busy }
    #expect(model.engine.holds.first { $0.id == id }?.closedLid == true)
    #expect(await fixture.power.disabled)
    #expect(try row().state == .on)
    invoke(try row())
    try await stallTolerantWait { !model.closedLid.hasLease && !model.closedLid.busy }
    #expect(model.engine.holds.first { $0.id == id }?.closedLid != true)
    #expect(await !fixture.power.disabled)
    #expect(try row().state == .off)
  }

  @Test func aClosedLidFailureFromTheMenuIsShown() async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    model.start()
    let row = try item(
      AwakeMenu.make(model: model, openSettings: {}),
      "Work with lid closed for \(try #require(model.engine.holds.first).displayLabel)")
    // The hold ends while the menu is open.
    model.stop(id: try #require(model.engine.holds.first).id)
    #expect(model.message == nil)
    var changes = 0
    model.onChange = { changes += 1 }
    invoke(row)
    try await stallTolerantWait { changes > 0 }
    #expect(model.message == WakeError.holdNotFound.localizedDescription)
    #expect(await !fixture.power.disabled)
  }

  @Test func lidClosedIsDisabledWhileClosedLidIsChanging() async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    model.start()
    let hold = try #require(model.engine.holds.first)
    await fixture.power.holdNextEnable()
    let enabling = Task { try await model.setClosedLid(id: hold.id, enabled: true) }
    try await stallTolerantWait { model.closedLid.busy }
    let title = "Work with lid closed for \(hold.displayLabel)"
    #expect(try !item(AwakeMenu.make(model: model, openSettings: {}), title).isEnabled)
    await fixture.power.release()
    try await enabling.value
    try await stallTolerantWait { !model.closedLid.busy }
    #expect(try item(AwakeMenu.make(model: model, openSettings: {}), title).isEnabled)
  }

  @Test func lidClosedIsDisabledWhileItsPermissionIsChanging() async throws {
    let runner = HeldScript()
    let permission = ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { _ in nil }, readFile: { _ in nil }, probe: { false }, isAdmin: { true }),
        runner: runner))
    let fixture = Fixture(permission: permission)
    defer { fixture.close() }
    let model = fixture.model
    model.start()
    let title = "Work with lid closed for \(try #require(model.engine.holds.first).displayLabel)"
    let install = Task { await permission.install() }
    try await stallTolerantWait { permission.busy }
    #expect(try !item(AwakeMenu.make(model: model, openSettings: {}), title).isEnabled)
    await runner.open()
    _ = await install.value
    #expect(try item(AwakeMenu.make(model: model, openSettings: {}), title).isEnabled)
  }

  @Test func pauseAllUntilTomorrowPausesToTheStartOfTomorrow() throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    try model.saveTrigger(rule("Studio"))
    func tomorrow() throws -> Date {
      let calendar = Calendar.current
      return try #require(
        calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date())))
    }
    let before = try tomorrow()
    invoke(try item(try submenu(model, "Triggers"), "Pause all until tomorrow"))
    let until = try #require(model.triggerRules.first?.pausedUntil)
    // Either side of a midnight that passed during the click.
    #expect([before, try tomorrow()].contains(until))
  }

  @Test func triggerTitlesSayAutomationIsPausedOrUntilWhen() throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    let calendar = Calendar.current
    let startOfToday = calendar.startOfDay(for: Date())
    let endOfToday = try #require(calendar.date(byAdding: .day, value: 1, to: startOfToday))
      .addingTimeInterval(-1)
    let later = try #require(calendar.date(byAdding: .day, value: 3, to: startOfToday))
    var today = rule("Today")
    today.pausedUntil = endOfToday
    var future = rule("Later")
    future.pausedUntil = later
    try model.saveTrigger(today)
    try model.saveTrigger(future)
    try model.saveTrigger(rule("Plain"))
    model.stopAll()
    let titles = try submenu(model, "Triggers").items.map(\.title)
    let time = endOfToday.formatted(date: .omitted, time: .shortened)
    let date = later.formatted(date: .abbreviated, time: .shortened)
    #expect(
      Array(titles.prefix(3)) == [
        "Today (paused until \(time))", "Later (paused until \(date))",
        "Plain (automation paused)",
      ])
  }

  @Test(arguments: ["Studio", "Triggers on"])
  func aTriggerToggleThatCannotBeSavedShowsTheError(title: String) throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    try model.saveTrigger(rule("Studio"))
    let row = try item(try submenu(model, "Triggers"), title)
    // A folder where the file belongs makes every save of it fail.
    let file = fixture.directory.appendingPathComponent(
      title == "Studio" ? "triggers-v2.json" : "settings.json")
    try? FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(
      at: file.appendingPathComponent("blocker"), withIntermediateDirectories: true)
    #expect(model.message == nil)
    invoke(row)
    #expect(model.message?.isEmpty == false)
    #expect(model.triggerRules.first?.enabled == true)
    #expect(model.settings.triggersEnabled)
  }

  @Test func moreHoldsThanSixOpenTheInspector() throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    for minutes in 1...8 { model.start(duration: Double(minutes * 60)) }
    var opened: [String] = []
    let menu = AwakeMenu.make(
      model: model, openSettings: {}, openInspector: { opened.append("inspector") },
      openTriggers: { opened.append("triggers") })
    let reasons = try #require(try item(menu, "Awake reasons").submenu)
    invoke(try item(reasons, "2 more in Dilated…"))
    #expect(opened == ["inspector"])
    #expect(model.engine.holds.count == 8)
  }

  @Test func moreTriggersThanEightOpenTheTriggersPage() throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = fixture.model
    for index in 0..<9 { try model.saveTrigger(rule("Rule \(index)")) }
    var opened: [String] = []
    let menu = AwakeMenu.make(
      model: model, openSettings: {}, openInspector: { opened.append("inspector") },
      openTriggers: { opened.append("triggers") })
    let triggers = try #require(try item(menu, "Triggers").submenu)
    invoke(try item(triggers, "1 more in Dilated…"))
    #expect(opened == ["triggers"])
  }

  private func rule(_ name: String) -> TriggerRule {
    TriggerRule(name: name, criteria: [.audioOutput(uid: "test-\(name)", name: "Speakers")])
  }
}

private actor MenuLidPower: ClosedLidPowerControlling {
  private(set) var disabled = false
  private var gated = false
  private var held: CheckedContinuation<Void, Never>?
  func holdNextEnable() { gated = true }
  func release() {
    gated = false
    held?.resume()
    held = nil
  }
  func setSleepDisabled(_ value: Bool) async throws -> ClosedLidReadback {
    disabled = value
    if value && gated { await withCheckedContinuation { held = $0 } }
    return .init(effectiveDisabled: value, storedDisabled: value)
  }
  func readback() -> ClosedLidReadback {
    .init(effectiveDisabled: disabled, storedDisabled: disabled)
  }
  func sleep() {}
}

/// An admin prompt that stays open until the test closes it. It runs no script.
private actor HeldScript: PrivilegedScriptRunning {
  private var held: CheckedContinuation<Void, Never>?
  private var opened = false
  func run(script: String) async -> PrivilegedScriptOutcome {
    if !opened { await withCheckedContinuation { held = $0 } }
    return .cancelled
  }
  func open() {
    opened = true
    held?.resume()
    held = nil
  }
}
