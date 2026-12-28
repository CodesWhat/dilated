import DilatedControl
import DilatedCore
import Foundation
import Testing
import os

@testable import DilatedUI

@MainActor struct ClosedLidControllerTests {
  @Test func triggerClosedLidRequiresArmingAfterReconstructionAndStop() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let endpoint = SocketEndpoint(stateDirectory: directory)
    let model = AppModel(
      endpoint: endpoint, power: { .init() }, assertions: ControllerAssertions(),
      closedLid: fixture.controller(), closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    #expect(!model.closedLid.active && fixture.transport.actions.isEmpty)
    try await model.armClosedLidTrigger(id: rule.id)
    #expect(model.closedLid.active && model.engine.desiredState.closedLid)
    #expect(model.armedClosedLidTriggers == [rule.id])
    model.stopAll()
    try await model.synchronizeClosedLid()
    #expect(model.armedClosedLidTriggers.isEmpty && model.engine.automationPaused)
    model.resumeAutomation()
    model.reconcileTriggers(input)
    #expect(model.engine.holds.count == 1 && !model.engine.desiredState.closedLid)
    let enables = fixture.transport.actions.filter { $0 == .enable }.count
    let restored = AppModel(
      endpoint: endpoint, power: { .init() }, assertions: ControllerAssertions(),
      closedLid: fixture.controller(), closedLidPermission: readyPermissionModel())
    defer { restored.shutdown() }
    restored.reconcileTriggers(input)
    #expect(restored.triggerRules == [rule] && restored.engine.holds.count == 1)
    #expect(restored.armedClosedLidTriggers.isEmpty && !restored.closedLid.active)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == enables)
  }

