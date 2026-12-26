import Foundation
import Testing

@testable import DilatedCore

struct HeatStopTests {
  private let now = Date(timeIntervalSince1970: 1000)

  private func busyEngine(heatStop: Bool) throws -> WakeEngine {
    var engine = WakeEngine(heatStop: heatStop)
    try engine.start(source: .manual, label: "Manual", now: now)
    try engine.start(
      source: .lease, label: "Agent", duration: 600, lowPowerOverride: true,
      batteryOverride: true, now: now)
    try engine.start(source: .trigger, label: "Rule", closedLid: true, now: now)
    _ = engine.takeHistoryEvents()
    return engine
  }

  @Test(arguments: [ClosedLidThermal.serious, .critical])
  func hotEndsEveryHoldAndNoOverrideSurvives(thermal: ClosedLidThermal) throws {
    var engine = try busyEngine(heatStop: true)
    let ids = Set(engine.holds.map(\.id))
    #expect(engine.updatePower(.init(thermal: thermal), now: now) == ids)
    #expect(engine.holds.isEmpty && !engine.automationPaused)
    #expect(engine.takeHistoryEvents().map(\.endReason) == [.tooHot, .tooHot, .tooHot])
    #expect(
      engine.attention == "Stopped: your Mac is too hot. The heat limit is in Battery and safety.")
    #expect(throws: WakeError.tooHot) {
      try engine.start(
        source: .manual, label: "Again", lowPowerOverride: true, batteryOverride: true, now: now)
    }
    #expect(throws: WakeError.tooHot) {
      try engine.startOrRefresh(source: .cli, label: "At launch", automatic: true, now: now)
    }
    #expect(engine.holds.isEmpty)
  }

  @Test(arguments: [ClosedLidThermal.nominal, .fair, .unknown])
  func coolOrUnknownEndsAndRefusesNothing(thermal: ClosedLidThermal) throws {
    var engine = try busyEngine(heatStop: true)
    #expect(engine.updatePower(.init(thermal: thermal), now: now).isEmpty)
    try engine.start(source: .manual, label: "More", now: now)
    #expect(engine.holds.count == 4)
  }

  @Test(arguments: [ClosedLidThermal.serious, .critical])
  func offByDefaultIgnoresHeat(thermal: ClosedLidThermal) throws {
    #expect(!WakeEngine().heatStop)
    var engine = try busyEngine(heatStop: false)
    #expect(engine.updatePower(.init(thermal: thermal), now: now).isEmpty)
    try engine.start(source: .manual, label: "More", now: now)
    #expect(engine.holds.count == 4)
    #expect(engine.desiredState.closedLid)
  }

  @Test func heatOutranksTheOtherGuards() throws {
    var engine = WakeEngine(batteryFloor: 30, heatStop: true)
    try engine.start(source: .manual, label: "Manual", now: now)
    _ = engine.takeHistoryEvents()
    let hot = PowerState(
      onBattery: true, batteryPercent: 10, lowPowerMode: true, thermal: .serious)
    engine.updatePower(hot, now: now)
    #expect(engine.takeHistoryEvents().map(\.endReason) == [.tooHot])
    #expect(throws: WakeError.tooHot) {
      try engine.start(source: .manual, label: "Again", now: now)
    }
  }

  @Test func savedTimersAreNotRestoredWhileHot() throws {
    var saved = WakeEngine()
    try saved.start(source: .manual, label: "Timer", duration: 600, now: now)
    let engine = WakeEngine(
      snapshot: saved.snapshot, now: now, power: .init(thermal: .critical), heatStop: true)
    #expect(engine.holds.isEmpty)
  }

  @Test func systemThermalStatesMapOntoTheClosedLidScale() {
    let states: [ProcessInfo.ThermalState] = [.nominal, .fair, .serious, .critical]
    #expect(states.map(NativeClosedLidPower.thermal) == [.nominal, .fair, .serious, .critical])
  }

  @Test func historyKeepsTheHeatReason() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var engine = WakeEngine(heatStop: true)
    try engine.start(source: .manual, label: "Manual", now: now)
    engine.updatePower(.init(thermal: .serious), now: now)
    var history = SessionHistory()
    history.receive(engine.takeHistoryEvents(), now: now)
    let store = HistoryStore(directory: directory)
    try store.save(history, now: now)
    let loaded = try store.load(now: now)
    #expect(loaded.records.map(\.endReason) == [.tooHot])
    #expect(HoldEndReason.tooHot.rawValue == "tooHot")
    #expect(HoldEndReason.tooHot.title == "Mac too hot")
  }
}
