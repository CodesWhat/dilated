import AppKit
import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor private final class HeatFixture {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  let center = NotificationCenter()
  let runner = FakeEventRunner()
  var power = PowerState(thermal: .nominal)
  var model: AppModel!

  init(savedSettings: String? = nil) throws {
    _ = NSApplication.shared
    if let savedSettings {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data(savedSettings.utf8).write(to: directory.appendingPathComponent("settings.json"))
    }
    model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { [unowned self] in power },
      assertions: EventAssertions(), closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel(),
      updater: AppUpdater(driver: nil, activity: { .starting }),
      requestSleep: {}, requestLeaving: { _, _ in }, eventRunner: runner,
      isolatedForUISmoke: true, thermalCenter: center)
  }
  /// What macOS does when the pressure changes. Only an observer makes the model read it.
  func thermal(_ value: ClosedLidThermal) {
    power.thermal = value
    center.post(name: ProcessInfo.thermalStateDidChangeNotification, object: nil)
  }
  func close() {
    runner.releaseAll()
    model.shutdown()
    model = nil
    try? FileManager.default.removeItem(at: directory)
  }
}

@MainActor struct HeatStopModelTests {
  @Test func offByDefaultAndWhenMissingFromSavedSettings() throws {
    #expect(!AppSettings().heatStop)
    #expect(!(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))).heatStop)
    let fixture = try HeatFixture(savedSettings: "{}")
    defer { fixture.close() }
    #expect(!fixture.model.settings.heatStop && !fixture.model.engine.heatStop)
    #expect(fixture.model.thermalObserver == nil)
  }

  @Test func observesOnlyWhileOn() throws {
    let fixture = try HeatFixture()
    defer { fixture.close() }
    fixture.model.start(duration: 600)
    fixture.thermal(.critical)
    #expect(fixture.model.engine.holds.count == 1)
    fixture.thermal(.nominal)
    fixture.model.settings.heatStop = true
    #expect(fixture.model.thermalObserver != nil)
    fixture.model.settings.heatStop = false
    #expect(fixture.model.thermalObserver == nil)
    fixture.thermal(.critical)
    #expect(fixture.model.engine.holds.count == 1)
    fixture.thermal(.nominal)
    fixture.model.settings.heatStop = true
    fixture.model.shutdown()
    #expect(fixture.model.thermalObserver == nil)
  }

  @Test(arguments: [ClosedLidThermal.serious, .critical])
  func heatingEndsEveryHoldAndRefusesNewOnes(thermal: ClosedLidThermal) async throws {
    let fixture = try HeatFixture()
    defer { fixture.close() }
    let model: AppModel = fixture.model
    model.settings.heatStop = true
    model.settings.overrideLowPower = true
    model.settings.eventActions = actionPerEvent
    model.begin()
    model.start()
    model.start(duration: 600, batteryOverride: true)
    fixture.thermal(.fair)
    fixture.thermal(.unknown)
    #expect(model.engine.holds.count == 2)
    try await eventually { fixture.runner.runs.count == 2 }

    fixture.thermal(thermal)
    #expect(model.engine.holds.isEmpty && !model.engine.automationPaused)
    #expect(model.history.records.map(\.endReason) == [.tooHot, .tooHot])
    #expect(
      model.attention == "Stopped: your Mac is too hot. The heat limit is in Battery and safety.")
    try await eventually { fixture.runner.runs.count == 4 }
    #expect(
      fixture.runner.runs.suffix(2).allSatisfy {
        $0.name == "hold-ended" && $0.arguments.contains("tooHot")
      })

    var prompted = false
    model.onBatteryOverrideNeeded = { _ in prompted = true }
    model.start(duration: 60)
    #expect(model.message == WakeError.tooHot.localizedDescription)
    #expect(!prompted && model.engine.holds.isEmpty)
    let response = await model.control(
      .init(action: .start, duration: 60, lowPowerOverride: true))
    #expect(!response.ok && response.code == "tooHot")
    #expect(throws: WakeError.tooHot) { try model.startTapHold(label: "Widget") }

    model.settings.heatStop = false
    model.start(duration: 60)
    #expect(model.engine.holds.count == 1)
  }

  @Test func turningItOnWhileHotAppliesAtOnce() throws {
    let fixture = try HeatFixture()
    defer { fixture.close() }
    fixture.model.start(duration: 600)
    fixture.power.thermal = .serious
    fixture.model.settings.heatStop = true
    #expect(fixture.model.engine.holds.isEmpty)
    #expect(fixture.model.history.records.map(\.endReason) == [.tooHot])
  }

  @Test func savedTimersStayEndedWhenLaunchedHot() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var saved = WakeEngine()
    try saved.start(source: .manual, label: "Saved", duration: 600)
    try StateStore(directory: directory).save(saved.snapshot)
    try Data(#"{"heatStop":true}"#.utf8).write(
      to: directory.appendingPathComponent("settings.json"))
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init(thermal: .serious) },
      assertions: EventAssertions(), thermalCenter: NotificationCenter())
    defer { model.shutdown() }
    #expect(model.engine.holds.isEmpty && model.thermalObserver != nil)
  }

  @Test func triggerHoldsReturnAfterCoolingAndManualOnesDoNot() throws {
    let fixture = try HeatFixture()
    defer { fixture.close() }
    let model: AppModel = fixture.model
    model.settings.heatStop = true
    let rule = TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
    try model.saveTrigger(rule)
    model.reconcileTriggers(.init())
    model.start(duration: 600)
    #expect(model.engine.holds.count == 2)
    fixture.thermal(.serious)
    model.reconcileTriggers(.init())
    #expect(model.engine.holds.isEmpty)
    #expect(model.triggerStatuses[rule.id] == WakeError.tooHot.localizedDescription)
    fixture.thermal(.fair)
    model.reconcileTriggers(.init())
    #expect(model.engine.holds.map(\.label) == ["AC"])
    #expect(model.triggerStatuses[rule.id] == "Keeping awake")
  }

  @Test(arguments: [false, true])
  func closedLidLimitsAreTheSameEitherWay(heatStop: Bool) throws {
    let fixture = try HeatFixture()
    defer { fixture.close() }
    let before = fixture.model.closedLidPolicy
    fixture.model.settings.heatStop = heatStop
    #expect(fixture.model.closedLidPolicy == before)
    var governor = ClosedLidGovernor()
    #expect(throws: ClosedLidError.unsafe(.thermal)) {
      try governor.begin(
        owner: UUID(), policy: fixture.model.closedLidPolicy,
        environment: .init(powerSource: .ac, thermal: .serious, lidClosed: false), now: 1)
    }
  }

  @Test func staysOutOfThePreferencesFileShowsInDiagnosticsAndResets() async throws {
    let fixture = try HeatFixture()
    defer { fixture.close() }
    let model: AppModel = fixture.model
    model.settings.heatStop = true
    let profile = try SettingsProfile(settings: model.settings).encoded()
    #expect(!String(decoding: profile, as: UTF8.self).contains("heatStop"))
    #expect(try SettingsProfile.decode(profile).applying(to: model.settings).heatStop)
    #expect(try !SettingsProfile.decode(profile).applying(to: AppSettings()).heatStop)
    let report = model.diagnosticsExport(log: { [] })
    #expect(try DiagnosticsExport.decode(report.encoded()).heatStop)

    try await model.resetAllSettings()
    #expect(!model.settings.heatStop && !model.engine.heatStop)
    #expect(model.thermalObserver == nil)
  }
}