  @Test func twoArmedTriggersShareTheLeaseAndDisarmingOneKeepsTheOther() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var build = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    build.closedLid = true
    var upload = TriggerRule(name: "Upload", criteria: [.process(name: "upload")])
    upload.closedLid = true
    upload.graceSeconds = 60
    try model.saveTrigger(build)
    try model.saveTrigger(upload)
    var input = TriggerInputs()
    input.processNames = ["make", "upload"]
    model.reconcileTriggers(input)
    try await model.armClosedLidTrigger(id: build.id)
    try await model.armClosedLidTrigger(id: upload.id)
    #expect(model.engine.holds.allSatisfy { $0.closedLid == true })
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 1)
    let first = try #require(model.engine.holds.first { $0.label == "Build" })
    try await model.setClosedLid(id: first.id, enabled: false)
    model.reconcileTriggers(input)
    #expect(model.armedClosedLidTriggers == [upload.id])
    #expect(model.closedLid.active && model.engine.holds.count == 2)
    #expect(model.engine.holds.first { $0.id == first.id }?.closedLid != true)
    try await model.disarmClosedLidTrigger(id: upload.id)
    #expect(!model.closedLid.active && !model.engine.desiredState.closedLid)
    #expect(model.engine.holds.count == 2 && model.armedClosedLidTriggers.isEmpty)
    #expect(await fixture.power.readback().confirmedDisabled)
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    #expect(model.triggerStatuses[upload.id]?.contains("Ending after grace period") == true)
  }

  @Test func aTriggerSafetyStopCannotRearmWhenConditionsOrTemperatureRecover() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    try await model.armClosedLidTrigger(id: rule.id)
    fixture.inputs.overheat()
    await fixture.service.tick()
    try await model.closedLid.refresh()
    #expect(model.armedClosedLidTriggers.isEmpty && !model.closedLid.active)
    #expect(model.engine.holds.count == 1 && !model.engine.desiredState.closedLid)
    fixture.inputs.cool()
    model.reconcileTriggers(.init())
    model.reconcileTriggers(input)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 1)
    try await model.armClosedLidTrigger(id: rule.id)
    #expect(model.closedLid.active)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 2)
  }

  @Test func stopDuringTriggerEnableCannotRearmAfterAnImmediateResume() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    fixture.transport.delayEnableReply = true
    let enabling = Task { try await model.armClosedLidTrigger(id: rule.id) }
    await fixture.transport.waitForEnableReply()
    model.stopAll()
    model.resumeAutomation()
    model.reconcileTriggers(input)
    fixture.transport.releaseReply()
    await #expect(throws: (any Error).self) { try await enabling.value }
    try await model.synchronizeClosedLid()
    #expect(model.armedClosedLidTriggers.isEmpty && !model.engine.desiredState.closedLid)
    #expect(model.engine.holds.count == 1)
    #expect(await fixture.power.readback().confirmedDisabled)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 1)
  }

  @Test func stopDuringPermissionRefreshCannotArmAfterAnImmediateResume() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = RefreshGate()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel(recovery: { await gate.hold() }))
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    await gate.arm()
    let arming = Task { try await model.armClosedLidTrigger(id: rule.id) }
    await gate.waitUntilHeld()
    model.stopAll()
    model.resumeAutomation()
    await gate.release()
    await #expect(throws: (any Error).self) { try await arming.value }
    #expect(model.armedClosedLidTriggers.isEmpty && !model.closedLid.active)
    #expect(!fixture.transport.actions.contains(.enable))
  }

  @Test(arguments: [false, true])
  func aNormalHoldPowerGuardAlsoDisarmsClosedLidTriggers(lowPower: Bool) async throws {
    let fixture = await ControllerFixture()
    var power = PowerState()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { power },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    model.settings.batteryFloor = 50
    model.settings.historyEnabled = false
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    try await model.armClosedLidTrigger(id: rule.id)
    power = lowPower ? .init(lowPowerMode: true) : .init(onBattery: true, batteryPercent: 40)
    model.refreshPower()
    try await model.synchronizeClosedLid()
    #expect(model.armedClosedLidTriggers.isEmpty && !model.closedLid.active)
    power = .init()
    model.refreshPower()
    model.reconcileTriggers(.init())
    model.reconcileTriggers(input)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 1)
    #expect(model.engine.holds.count == 1 && !model.engine.desiredState.closedLid)
  }

  @Test func anArmedTriggerCanStartLaterAndRestartAfterAnOrdinaryConditionEnd() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try await model.armClosedLidTrigger(id: rule.id)
    #expect(model.engine.holds.isEmpty && !model.closedLid.active)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    try await waitForTriggerLid { model.engine.desiredState.closedLid }
    model.reconcileTriggers(.init())
    try await model.synchronizeClosedLid()
    #expect(!model.closedLid.active && model.armedClosedLidTriggers == [rule.id])
    model.reconcileTriggers(input)
    try await waitForTriggerLid { model.engine.desiredState.closedLid }
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 2)
    #expect(model.engine.holds.count == 1)
  }

  @Test func aManualEnableCanFinishBeforeQueuedTriggerWorkWithoutDisarmingTheTrigger() async throws
  {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try await model.armClosedLidTrigger(id: rule.id)
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    try await model.setClosedLid(id: manual.id, enabled: true)
    #expect(model.armedClosedLidTriggers == [rule.id])
    try await waitForTriggerLid { model.engine.holds.allSatisfy { $0.closedLid == true } }
    #expect(model.engine.holds.count == 2)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 1)
  }

  @Test func aCancelledQuitKeepsPublishingTheAwakeState() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let store = AwakeControlStateStore(directory: directory)
    let publisher = AwakeControlPublisher(store: store, appPID: 42, reload: {})
    model.onChange = { [weak model] in
      if let model { publisher.publish(model.engine.snapshot) }
    }
    model.start(duration: 120)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    await fixture.power.denyReset()
    #expect(await model.prepareToQuit(deadline: .seconds(60)) == false)
    #expect(store.read()?.isAwake(at: Date(), hostIsRunning: true) == true)
    model.stopAll()
    #expect(store.read()?.automationPaused == true)
  }

  @Test func aFailedQuitDisarmsTriggersWaitingForFutureConditions() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try await model.armClosedLidTrigger(id: rule.id)
    model.start(duration: 120)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    await fixture.power.denyReset()
    #expect(await model.prepareToQuit(deadline: .seconds(60)) == false)
    #expect(model.armedClosedLidTriggers.isEmpty)
    await fixture.power.allowReset()
  }

  @Test func loginRecoveryWarningRefreshesTheMenuWithoutRevertingClosedLid() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      helperMigration: inertMigration(directory), closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let service = RecoveryService()
    service.status = .requiresApproval
    model.loginRecovery = LoginRecovery(service: service)
    model.start(duration: 3600)
    let hold = try #require(model.engine.holds.first)
    var displayedMessages: [String] = []
    model.onChange = { [weak model] in
      if let message = model?.message { displayedMessages.append(message) }
    }

    try await model.setClosedLid(id: hold.id, enabled: true)

    let warning = try #require(model.message)
    #expect(warning.contains("Login Items & Extensions"))
    #expect(displayedMessages.contains(warning))
    #expect(model.closedLid.active)
    #expect(model.engine.desiredState.closedLid)
    #expect(service.registrations == 0)
    try await model.setClosedLid(id: hold.id, enabled: false)
  }

  @Test(arguments: [false, true])
  func disarmingOrEditingDuringTriggerEnableCannotRestoreItsPermission(edit: Bool) async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    fixture.transport.delayEnableReply = true
    let enabling = Task { try await model.armClosedLidTrigger(id: rule.id) }
    await fixture.transport.waitForEnableReply()
    if edit {
      rule.name = "Edited build"
      try model.saveTrigger(rule)
      model.reconcileTriggers(input)
    } else {
      try await model.disarmClosedLidTrigger(id: rule.id)
    }
    fixture.transport.releaseReply()
    await #expect(throws: (any Error).self) { try await enabling.value }
    try await model.synchronizeClosedLid()
    #expect(model.armedClosedLidTriggers.isEmpty && !model.engine.desiredState.closedLid)
    #expect(model.engine.holds.count == 1 && model.engine.holds[0].label == rule.name)
    #expect(await fixture.power.readback().confirmedDisabled)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 1)
  }

  @Test func anUnsafeInitialTriggerEnableDisarmsUntilExplicitlyRequestedAgain() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    fixture.inputs.overheat()
    await #expect(throws: (any Error).self) { try await model.armClosedLidTrigger(id: rule.id) }
    #expect(model.armedClosedLidTriggers.isEmpty && !model.engine.desiredState.closedLid)
    #expect(model.engine.holds.count == 1 && model.attention?.contains("hot") == true)
    fixture.inputs.cool()
    model.reconcileTriggers(input)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 1)
    #expect(await fixture.power.readback().confirmedDisabled)
  }

  @Test func closedLidMovesBetweenArmedTriggersWithoutWaitingForAnotherInputEvent() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryWarningAccepted = true
    var build = TriggerRule(name: "Build", criteria: [.process(name: "make")])
    build.closedLid = true
    var upload = TriggerRule(name: "Upload", criteria: [.process(name: "upload")])
    upload.closedLid = true
    try model.saveTrigger(build)
    try model.saveTrigger(upload)
    try await model.armClosedLidTrigger(id: build.id)
    try await model.armClosedLidTrigger(id: upload.id)
    var input = TriggerInputs()
    input.processNames = ["make"]
    model.reconcileTriggers(input)
    try await waitForTriggerLid { model.engine.desiredState.closedLid }
    input.processNames = ["upload"]
    model.reconcileTriggers(input)
    try await waitForTriggerLid { model.engine.desiredState.closedLid }
    #expect(model.engine.holds.count == 1 && model.engine.holds[0].label == "Upload")
    #expect(model.armedClosedLidTriggers == [build.id, upload.id])
    // The lease moves across, so a shut Mac doesn't sleep between the two.
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == 1)
    #expect(!fixture.transport.actions.contains(.disable))
  }

  private func waitForTriggerLid(_ condition: @MainActor () -> Bool) async throws {
    _ = try await stallTolerantWait(poll: .milliseconds(5), condition)
    #expect(condition())
  }

  @Test(arguments: [false, true])
  func quitPreparationReplaysTheFirstEndConditionOnlyIfItFails(fails: Bool) async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.stopOnScreenLock = true
    model.settings.stopOnBattery = true
    model.start(duration: 120)
    let hold = try #require(model.engine.holds.first)
    try await model.setClosedLid(id: hold.id, enabled: true)
    if fails { await fixture.power.denyReset() }
    fixture.transport.beforeDisable = { [weak model] in
      guard let model else { return }
      model.handleSystemTransition(.screenLock)
      model.handleSystemTransition(.batteryPower)
      #expect(model.engine.holds.map(\.id) == [hold.id])
    }

    #expect(await model.prepareToQuit(deadline: .seconds(60)) != fails)
    #expect(model.history.records.map(\.endReason) == [fails ? .screenLocked : .quit])
    #expect(model.engine.holds.isEmpty)
    if fails {
      #expect(model.engine.automationPaused)
      #expect(model.message?.contains("staying open") == true)
      await fixture.power.allowReset()
    }
  }

  @Test(arguments: [false, true])
  func aHoldExpiringDuringQuitPreparationEndsOnceOnlyIfTheQuitFails(fails: Bool) async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let runner = FakeEventRunner()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      helperMigration: inertMigration(directory), closedLidPermission: readyPermissionModel(),
      eventRunner: runner, isolatedForUISmoke: true)
    defer { model.shutdown() }
    model.settings.eventActions = actionPerEvent.filter { $0.event == .holdEnded }
    model.begin()
    model.start(duration: 120)
    let lid = try #require(model.engine.holds.first)
    try await model.setClosedLid(id: lid.id, enabled: true)
    model.start(duration: 0.5)
    try #require(model.engine.holds.count == 2)
    if fails { await fixture.power.denyReset() }
    fixture.transport.beforeDisable = { [weak model] in
      Thread.sleep(forTimeInterval: 0.6)
      model?.tick()
    }

    #expect(await model.prepareToQuit(deadline: .seconds(60)) != fails)
    try await settleEvents(model)
    if fails {
      #expect(model.engine.holds.map(\.id) == [lid.id])
      #expect(await model.prepareToQuit(deadline: .seconds(60)) == false)
      try await settleEvents(model)
      #expect(runner.runs.map(\.arguments) == [["hold-ended", "Manual timer", "expired"]])
      await fixture.power.allowReset()
    } else {
      #expect(runner.runs.isEmpty)
    }
  }

  @Test func anUpdateCannotEndAnActiveClosedLidSession() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: fixture.controller())
    defer { model.shutdown() }
    model.start(duration: 120)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    #expect(await model.prepareToUpdate(deadline: .seconds(60)) == false)
    #expect(model.closedLid.active)
    #expect(model.engine.holds.count == 1)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: false)
    #expect(await model.prepareToUpdate(deadline: .seconds(60)))
    let restored = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { restored.shutdown() }
    #expect(restored.engine.holds.count == 1)
    #expect(!restored.engine.desiredState.closedLid)
  }

  @Test func resettingSettingsEndsClosedLidThroughTheNormalPathAndKeepsTheHold() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryFloor = 30
    model.settings.defaultMinutes = 45
    model.start(duration: 600)
    let id = try #require(model.engine.holds.first?.id)
    #expect(!model.resetEndsClosedLid)
    try await model.setClosedLid(id: id, enabled: true)
    #expect(model.resetEndsClosedLid && model.closedLid.active)

    _ = try await model.resetAllSettings()

    #expect(!model.resetEndsClosedLid && !model.engine.desiredState.closedLid)
    #expect(!model.closedLid.active)
    #expect(fixture.transport.actions.contains(.disable))
    #expect(model.engine.holds.map(\.id) == [id])
    #expect(model.settings.closedLidBatteryFloor == AppSettings().closedLidBatteryFloor)
    #expect(model.settings.defaultMinutes == AppSettings().defaultMinutes)
  }

  @Test func aWriteFailureAfterClosedLidTeardownSaysClosedLidWasTurnedOff() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let settingsFile = directory.appendingPathComponent("settings.json")
    defer {
      try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: settingsFile.path)
      try? FileManager.default.removeItem(at: directory)
    }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.defaultMinutes = 45
    model.start(duration: 600)
    let id = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: id, enabled: true)
    let recovery = directory.appendingPathComponent("recovery", isDirectory: true)
    // Teardown and its state save succeed, then replacing the locked settings file fails.
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: settingsFile.path)

    var message = ""
    do { _ = try await model.resetAllSettings() } catch { message = error.localizedDescription }

    #expect(message.hasPrefix("Settings were not reset, but closed-lid mode was turned off."))
    #expect(!model.closedLid.active)
    #expect(try FileManager.default.contentsOfDirectory(atPath: recovery.path).isEmpty)
    #expect(model.settings.defaultMinutes == 45)
  }

  @Test func resetDoesNotClaimClosedLidWasTurnedOffWhileSleepStaysDisabled() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.start(duration: 600)
    let id = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: id, enabled: true)
    await fixture.power.denyReset()

    var message = ""
    do { _ = try await model.resetAllSettings() } catch { message = error.localizedDescription }

    #expect(message.hasPrefix("Settings were not reset."))
    #expect(!message.contains("turned off"))
    await fixture.power.allowReset()
  }

  @Test func aWriteFailureDoesNotClaimClosedLidWasTurnedOffWhenTheReadbackIsUnavailable()
    async throws
  {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let settingsFile = directory.appendingPathComponent("settings.json")
    defer {
      try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: settingsFile.path)
      try? FileManager.default.removeItem(at: directory)
    }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.defaultMinutes = 45
    model.start(duration: 600)
    let id = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: id, enabled: true)
    await fixture.power.makeReadbackUnavailableAfterReset()
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: settingsFile.path)

    var message = ""
    do { _ = try await model.resetAllSettings() } catch { message = error.localizedDescription }

    // The reset reached the power layer, but macOS gave no reading back.
    #expect(await fixture.power.readback().effectiveDisabled == nil)
    #expect(model.closedLid.state?.readback.effectiveDisabled == nil)
    #expect(message.hasPrefix("Settings were not reset."))
    #expect(!message.contains("turned off"))
  }

  @Test func resettingSettingsWithoutClosedLidLeavesItAlone() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(),
      closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.settings.closedLidBatteryFloor = 30
    model.start(duration: 600)
    #expect(!model.resetEndsClosedLid)
    _ = try await model.resetAllSettings()
    #expect(!fixture.transport.actions.contains(.enable))
    #expect(!fixture.transport.actions.contains(.disable))
    #expect(model.engine.holds.count == 1)
    #expect(model.settings.closedLidBatteryFloor == AppSettings().closedLidBatteryFloor)
  }

  @Test func aDifferentHelperBuildCannotEnableClosedLid() async throws {
    let fixture = await ControllerFixture()
    let controller = ClosedLidController(
      transport: fixture.transport, expectedBuild: { "new-build" })
    defer { controller.invalidate() }
    await #expect(throws: (any Error).self) { try await controller.enable(policy: .init()) }
    #expect(!controller.active)
    #expect(controller.lastError?.contains("update") == true)
    let state = await fixture.power.readback()
    #expect(state.confirmedDisabled)
  }

  @Test func aGuardStopEndsIntentAndNeverRearmsOnRefresh() async throws {
    let fixture = await ControllerFixture()
    let controller = fixture.controller()
    defer { controller.invalidate() }
    var ended: String?
    controller.onEnded = { ended = $0 }
    try await controller.enable(policy: .init())
    #expect(controller.active)
    fixture.inputs.overheat()
    await fixture.service.tick()
    try await controller.refresh()
    #expect(!controller.active)
    #expect(ended?.contains("hot") == true)
    fixture.inputs.cool()
    try await controller.refresh()
    await #expect(throws: (any Error).self) { try await controller.heartbeat() }
    #expect(!controller.active)
    let state = await fixture.power.readback()
    #expect(state.confirmedDisabled)
  }

  @Test func aStaleNoLeaseReplyDeliveredAfterTheEnableReplyKeepsTheLease() async throws {
    let fixture = await ControllerFixture()
    let controller = fixture.controller()
    defer { controller.invalidate() }
    var ended: [String] = []
    controller.onEnded = { ended.append($0) }
    let transport = fixture.transport
    let box = TaskBox()
    // A status captured while the enable is being handled: built before the lease exists, so its
    // sequence is older than the enable reply's, but it reaches the controller afterwards.
    transport.duringEnable = {
      transport.holdNextStatus = true
      box.task = Task { try await controller.refresh() }
      await transport.waitForHeldStatus()
    }
    try await controller.enable(policy: .init())
    #expect(controller.hasLease)
    let applied = controller.state
    transport.releaseHeldStatus()
    try await #require(box.task).value
    #expect(controller.hasLease)
    #expect(controller.active)
    #expect(ended.isEmpty)
    #expect(controller.state == applied)
    try await controller.heartbeat()
  }

  @Test func aNewerLeaseEndingReplyStillClearsTheLease() async throws {
    let fixture = await ControllerFixture()
    let controller = fixture.controller()
    defer { controller.invalidate() }
    var ended: [String] = []
    controller.onEnded = { ended.append($0) }
    try await controller.enable(policy: .init())
    fixture.inputs.overheat()
    await fixture.service.tick()
    try await controller.refresh()
    #expect(!controller.hasLease)
    #expect(ended.count == 1)
  }

  @Test func sequenceZeroRepliesAreStillReconciled() async throws {
    let fixture = await ControllerFixture()
    let controller = fixture.controller()
    defer { controller.invalidate() }
    var ended: [String] = []
    controller.onEnded = { ended.append($0) }
    try await controller.enable(policy: .init())
    fixture.inputs.overheat()
    await fixture.service.tick()
    fixture.transport.zeroSequence = true
    try await controller.refresh()
    #expect(!controller.hasLease)
    #expect(ended.count == 1)
  }

  @Test func stopDuringAnEnableReplyCannotRearmTheClient() async throws {
    let fixture = await ControllerFixture()
    let controller = fixture.controller()
    defer { controller.invalidate() }
    fixture.transport.delayEnableReply = true
    let enabling = Task { try await controller.enable(policy: .init()) }
    await fixture.transport.waitForEnableReply()
    defer { fixture.transport.releaseReply() }
    try await controller.disable()
    fixture.transport.releaseReply()
    await #expect(throws: CancellationError.self) { try await enabling.value }
    #expect(!controller.active)
    #expect(controller.state?.readback.confirmedDisabled == true)
    let state = await fixture.power.readback()
    #expect(state.confirmedDisabled)
  }

  @Test func modelMergesLidRequestsAndStopClearsThePowerFlag() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: fixture.controller())
    defer { model.shutdown() }
    model.start(duration: 120)
    model.start(duration: 180)
    let first = model.engine.holds[0].id
    let second = model.engine.holds[1].id
    try await model.setClosedLid(id: first, enabled: true)
    try await model.setClosedLid(id: second, enabled: true)
    #expect(model.engine.desiredState.closedLid)
    model.stop(id: first)
    try await model.synchronizeClosedLid()
    #expect(model.closedLid.active)
    model.stopAll()
    try await model.synchronizeClosedLid()
    #expect(model.engine.automationPaused)
    #expect(!model.closedLid.active)
    let state = await fixture.power.readback()
    #expect(state.confirmedDisabled)
  }

  @Test func aGuardStopClearsModelIntentButKeepsOrdinaryHolds() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: fixture.controller())
    defer { model.shutdown() }
    model.start(duration: 120)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    fixture.inputs.overheat()
    await fixture.service.tick()
    try await model.closedLid.refresh()
    #expect(!model.engine.desiredState.closedLid)
    #expect(model.engine.holds.count == 1)
    #expect(model.attention?.contains("hot") == true)
    fixture.inputs.cool()
    model.refreshPower()
    #expect(!model.engine.desiredState.closedLid)
  }

  @Test func quitConfirmsResetBeforeDiscardingTimers() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: fixture.controller())
    defer { model.shutdown() }
    model.start(duration: 120)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    let canQuit = await model.prepareToQuit(deadline: .seconds(60))
    #expect(canQuit)
    #expect(model.engine.holds.isEmpty)
    let state = await fixture.power.readback()
    #expect(state.confirmedDisabled)
  }

  @Test func failedResetKeepsQuitBlockedAndStopCannotClaimSuccess() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: fixture.controller())
    defer { model.shutdown() }
    model.start(duration: 120)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    await fixture.power.denyReset()
    #expect(await model.prepareToQuit(deadline: .seconds(60)) == false)
    #expect(model.engine.holds.count == 1)
    #expect(model.attention?.contains("staying open") == true)
    await #expect(throws: (any Error).self) { try await model.synchronizeClosedLid() }
    await fixture.power.allowReset()
    await fixture.service.tick()
    #expect(await model.prepareToQuit(deadline: .seconds(60)))
  }

  @Test func acceptingTheBatteryWarningNeverOverridesTheClosedLidFloor() async throws {
    let fixture = await ControllerFixture()
    fixture.inputs.battery(percent: 15)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { PowerState(onBattery: true, batteryPercent: 15) }, closedLid: fixture.controller())
    defer { model.shutdown() }
    model.settings.overrideLowPower = true
    var warnings = 0
    model.onClosedLidBatteryWarning = {
      warnings += 1
      return true
    }
    model.start(duration: 120)
    await #expect(throws: (any Error).self) {
      try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    }
    #expect(warnings == 1)
    #expect(model.settings.closedLidBatteryWarningAccepted)
    #expect(!model.engine.desiredState.closedLid)
    let state = await fixture.power.readback()
    #expect(state.confirmedDisabled)
  }

  @Test func controlWaitsForPowerConfirmationAndRenewalsCannotRearm() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: fixture.controller())
    defer { model.shutdown() }
    let response = await model.control(.init(action: .lease, duration: 60, closedLid: true))
    #expect(response.ok)
    #expect(response.helper?.enabled == true)
    let id = try #require(response.id)
    fixture.inputs.overheat()
    await fixture.service.tick()
    try await model.closedLid.refresh()
    fixture.inputs.cool()
    let denied = await model.control(.init(action: .renew, id: id, duration: 60, closedLid: true))
    #expect(!denied.ok)
    let renewed = await model.control(.init(action: .renew, id: id, duration: 60))
    #expect(renewed.ok)
    #expect(!model.closedLid.active)
    #expect(!model.engine.desiredState.closedLid)
    let stopped = await model.control(.init(action: .stopAll))
    #expect(stopped.ok)
    #expect(stopped.helper?.readback.confirmedDisabled == true)
  }

  @Test func automationAwaitsHelperConfirmationAndCannotRearmWhilePaused() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let service = AutomationService()
    service.bind(model)
    let id = try await service.start(duration: 120)
    let deadline = model.engine.holds.first?.expiry
    try await service.setClosedLid(id: id, enabled: true)
    #expect(model.closedLid.state?.enabled == true)
    #expect(model.engine.holds.first?.expiry == deadline)
    try await service.stop()
    #expect(await fixture.power.readback().confirmedDisabled)
    model.start(duration: 120)
    let manual = try #require(model.engine.holds.first?.id)
    let enableCount = fixture.transport.actions.filter { $0 == .enable }.count
    await #expect(throws: (any Error).self) {
      try await service.setClosedLid(id: manual, enabled: true)
    }
    try await service.setClosedLid(id: manual, enabled: false)
    #expect(fixture.transport.actions.filter { $0 == .enable }.count == enableCount)
    #expect(model.engine.automationPaused)
  }

  @Test func stoppingDuringAutomationEnableCannotReturnSuccessfulEnable() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let service = AutomationService()
    service.bind(model)
    let id = try await service.start(duration: 120)
    fixture.transport.delayEnableReply = true
    let enabling = Task { try await service.setClosedLid(id: id, enabled: true) }
    await fixture.transport.waitForEnableReply()
    try await service.stop()
    fixture.transport.releaseReply()
    await #expect(throws: (any Error).self) { try await enabling.value }
    #expect(model.engine.holds.isEmpty)
    #expect(model.engine.automationPaused)
    #expect(await fixture.power.readback().confirmedDisabled)
  }

  @Test func automationPersistenceFailureResetsHelperInsteadOfAcknowledgingEnable() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let service = AutomationService()
    service.bind(model)
    let id = try await service.start(duration: 120)
    let file = StateStore(directory: directory).file
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    await #expect(throws: (any Error).self) {
      try await service.setClosedLid(id: id, enabled: true)
    }
    #expect(!model.engine.desiredState.closedLid)
    #expect(await fixture.power.readback().confirmedDisabled)
  }

  @Test func automationNeverPromptsForUnreviewedBatteryWarningOrPermissionSetup() async throws {
    let fixture = await ControllerFixture()
    fixture.inputs.battery(percent: 25)
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: true, batteryPercent: 25) },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: missingPermissionModel())
    defer { model.shutdown() }
    let service = AutomationService()
    service.bind(model)
    var prompts = 0
    model.onClosedLidBatteryWarning = {
      prompts += 1
      return true
    }
    let id = try await service.start(duration: 120)
    await #expect(throws: (any Error).self) {
      try await service.setClosedLid(id: id, enabled: true)
    }
    #expect(prompts == 0)
    #expect(!fixture.transport.actions.contains(.enable))
    model.settings.closedLidBatteryWarningAccepted = true
    await #expect(throws: (any Error).self) {
      try await service.setClosedLid(id: id, enabled: true)
    }
    #expect(!fixture.transport.actions.contains(.enable))
  }

  @Test(arguments: [false, true])
  func passiveStatusAndPowerRefreshDoNotCancelAPendingEnable(automated: Bool) async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let service = AutomationService()
    service.bind(model)
    let id: UUID
    if automated {
      id = try await service.start(duration: 120)
    } else {
      model.stopAll()
      model.start(duration: 120)
      id = try #require(model.engine.holds.first?.id)
    }
    fixture.transport.delayEnableReply = true
    let enabling = Task {
      if automated {
        try await service.setClosedLid(id: id, enabled: true)
      } else {
        try await model.setClosedLid(id: id, enabled: true)
      }
    }
    await fixture.transport.waitForEnableReply()
    #expect(try await service.status().contains("Closed-lid permission state: changing"))
    await #expect(throws: (any Error).self) { try await service.script(.closedLidEnabled) }
    model.refreshPower()
    #expect(!fixture.transport.actions.contains(.disable))
    fixture.transport.releaseReply()
    try await enabling.value
    #expect(model.engine.desiredState.closedLid)
    try await service.stop()
    #expect(await fixture.power.readback().confirmedDisabled)
  }

  @Test func cancellingAutomationDuringEnableResetsRatherThanCommitting() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let service = AutomationService()
    service.bind(model)
    let id = try await service.start(duration: 120)
    fixture.transport.delayEnableReply = true
    let enabling = Task { try await service.setClosedLid(id: id, enabled: true) }
    await fixture.transport.waitForEnableReply()
    enabling.cancel()
    fixture.transport.releaseReply()
    await #expect(throws: CancellationError.self) { try await enabling.value }
    #expect(!model.engine.desiredState.closedLid)
    #expect(await fixture.power.readback().confirmedDisabled)
    try await service.stop()
  }

  @Test func policyChangesDuringAnEnableInvalidateTheOldRequest() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ControllerAssertions(), closedLid: fixture.controller(),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    let service = AutomationService()
    service.bind(model)
    let id = try await service.start(duration: 120)
    fixture.transport.delayEnableReply = true
    let enabling = Task { try await service.setClosedLid(id: id, enabled: true) }
    await fixture.transport.waitForEnableReply()
    model.settings.closedLidBatteryFloor = 25
    fixture.transport.releaseReply()
    await #expect(throws: (any Error).self) { try await enabling.value }
    try await model.synchronizeClosedLid()
    #expect(!model.engine.desiredState.closedLid)
    #expect(await fixture.power.readback().confirmedDisabled)
  }

  @Test func closedLidLinksRequireTheSeparateOptIn() async throws {
    let fixture = await ControllerFixture()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: fixture.controller())
    defer { model.shutdown() }
    let url = URL(string: "dilated://awake?for=1h&lid=closed")!
    await model.openURL(url)
    #expect(model.engine.holds.isEmpty)
    #expect(model.message?.contains("Closed lid page") == true)
    model.settings.closedLidURLAutomation = true
    await model.openURL(url)
    #expect(model.closedLid.active)
    #expect(model.engine.holds.count == 1)
    #expect(await model.prepareToQuit(deadline: .seconds(60)))
  }
}

