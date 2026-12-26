import AppKit
import DilatedControl
import Foundation
import Testing

@testable import DilatedCore
@testable import DilatedUI

private actor RecordingLidPower: ClosedLidPowerControlling {
  private(set) var changes: [Bool] = []
  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    changes.append(disabled)
    return await readback()
  }
  func readback() async -> ClosedLidReadback {
    .init(effectiveDisabled: changes.last == true, storedDisabled: changes.last == true)
  }
  func sleep() async throws {}
}

@MainActor struct TimerChangeTests {
  private func stateDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  @Test(arguments: [(3600.0, 900.0), (900, 3600), (900, nil), (nil, 900)] as [(Double?, Double?)])
  func aNewLengthStartsAndEndsNothing(first: TimeInterval?, second: TimeInterval?) async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    fixture.model.start(duration: first)
    let old = try #require(fixture.model.engine.holds.first)
    try await eventually { fixture.runner.runs.count == 1 }
    fixture.model.replaceTimer(duration: second)
    try await settleEvents(fixture.model)
    #expect(fixture.runner.names == [EventAction.Event.holdStarted.rawValue])
    #expect(fixture.model.engine.holds.map(\.id) == [old.id])
    #expect(fixture.model.history.records.isEmpty)
    #expect(fixture.model.history.active.map(\.holdID) == [old.id])
    let saved = try StateStore(directory: fixture.directory).load().holds
    #expect(saved == fixture.model.engine.holds)
    #expect(
      RunningPreset(holds: saved, presets: [15, 60])
        == (second.map { .minutes(Int($0 / 60)) } ?? .indefinite))
  }

  @Test func theLowPowerModeSettingAppliesUnlessTheModeIsBlocking() throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var power = PowerState()
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { power })
    defer { model.shutdown() }
    model.settings.overrideLowPower = true
    model.start(duration: 3600)
    let old = try #require(model.engine.holds.first)
    model.setDisplayAwake(id: old.id, enabled: !old.displayAwake)
    // With the mode off, the hold takes the setting as it now is, in either direction.
    model.settings.overrideLowPower = false
    model.replaceTimer(duration: 900)
    #expect(model.engine.holds.first?.lowPowerOverride == false)
    model.settings.overrideLowPower = true
    model.replaceTimer(duration: 600)
    #expect(model.engine.holds.first?.lowPowerOverride == true)
    // With the mode on, a shorter pick keeps the override the hold is running on.
    model.settings.overrideLowPower = false
    power = .init(lowPowerMode: true)
    model.replaceTimer(duration: 300)
    #expect(model.message == nil && model.engine.holds.first?.lowPowerOverride == true)
    // A longer one is refused like a new timer, and the running one is left alone.
    let running = model.engine.holds
    model.replaceTimer(duration: 3600)
    let refused = model.message
    #expect(refused == WakeError.lowPowerMode.localizedDescription)
    #expect(model.engine.holds == running)
    model.message = nil
    model.start(duration: 3600)
    #expect(model.message == refused && model.engine.holds == running)
    model.settings.overrideLowPower = true
    model.replaceTimer(duration: 3600)
    let changed = try #require(model.engine.holds.first)
    #expect(model.engine.holds.count == 1 && model.message == nil)
    #expect(changed.id == old.id && changed.createdAt == old.createdAt)
    #expect(changed.displayAwake == !old.displayAwake && changed.lowPowerOverride)
    #expect(changed.expiry.map { $0.timeIntervalSinceNow > 3500 } == true)
  }

  @Test func startAnywayForATimedPickDoesNotCoverALaterOpenEndedOne() async throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let power = RecordingLidPower()
    let transport = LocalClosedLidTransport(
      power: power,
      environment: {
        .init(powerSource: .ac, batteryPercent: 100, thermal: .nominal, lidClosed: false)
      },
      tickInterval: .seconds(3600))
    var onBattery = true
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: onBattery, batteryPercent: 15) },
      closedLid: ClosedLidController(transport: transport),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.batteryFloor = 30
    var offers: [@MainActor @Sendable () -> Void] = []
    model.onBatteryOverrideNeeded = { offers.append($0) }
    model.replaceTimer(duration: 900)
    try #require(offers.count == 1 && model.engine.holds.isEmpty)
    offers[0]()
    let started = try #require(model.engine.holds.first)
    // Closed lid is turned on from AC, then the Mac is unplugged again.
    onBattery = false
    model.refreshPower()
    try await model.setClosedLid(id: started.id, enabled: true)
    let enabled = await power.changes
    try #require(enabled.last == true)
    onBattery = true
    model.refreshPower()
    let running = model.engine.holds

    model.replaceTimer()
    try #require(offers.count == 2)
    #expect(model.engine.holds == running)
    #expect(model.message == WakeError.lowBattery.localizedDescription)

    offers[1]()
    try await model.synchronizeClosedLid()
    let changed = try #require(model.engine.holds.first)
    #expect(model.engine.holds.count == 1 && changed.id == started.id)
    #expect(changed.expiry == nil && changed.batteryOverride == true)
    #expect(changed.closedLid == true && model.closedLid.active)

    model.replaceTimer(duration: 3600)
    try await model.synchronizeClosedLid()
    #expect(offers.count == 2 && model.engine.holds.first?.closedLid == true)
    #expect(await power.changes == enabled)
  }

  @Test func theBatteryOverrideIsDroppedOnceTheBatteryHasCharged() throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var percent = 15
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: true, batteryPercent: percent) })
    defer { model.shutdown() }
    model.settings.batteryFloor = 30
    model.onBatteryOverrideNeeded = { _ in Issue.record("asked about the battery") }
    model.start(duration: 3600, batteryOverride: true)
    percent = 80
    model.replaceTimer(duration: 900)
    #expect(model.engine.holds.count == 1)
    #expect(model.engine.holds.first?.batteryOverride == nil)
    percent = 15
    model.refreshPower()
    #expect(model.engine.holds.isEmpty)
    #expect(model.history.records.map(\.endReason) == [.lowBattery])
  }

  @Test(arguments: [false, true])
  func acceptingAfterTheTimerIsGoneStartsANewOne(expired: Bool) async throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: true, batteryPercent: 15) })
    defer { model.shutdown() }
    model.settings.batteryFloor = 30
    var offer: (@MainActor @Sendable () -> Void)?
    model.onBatteryOverrideNeeded = { offer = $0 }
    model.start(duration: expired ? 0.5 : 900, batteryOverride: true)
    let old = try #require(model.engine.holds.first)
    model.replaceTimer(duration: 1800)
    let accept = try #require(offer)
    if expired {
      try await Task.sleep(for: .milliseconds(700))
      model.tick()
    } else {
      model.stop(id: old.id)
    }
    try #require(model.engine.holds.isEmpty)
    accept()
    let new = try #require(model.engine.holds.first)
    #expect(model.engine.holds.count == 1 && new.id != old.id)
    #expect(new.label == "Manual timer" && new.batteryOverride == true)
    #expect(new.expiry.map { $0.timeIntervalSince(new.createdAt).rounded() } == 1800)
  }

  @Test(arguments: [900, 7200, nil] as [Double?])
  func anActionForWhenHoldsFinishStaysSet(duration: TimeInterval?) throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.start(duration: 3600)
    model.start(duration: 3600)
    try model.leaveWhenIdle(.lock)
    model.replaceTimer(duration: duration)
    #expect(model.engine.holds.count == 1)
    #expect(model.engine.leavingAction == .lock)
  }

  @Test func theClosedLidTimerIsChangedOverANewerOneAndTheOthersStop() async throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let power = RecordingLidPower()
    let transport = LocalClosedLidTransport(
      power: power,
      environment: {
        .init(powerSource: .ac, batteryPercent: 100, thermal: .nominal, lidClosed: false)
      },
      tickInterval: .seconds(3600))
    var onBattery = false
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: onBattery, batteryPercent: 100) },
      closedLid: ClosedLidController(transport: transport),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.onClosedLidBatteryWarning = {
      Issue.record("asked about the battery again")
      return false
    }
    model.start(duration: 600)
    let lidHold = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: lidHold, enabled: true)
    let enabled = await power.changes
    try #require(enabled.last == true)
    model.start(duration: 120)
    model.start()
    onBattery = true
    for duration in [1800, nil, 900] as [TimeInterval?] {
      model.replaceTimer(duration: duration)
      try await model.synchronizeClosedLid()
      #expect(model.engine.holds.map(\.id) == [lidHold])
      #expect(model.engine.holds.first?.closedLid == true)
      #expect(model.closedLid.active)
    }
    #expect(await power.changes == enabled)

    model.replaceTimer(duration: 0.05)
    try await Task.sleep(for: .milliseconds(80))
    model.tick()
    try await model.synchronizeClosedLid()
    #expect(model.engine.holds.isEmpty && !model.closedLid.active)
    #expect(await power.changes == enabled + [false])
  }

  @Test(
    arguments: [(28_800, 900), (900, 28_800), (nil, 900), (900, nil)] as [(Double?, Double?)],
    [false, true])
  func aPickShorterThanTheLongestTimerIsNeverRefused(
    lengths: (TimeInterval?, TimeInterval?), lowPower: Bool
  ) throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var power = PowerState()
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { power })
    defer { model.shutdown() }
    model.settings.batteryFloor = 30
    model.settings.overrideLowPower = true
    var offers = 0
    model.onBatteryOverrideNeeded = { _ in offers += 1 }
    power = lowPower ? .init(lowPowerMode: true) : .init(onBattery: true, batteryPercent: 15)
    model.start(duration: lengths.0, batteryOverride: true)
    model.start(duration: lengths.1, batteryOverride: true)
    let newest = try #require(model.engine.holds.last?.id)
    try #require(model.engine.holds.count == 2)
    model.settings.overrideLowPower = false

    // Later than every timer: asked or refused, and both are left alone.
    if lengths.0 != nil && lengths.1 != nil {
      let running = model.engine.holds
      model.replaceTimer(duration: 36_000)
      let refusal: WakeError = lowPower ? .lowPowerMode : .lowBattery
      #expect(model.message == refusal.localizedDescription)
      #expect(offers == (lowPower ? 0 : 1) && model.engine.holds == running)
      model.message = nil
      offers = 0
    }

    model.replaceTimer(duration: 3600)
    #expect(model.message == nil && offers == 0)
    #expect(model.engine.holds.map(\.id) == [newest])
    let changed = try #require(model.engine.holds.first)
    #expect(changed.expiry.map { $0.timeIntervalSinceNow <= 3600 } == true)
    #expect(lowPower ? changed.lowPowerOverride : changed.batteryOverride == true)
  }

  @Test(arguments: [false, true])
  func aShorterPickKeepsClosedLidOnAndEndsItWithTheNewTime(longTimerHasLid: Bool) async throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let power = RecordingLidPower()
    let transport = LocalClosedLidTransport(
      power: power,
      environment: {
        .init(powerSource: .ac, batteryPercent: 100, thermal: .nominal, lidClosed: false)
      },
      tickInterval: .seconds(3600))
    var onBattery = false
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: onBattery, batteryPercent: 15) },
      closedLid: ClosedLidController(transport: transport),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.batteryFloor = 30
    model.onBatteryOverrideNeeded = { _ in Issue.record("asked about the battery") }
    model.start(duration: 28_800, batteryOverride: true)
    model.start(duration: 900, batteryOverride: true)
    let lidHold = model.engine.holds.map(\.id)[longTimerHasLid ? 0 : 1]
    try await model.setClosedLid(id: lidHold, enabled: true)
    let enabled = await power.changes
    try #require(enabled.last == true)
    onBattery = true
    model.refreshPower()
    try #require(model.engine.holds.count == 2)

    model.replaceTimer(duration: 3600)
    try await model.synchronizeClosedLid()
    #expect(model.engine.holds.map(\.id) == [lidHold])
    #expect(model.engine.holds.first?.closedLid == true && model.closedLid.active)
    #expect(await power.changes == enabled)

    model.replaceTimer(duration: 0.05)
    try await Task.sleep(for: .milliseconds(80))
    model.tick()
    try await model.synchronizeClosedLid()
    #expect(model.engine.holds.isEmpty && !model.closedLid.active)
    #expect(await power.changes == enabled + [false])
  }

  @Test func withoutAClosedLidTimerTheNewestIsChanged() throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.start(duration: 600)
    model.start()
    model.start(duration: 120)
    let newest = try #require(model.engine.holds.last?.id)
    model.replaceTimer(duration: 1800)
    #expect(model.engine.holds.map(\.id) == [newest])
  }

  @Test func theLowBatteryOfferStartsOneTimer() throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: true, batteryPercent: 15) })
    defer { model.shutdown() }
    model.settings.batteryFloor = 30
    var offers: [@MainActor @Sendable () -> Void] = []
    model.onBatteryOverrideNeeded = { offers.append($0) }
    model.replaceTimer(duration: 900)
    try #require(offers.count == 1 && model.engine.holds.isEmpty)
    offers[0]()
    let started = try #require(model.engine.holds.first)
    #expect(model.engine.holds.count == 1 && started.batteryOverride == true)
    #expect(started.label == "Manual timer")
    // A longer pick asks again, and accepting changes that timer instead of adding one.
    model.replaceTimer()
    try #require(offers.count == 2)
    #expect(model.engine.holds == [started])
    offers[1]()
    #expect(model.engine.holds.map(\.id) == [started.id])
    #expect(model.engine.holds.first?.expiry == nil)
    #expect(model.engine.holds.first?.batteryOverride == true)
  }

  @Test func aRenewedDeadlineReadsAsNeededInTheMenuAndTheCountdown() async throws {
    _ = NSApplication.shared
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(#"{"countdown":true}"#.utf8).write(
      to: directory.appendingPathComponent("settings.json"))
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(await model.control(.init(action: .runner, duration: 30)).ok)
    let controller = MenuBarController(model: model, openSettings: {})
    defer { controller.stop() }
    let button = try #require(controller.statusItem.button)
    #expect(model.statusText == "Awake while it's needed")
    #expect(button.attributedTitle.string == " ∞")
    let menu = AwakeMenu.make(model: model, openSettings: {})
    #expect(menu.items.first?.title == "Awake while it's needed")
    let reasons = try #require(menu.items.first { $0.title == "Awake reasons" }?.submenu)
    #expect(reasons.items.map(\.title).allSatisfy { $0.hasSuffix(" so far)") })
    // A real end that's later than the renewal is one to count down to.
    model.start(duration: 5400)
    controller.refresh()
    #expect(model.statusText.hasPrefix("Awake for "))
    #expect(button.attributedTitle.string.hasPrefix(" 1"))
  }

  @Test func everyAgentHookLabelCountsAsRenewed() {
    for tool in AgentHookTool.allCases {
      let hold = Hold(
        id: UUID(), source: .lease, label: AgentCommand.hookLabel(for: tool.rawValue),
        createdAt: Date(), expiry: Date(), displayAwake: false, lowPowerOverride: false)
      #expect(hold.deadlineRenews, "\(tool.rawValue)")
    }
  }

  @Test func waitChoicesUseHoursForWholeHours() {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(
      AgentSettings(model: model).waitChoices.map(\.label) == [
        "Off", "2 minutes", "5 minutes", "10 minutes", "15 minutes", "30 minutes", "1 hour",
        "2 hours", "4 hours", "8 hours", "24 hours",
      ])
  }
}
