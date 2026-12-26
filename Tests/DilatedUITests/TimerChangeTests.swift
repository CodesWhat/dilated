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

  @Test func theDisplayAndOverrideChoicesAndTheStartTimeAreKept() throws {
    let directory = stateDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    var power = PowerState()
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { power })
    defer { model.shutdown() }
    model.settings.overrideLowPower = true
    model.start(duration: 3600)
    let old = try #require(model.engine.holds.first)
    model.setDisplayAwake(id: old.id, enabled: !old.displayAwake)
    // New timers would now be made differently and couldn't start at all.
    model.settings.overrideLowPower = false
    power = .init(lowPowerMode: true)
    model.replaceTimer(duration: 900)
    let changed = try #require(model.engine.holds.first)
    #expect(model.engine.holds.count == 1 && model.message == nil)
    #expect(changed.id == old.id && changed.createdAt == old.createdAt)
    #expect(changed.displayAwake == !old.displayAwake && changed.lowPowerOverride)
    #expect(changed.expiry.map { $0.timeIntervalSinceNow <= 900 } == true)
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
    var offers = 0
    model.onBatteryOverrideNeeded = { [weak model] duration in
      offers += 1
      model?.start(duration: duration, batteryOverride: true)
    }
    model.replaceTimer(duration: 900)
    #expect(offers == 1)
    let started = try #require(model.engine.holds.first)
    #expect(model.engine.holds.count == 1 && started.batteryOverride == true)
    #expect(started.label == "Manual timer")
    // The override is on the running hold, so changing it doesn't ask again.
    model.replaceTimer()
    #expect(offers == 1)
    #expect(model.engine.holds.map(\.id) == [started.id])
    #expect(model.engine.holds.first?.expiry == nil)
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