@MainActor private final class ControllerAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}

@MainActor private struct ControllerFixture {
  let inputs: ControllerInputs
  let power: ControllerPower
  let service: ClosedLidService
  let transport: InProcessHelperTransport
  init(start: Bool = true) async {
    inputs = ControllerInputs()
    power = ControllerPower()
    let readings = inputs
    service = ClosedLidService(
      power: power, environment: { readings.read() }, clock: { 0 }, buildIdentity: "test-build")
    if start { await service.start() }
    transport = InProcessHelperTransport(service: service)
  }
  func controller() -> ClosedLidController {
    ClosedLidController(transport: transport, expectedBuild: { "test-build" })
  }
}

/// Holds one permission refresh until the test releases it.
@MainActor private final class RefreshGate {
  private var armed = false
  private var held: CheckedContinuation<Void, Never>?
  private var waiter: CheckedContinuation<Void, Never>?
  func arm() { armed = true }
  func hold() async -> ClosedLidSessionGuard.Recovery {
    guard armed else { return .notChecked }
    armed = false
    await withCheckedContinuation { continuation in
      held = continuation
      waiter?.resume()
      waiter = nil
    }
    return .notChecked
  }
  func waitUntilHeld() async {
    guard held == nil else { return }
    await withCheckedContinuation { waiter = $0 }
  }
  func release() {
    held?.resume()
    held = nil
  }
}

