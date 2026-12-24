import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct AutomationServiceTests {
  private func fixture(
    failAssertions: Bool = false, power: PowerState = .init(),
    in directory: URL = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
  ) -> (URL, AppModel, AutomationService) {
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { power },
      assertions: AutomationAssertions(fails: failAssertions))
    let service = AutomationService()
    service.bind(model)
    return (directory, model, service)
  }

  @Test func controlStartsOnceAndOffDurablyStopsAllReasons() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    try await service.setAwakeFromControl(true)
    let hold = try #require(model.engine.holds.first)
    #expect(hold.label == "Control Center")
    #expect(hold.source == .manual)
    #expect(abs(try #require(hold.expiry).timeIntervalSince(hold.createdAt) - 900) < 0.01)
    try await service.setAwakeFromControl(true)
    #expect(model.engine.holds == [hold])
    model.start(duration: 60)
    #expect(model.engine.holds.count == 2)
    try await service.setAwakeFromControl(false)
    #expect(model.engine.holds.isEmpty)
    #expect(model.engine.automationPaused)
    model.start(duration: 120)
    let manual = model.engine.holds
    try await service.setAwakeFromControl(true)
    #expect(model.engine.holds == manual)
    #expect(model.engine.automationPaused)
  }

  @Test func widgetStartUsesItsOwnLabelAndKeepsAnExistingHold() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    try await service.setAwakeFromControl(true, label: "Widget")
    let hold = try #require(model.engine.holds.first)
    #expect(hold.label == "Widget")
    #expect(hold.source == .manual)
    #expect(abs(try #require(hold.expiry).timeIntervalSince(hold.createdAt) - 900) < 0.01)
    try await service.setAwakeFromControl(true, label: "Widget")
    #expect(model.engine.holds == [hold])
  }

  @Test(arguments: ["Control Center", "Widget"])
  func aTapStartsWhilePausedWithoutResumingAutomation(label: String) async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    try await service.setAwakeFromControl(false, label: label)
    #expect(model.engine.automationPaused)
    try await service.setAwakeFromControl(true, label: label)
    #expect(model.engine.holds.map(\.label) == [label])
    #expect(model.engine.holds.first?.source == .manual)
    #expect(model.engine.automationPaused)
  }

  @Test(arguments: [
    (PowerState(onBattery: true, batteryPercent: 1), WakeError.lowBattery),
    (PowerState(lowPowerMode: true), WakeError.lowPowerMode),
  ])
  func aTapStillHonorsThePowerGuards(power: PowerState, error: WakeError) async throws {
    let (directory, model, service) = fixture(power: power)
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    model.settings.batteryFloor = 20
    model.refreshPower()
    var offered = false
    model.onBatteryOverrideNeeded = { _ in offered = true }
    await #expect(throws: error) { try await service.setAwakeFromControl(true, label: "Widget") }
    #expect(model.engine.holds.isEmpty)
    #expect(!offered)
  }

  @Test func aTapThatCannotKeepTheMacAwakeLeavesNoHold() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let assertions = AutomationAssertions()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: assertions)
    let service = AutomationService()
    service.bind(model)
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    // The status read succeeds, then the start's own assertion fails.
    assertions.failsAfter = 1
    await #expect { try await service.setAwakeFromControl(true) } throws: {
      ($0 as? InputError)?.text == "Fixture assertion failure"
    }
    #expect(assertions.failsAfter == nil)
    #expect(model.engine.holds.isEmpty)
  }

  @Test func aTapIsRefusedWhileSettingsNeedRecovery() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data("broken".utf8).write(to: directory.appendingPathComponent("settings.json"))
    let (_, model, service) = fixture(in: directory)
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    await #expect(throws: InputError.self) { try await service.setAwakeFromControl(true) }
    #expect(model.engine.holds.isEmpty)
  }

  @Test func controlOnReplacesExpiredHoldBeforeNextPeriodicTick() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    _ = try await service.start(duration: 0.001)
    try await Task.sleep(for: .milliseconds(20))
    try await service.setAwakeFromControl(true)
    #expect(model.engine.holds.count == 1)
    #expect(model.engine.holds.first?.label == "Control Center")
  }

  @Test func shortcutPhrasesCreateTimedHoldsAndStopStillWins() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let id = try await service.start(phrase: "for 1 hour 30 minutes")
    let hold = try #require(model.engine.holds.first { $0.id == id })
    #expect(hold.source == .shortcut)
    #expect(abs(try #require(hold.expiry).timeIntervalSince(hold.createdAt) - 5400) < 0.01)
    let before = model.engine.holds
    await #expect(throws: WakeError.invalidDuration) { try await service.start(phrase: "until 5") }
    await #expect {
      try await service.start(phrase: "30m", minutes: 20)
    } throws: {
      ($0 as? InputError)?.text == "Choose a duration phrase or minutes, not both."
    }
    #expect(model.engine.holds == before)
    try await service.stop()
    await #expect {
      try await service.start(phrase: "2h30")
    } throws: {
      ($0 as? InputError)?.text == WakeError.automationPaused.errorDescription
    }
    #expect(model.engine.holds.isEmpty)
  }

  @Test func extendPickerOnlyOffersTimedHoldsThatShortcutsCanExtend() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let timed = try await service.start(phrase: nil, minutes: 15)
    let indefinite = try await service.start()
    let lease = try #require(await model.control(.init(action: .lease, duration: 120)).id)
    let runner = try #require(await model.control(.init(action: .runner, duration: 120)).id)

    #expect(
      Set(try await service.awakeHoldChoices().map(\.id)) == [timed, indefinite, lease, runner])
    #expect(try await service.awakeHoldChoices(extendableOnly: true).map(\.id) == [timed])
    let before = model.engine.holds
    for id in [lease, runner] {
      await #expect(throws: InputError.self) { try await service.extend(id: id, minutes: 15) }
    }
    await #expect(throws: WakeError.notTimed) {
      try await service.extend(id: indefinite, minutes: 15)
    }
    #expect(model.engine.holds == before)
  }

  @Test func pickerDistinguishesIdenticallyNamedIndefiniteHolds() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let first = try await service.start()
    let second = try await service.start()
    let choices = try await service.awakeHoldChoices()
    #expect(Set(choices.map(\.id)) == [first, second])
    #expect(Set(choices.map(\.pickerTitle)).count == 2)
  }

  @Test(arguments: [true, false])
  func failedExtensionRestoresDeadline(saveFails: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let assertions = AutomationAssertions()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: assertions)
    let service = AutomationService()
    service.bind(model)
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let id = try await service.start(duration: 300)
    let original = model.engine.holds
    let store = StateStore(directory: directory)
    if saveFails {
      try FileManager.default.removeItem(at: store.file)
      try FileManager.default.createDirectory(at: store.file, withIntermediateDirectories: false)
    } else {
      assertions.failsAfter = 1
    }
    await #expect(throws: (any Error).self) { try await service.extend(id: id, minutes: 10) }
    #expect(model.engine.holds == original)
    if !saveFails { #expect(try store.load().holds == original) }
  }

  @Test func shortcutExtendChangesOnlyTheSelectedDeadlineAndRespectsStop() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let first = try await service.start(phrase: nil, minutes: 15)
    let second = try await service.start(phrase: nil, minutes: 30)
    let before = try #require(model.engine.holds.first { $0.id == first })
    let other = try #require(model.engine.holds.first { $0.id == second })

    try await service.extend(id: first, minutes: 15)
    #expect(model.engine.holds.contains(other))
    let expiry = try #require(before.expiry)
    #expect(model.engine.holds.first { $0.id == first }?.expiry == expiry.addingTimeInterval(900))
    await #expect(throws: InputError.self) { try await service.extend(id: first, minutes: .nan) }
    await #expect(throws: WakeError.holdNotFound) {
      try await service.extend(id: UUID(), minutes: 15)
    }
    try await service.stop()
    model.start(duration: 600)
    let manual = try #require(model.engine.holds.first)
    await #expect(throws: WakeError.automationPaused) {
      try await service.extend(id: manual.id, minutes: 15)
    }
    #expect(model.engine.holds == [manual])
  }

  @Test func scriptReplacementPreservesUnrelatedHoldsAndRejectsBeforeReplacing() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    model.start(duration: 120)
    let manual = try #require(model.engine.holds.first)
    let cli = await model.control(.init(action: .start, duration: 180))
    #expect(cli.ok)
    let first = try await service.startScript(.init(duration: 60))
    let second = try await service.startScript(.init(duration: 90))
    #expect(first != second)
    #expect(model.engine.holds.count == 3)
    #expect(model.engine.holds.contains(manual))
    #expect(model.engine.holds.contains { $0.id == cli.id })
    #expect(model.engine.holds.filter { $0.source == .appleScript }.map(\.id) == [second])
    let before = model.engine.holds
    await #expect(throws: (any Error).self) {
      try await service.startScript(.init(duration: -1))
    }
    #expect(model.engine.holds == before)
    #expect(model.history.active.contains { $0.source == .appleScript })
  }

  @Test func durableStopBlocksBothAdaptersWhileManualTimersRemainAvailable() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    _ = try await service.start(duration: 60)
    #expect(model.engine.holds.first?.source == .shortcut)
    try await service.stop()
    await #expect(throws: (any Error).self) { try await service.start(duration: 60) }
    await #expect(throws: (any Error).self) { try await service.startScript(.init(duration: 60)) }
    model.start(duration: 120)
    #expect(model.engine.holds.count == 1)
    #expect(model.engine.automationPaused)
    let restored = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: AutomationAssertions())
    defer { restored.shutdown() }
    #expect(restored.engine.automationPaused)
    #expect(restored.engine.holds == model.engine.holds)
  }

  @Test func scriptLidTargetUsesItsOwnHoldThenRequiresOneUnambiguousHold() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    #expect(throws: (any Error).self) { try model.scriptClosedLidTarget() }
    model.start(duration: 120)
    let manual = try #require(model.engine.holds.first)
    #expect(try model.scriptClosedLidTarget() == manual.id)
    model.start(duration: 240)
    #expect(throws: (any Error).self) { try model.scriptClosedLidTarget() }
    let own = try await service.startScript(.init(duration: 60))
    #expect(try model.scriptClosedLidTarget() == own)
  }

  @Test func statusDoesNotRenewTimersAndUnknownHelperStateIsNotReportedOff() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let id = try await service.start(duration: 60)
    let original = model.engine.holds
    let status = try await service.status()
    #expect(status.contains(id.uuidString))
    #expect(status.contains("Closed-lid permission state: unknown"))
    #expect(model.engine.holds == original)
  }

  @Test func triggerMasterPreservesRuleChoicesAndNeverResumesAutomation() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    try model.saveTrigger(.init(name: "AC", criteria: [.power(onBattery: false)]))
    model.reconcileTriggers(.init())
    model.start(duration: 120)
    #expect(model.engine.holds.count == 2)
    try await service.setTriggersEnabled(false)
    #expect(model.engine.holds.count == 1)
    #expect(model.engine.holds.first?.source == .manual)
    #expect(model.triggerRules.first?.enabled == true)
    try await service.stop()
    try await service.setTriggersEnabled(true)
    model.reconcileTriggers(.init())
    #expect(model.engine.holds.isEmpty)
    #expect(model.engine.automationPaused)
    #expect(model.settings.triggersEnabled)
  }

  @Test func commandsReportPersistenceAndAssertionFailures() async throws {
    for failAssertions in [false, true] {
      let (directory, model, service) = fixture(failAssertions: failAssertions)
      defer {
        model.shutdown()
        try? FileManager.default.removeItem(at: directory)
      }
      if !failAssertions {
        let state = StateStore(directory: directory).file
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
      }
      await #expect(throws: (any Error).self) { try await service.start(duration: 60) }
    }
  }

  @Test func unreadyUnavailableAndCancelledServicesFailWithoutCreatingAModel() async throws {
    let service = AutomationService(readinessTimeout: .milliseconds(20))
    await #expect(throws: (any Error).self) { try await service.status() }
    service.unavailable()
    await #expect(throws: (any Error).self) { try await service.start(duration: 60) }
    let task = Task { try await AutomationService().status() }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
  }

  @Test func scriptQueriesAggregateHoldsAndDisplayChangesPreserveDeadlines() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    #expect(try await service.script(.remaining) == .integer(-3))
    _ = try await service.startScript(.init(duration: 120))
    let timed = model.engine.holds
    #expect(try await service.script(.isActive) == .boolean(true))
    #expect(try await service.script(.remaining) == .integer(120))
    #expect(try await service.script(.displayAllowed) == .boolean(true))
    #expect(try await service.script(.preventDisplaySleep) == .none)
    #expect(model.engine.holds.map(\.id) == timed.map(\.id))
    #expect(model.engine.holds.map(\.expiry) == timed.map(\.expiry))
    #expect(model.engine.desiredState.displayAwake)
    try model.saveTrigger(.init(name: "AC", criteria: [.power(onBattery: false)]))
    model.reconcileTriggers(.init())
    #expect(try await service.script(.isTrigger) == .boolean(true))
    #expect(try await service.script(.remaining) == .integer(-1))
    model.start()
    #expect(try await service.script(.remaining) == .integer(0))
    await #expect(throws: (any Error).self) { try await service.script(.closedLidEnabled) }
    try await service.stop()
    _ = try await service.script(.preventDisplaySleep)
    #expect(!model.settings.allowDisplaySleep)
    #expect(try await service.script(.displayAllowed) == .boolean(false))
    #expect(model.engine.holds.isEmpty)
    #expect(model.engine.automationPaused)
  }

  @Test func failedSettingsWritePreservesTriggerMasterAndExistingWork() async throws {
    let (directory, model, service) = fixture()
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    try model.saveTrigger(.init(name: "AC", criteria: [.power(onBattery: false)]))
    model.reconcileTriggers(.init())
    let original = model.engine.holds
    let settings = directory.appendingPathComponent("settings.json")
    try FileManager.default.createDirectory(at: settings, withIntermediateDirectories: true)
    await #expect(throws: (any Error).self) { try await service.setTriggersEnabled(false) }
    #expect(model.settings.triggersEnabled)
    #expect(model.engine.holds == original)
  }

  @Test func scriptStartRollsBackWhenAssertionsFail() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let assertions = AutomationAssertions()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: assertions)
    let service = AutomationService()
    service.bind(model)
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let first = try await service.startScript(.init(duration: 60))
    func scriptHolds(_ model: AppModel) -> [UUID] {
      model.engine.holds.filter { $0.source == .appleScript }.map(\.id)
    }
    #expect(scriptHolds(model) == [first])
    assertions.fails = true
    await #expect(throws: (any Error).self) { try await service.startScript(.init(duration: 90)) }
    #expect(scriptHolds(model) == [first])
    #expect(model.history.active.map(\.holdID) == [first])
    #expect(model.history.records.isEmpty)
    assertions.fails = false
    model.tick()
    #expect(scriptHolds(model) == [first])
    #expect(model.history.active.map(\.holdID) == [first])
    #expect(model.history.records.isEmpty)
    let restored = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: AutomationAssertions())
    defer { restored.shutdown() }
    #expect(scriptHolds(restored) == [first])
  }

  @Test func scriptStartKeepsHistoryWhenFinalAssertionSyncFails() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let assertions = AutomationAssertions()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: assertions)
    let service = AutomationService()
    service.bind(model)
    defer {
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
    let first = try await service.startScript(.init(duration: 60))
    // The preflight sync passes, the commit sync fails, and the rollback sync passes again.
    assertions.failsAfter = 1
    await #expect(throws: (any Error).self) { try await service.startScript(.init(duration: 90)) }
    #expect(assertions.failsAfter == nil)
    #expect(model.engine.holds.map(\.id) == [first])
    #expect(model.history.active.map(\.holdID) == [first])
    #expect(model.history.records.isEmpty)
  }
}

@MainActor private final class AutomationAssertions: AssertionControlling {
  var fails = false
  /// Succeeds this many more times, then fails once.
  var failsAfter: Int?
  init(fails: Bool = false) { self.fails = fails }
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {
    if let remaining = failsAfter {
      if remaining == 0 {
        failsAfter = nil
        throw InputError("Fixture assertion failure")
      }
      failsAfter = remaining - 1
    }
    if fails { throw InputError("Fixture assertion failure") }
  }
  func releaseAll() {}
}