@MainActor private final class TaskBox {
  var task: Task<Void, any Error>?
}

@MainActor private final class InProcessHelperTransport: HelperTransporting {
  var onDisconnect: (() -> Void)?
  var actions: [HelperAction] = []
  var delayEnableReply = false
  var failures: [HelperClientError] = []
  var disconnectBeforeFailure = false
  private let service: ClosedLidService
  private let owner = UUID()
  private var pending: (HelperReply, CheckedContinuation<HelperReply, Never>)?
  private var waiting: CheckedContinuation<Void, Never>?
  /// Runs after the controller sent `enable` and before the service handles it.
  var duringEnable: (() async -> Void)?
  var beforeDisable: (() -> Void)?
  /// Holds the next status reply after the service built it, until `releaseHeldStatus`.
  var holdNextStatus = false
  var zeroSequence = false
  private var held: (HelperReply, CheckedContinuation<HelperReply, Never>)?
  private var heldWaiter: CheckedContinuation<Void, Never>?
  init(service: ClosedLidService) { self.service = service }
  func send(_ request: HelperRequest) async throws -> HelperReply {
    actions.append(request.action)
    if !failures.isEmpty {
      let error = failures.removeFirst()
      if disconnectBeforeFailure { onDisconnect?() }
      throw error
    }
    if request.action == .enable, let duringEnable { await duringEnable() }
    if request.action == .disable, let beforeDisable {
      self.beforeDisable = nil
      beforeDisable()
    }
    var response = await service.handle(request, owner: owner)
    if zeroSequence { response.state?.sequence = 0 }
    if request.action == .status && holdNextStatus {
      holdNextStatus = false
      return await withCheckedContinuation { continuation in
        held = (response, continuation)
        heldWaiter?.resume()
        heldWaiter = nil
      }
    }
    if request.action == .enable && delayEnableReply {
      return await withCheckedContinuation { continuation in
        pending = (response, continuation)
        waiting?.resume()
        waiting = nil
      }
    }
    return response
  }
  func waitForEnableReply() async {
    guard pending == nil else { return }
    await withCheckedContinuation { waiting = $0 }
  }
  func waitForHeldStatus() async {
    guard held == nil else { return }
    await withCheckedContinuation { heldWaiter = $0 }
  }
  func releaseHeldStatus() {
    held?.1.resume(returning: held!.0)
    held = nil
  }
  func releaseReply() {
    pending?.1.resume(returning: pending!.0)
    pending = nil
  }
  func invalidate() {
    let service = service
    let owner = owner
    Task { await service.disconnected(owner: owner) }
  }
}

private final class ControllerInputs: @unchecked Sendable {
  private let lock = NSLock()
  private var thermal = ClosedLidThermal.nominal
  private var source = ClosedLidPowerSource.ac
  private var percent: Int?
  func read() -> ClosedLidEnvironment {
    lock.withLock {
      ClosedLidEnvironment(
        powerSource: source, batteryPercent: percent, thermal: thermal, lidClosed: false)
    }
  }
  func battery(percent: Int) {
    lock.withLock {
      source = .battery
      self.percent = percent
    }
  }
  func overheat() { lock.withLock { thermal = .serious } }
  func cool() { lock.withLock { thermal = .nominal } }
}
private actor ControllerPower: ClosedLidPowerControlling {
  private var value = ClosedLidReadback(effectiveDisabled: false, storedDisabled: false)
  private var resetDenied = false
  private var readbackUnavailable = false
  func setSleepDisabled(_ disabled: Bool) throws -> ClosedLidReadback {
    if !disabled && resetDenied { throw ClosedLidPowerError.commandFailed(1) }
    if !disabled && readbackUnavailable {
      value = ClosedLidReadback()
      return value
    }
    value = ClosedLidReadback(effectiveDisabled: disabled, storedDisabled: disabled)
    return value
  }
  func readback() -> ClosedLidReadback { value }
  func sleep() {}
  func denyReset() { resetDenied = true }
  func allowReset() { resetDenied = false }
  func makeReadbackUnavailableAfterReset() { readbackUnavailable = true }
}
