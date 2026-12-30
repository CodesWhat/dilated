import DilatedControl
import Foundation
import Testing

@testable import DilatedCore
@testable import DilatedUI

/// What happens while a preparation restores sleep for closed lid that's only on for agents.
enum AgentLidWait: String, CaseIterable, Sendable {
  case clientLeaves, refused, switchedOff, stoppedAll, restoreFailed, nothing
}

/// A preparation that has started and then doesn't go ahead.
enum FailedPreparation: String, CaseIterable, Sendable {
  case removalStep, cancelledRuleRemoval, updateSave, updateNowSave, clientLeaves
}

/// What happens to closed-lid arming while a preparation that will fail is under way.
enum PreparationInterruption: String, CaseIterable, Sendable {
  case nothing, stoppedAll, screenLock, disarmedTrigger, editedRule, disarmedAgents, triggersOff,
    policyChange, permissionRemoved
}

/// The two requests that turn closed lid for agents off before they prepare.
enum PreparationRequest: String, CaseIterable, Sendable { case package, update }

/// How an update preparation ends once it's turning closed lid for agents off.
enum AgentLidUpdate: String, CaseIterable, Sendable {
  case timedOut, refused, serviceFailed, stoppedAll, prepared
}

@MainActor struct PackagePreparationTests {
  @Test func controlAcknowledgementIdentifiesOnlyThePreparedApp() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(directory)
    defer { model.shutdown() }
    let response = await model.control(.init(action: .prepareUpdate))
    #expect(response.ok)
    #expect(response.appPID == ProcessInfo.processInfo.processIdentifier)
  }
  @Test func packageUpdateKeepsOnlyTimersAndDoesNotRemoveLoginOrCLI() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(directory)
    defer { model.shutdown() }
    model.stopAll()
    model.start(duration: 120)
    model.start()
    let timer = try #require(model.engine.holds.first { $0.expiry != nil })
    var removed = false
    let ready = await model.prepareForPackage(
      .update, app: app, removeLoginItem: { removed = true }, removeCommandLine: { removed = true })
    #expect(ready)
    #expect(!removed)
    let restored = try StateStore(directory: directory).load()
    #expect(restored.holds == [timer])
    #expect(restored.automationPaused)
    #expect(
      (try? PackageHandoffStore(directory: directory).requirePrepared(app: app))?.intent == .update)
    #expect(!(await model.control(.init(action: .start, duration: 60))).ok)
  }

  @Test func packageRemovalClearsTimersAndRemovesOnlyOwnedIntegration() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(directory)
    defer { model.shutdown() }
    model.start(duration: 120)
    var operations: [String] = []
    #expect(
      await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: { operations.append("login") },
        removeCommandLine: { operations.append("cli") },
        removeAgentHooks: { operations.append("hooks") }))
    #expect(operations == ["login", "hooks", "cli"])
    #expect(model.history.records.first?.endReason?.rawValue == "packageRemoval")
    #expect(try StateStore(directory: directory).load().holds.isEmpty)
    #expect(
      (try? PackageHandoffStore(directory: directory).requirePrepared(app: app))?.intent
        == .uninstall)
  }

  @Test(arguments: [PackageIntent.update, .uninstall])
  func onlyUninstallRemovesTheLoginRecoveryAgent(intent: PackageIntent) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(directory)
    defer { model.shutdown() }
    let service = RecoveryService()
    service.status = .enabled
    model.loginRecovery = LoginRecovery(service: service)

    #expect(
      await model.prepareForPackage(
        intent, app: app, removeLoginItem: {}, removeCommandLine: {}, removeAgentHooks: {}))
    #expect(service.removals == (intent == .uninstall ? 1 : 0))
  }

  @Test func failingToUnregisterRecoveryLeavesThePackageUnprepared() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(directory)
    defer { model.shutdown() }
    let service = RecoveryService()
    service.status = .requiresApproval
    service.removalError = InputError("login recovery removal failed")
    model.loginRecovery = LoginRecovery(service: service)

    #expect(
      !(await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: {}, removeCommandLine: {}, removeAgentHooks: {})))
    #expect(service.removals == 1)
    #expect(model.message?.contains("login recovery removal failed") == true)
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
  }

  @Test func uninstallFallbackRemovesOnlyDilatedsOpenCodePlugin() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let plugins = home.appendingPathComponent(".config/opencode/plugins")
    try FileManager.default.createDirectory(at: plugins, withIntermediateDirectories: true)
    let file = plugins.appendingPathComponent("dilated.js")
    let executable = app.appendingPathComponent("Contents/MacOS/dilated")
    try OpenCodePluginInstallation(file: file, executable: executable).install()
    AppModel.removeAgentIntegrations(home: home, executable: executable)
    #expect(!FileManager.default.fileExists(atPath: file.path))
    try Data("// someone else's plugin\n".utf8).write(to: file)
    AppModel.removeAgentIntegrations(home: home, executable: executable)
    #expect(FileManager.default.fileExists(atPath: file.path))
  }

  @Test func failedIntegrationRemovalLeavesAppOpenWithoutPackagePermission() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(directory)
    defer { model.shutdown() }
    model.start(duration: 120)
    #expect(
      !(await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: { throw InputError("login removal failed") },
        removeCommandLine: {}, removeAgentHooks: {})))
    #expect(model.engine.holds.count == 1)
    #expect(model.message?.contains("login removal failed") == true)
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
  }

  @Test func packageRemovalLeavesTheSudoRuleAloneUnlessAsked() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let world = RuleWorld(outcome: .succeeded)
    let model = makeModel(directory, permission: world.model())
    defer { model.shutdown() }
    #expect(
      await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: {}, removeCommandLine: {},
        removeAgentHooks: {}))
    #expect(world.scripts.isEmpty && world.installed)
    #expect(model.message?.contains("--remove-lid-permission") == true)
  }

  @Test func packageRemovalExplainsTheAvailablePermissionRemovalPath() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let world = RuleWorld(outcome: .succeeded)
    let permission = world.model()
    await permission.refresh()
    let model = makeModel(directory, permission: permission)
    defer { model.shutdown() }
    #expect(
      await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: {}, removeCommandLine: {},
        removeAgentHooks: {}))
    #expect(model.message?.contains("dilated lid-permission remove") == true)
    #expect(model.message?.contains("Closed lid page") == true)
  }

  @Test func packageRemovalWithPermissionFlagRemovesTheRule() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let world = RuleWorld(outcome: .succeeded)
    let model = makeModel(directory, permission: world.model())
    defer { model.shutdown() }
    let response = await model.control(.init(action: .prepareUninstall, removeLidPermission: true))
    #expect(response.ok)
    #expect(world.scripts.count == 1 && !world.installed)
  }

  @Test(arguments: [PrivilegedScriptOutcome.cancelled, .failed("sudoers is read-only")])
  func aCancelledOrFailedRuleRemovalLeavesTheAppOpenAndUnprepared(
    outcome: PrivilegedScriptOutcome
  ) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let world = RuleWorld(outcome: outcome)
    let model = makeModel(directory, permission: world.model())
    defer { model.shutdown() }
    model.start(duration: 120)
    #expect(
      !(await model.prepareForPackage(
        .uninstall, app: app, removeLidPermission: true, removeLoginItem: {},
        removeCommandLine: {}, removeAgentHooks: {})))
    #expect(model.engine.holds.count == 1 && world.installed)
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
  }

  @Test func updatePreparationTurnsAnActiveClosedLidSessionOffThroughTheSudoPath() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let power = SessionPower()
    let controller = ClosedLidController(
      transport: LocalClosedLidTransport(
        power: power,
        // Fixed readings: CI runners have no battery or thermal data, which the real reader
        // reports as unavailable and the governor refuses.
        environment: {
          ClosedLidEnvironment(powerSource: .ac, thermal: .nominal, lidClosed: false)
        },
        tickInterval: .seconds(3600)))
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, closedLid: controller,
      helperMigration: inertMigration(directory))
    defer { model.shutdown() }
    model.start(duration: 120)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    #expect(await power.disabled)
    #expect(!(await model.prepareForPackage(.update, app: app)))
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: false)
    #expect(await model.prepareForPackage(.update, app: app))
    #expect(!(await power.disabled))
  }

  @Test func aRequestDuringTheLaunchCheckWaitsForItThenSucceeds() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let model = makeModel(
      directory, permission: readyPermissionModel(), migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    model.begin()
    #expect(try await stallTolerantWait { model.helperMigration.running })
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting || ready != nil })
    #expect(ready == nil)
    await gate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == true)
    #expect(
      (try? PackageHandoffStore(directory: directory).requirePrepared(app: app))?.intent == .update)
  }

  @Test func aLaunchCheckThatNeverFinishesIsRefusedAndLeavesTheAppOpen() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let model = makeModel(directory, migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    let migration = Task { await model.helperMigration.run() }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    #expect(
      !(await model.prepareForPackage(.update, app: app, waitingUpTo: .milliseconds(50))))
    #expect(
      model.message == "Dilated is still finishing its launch check. Try again in a moment.")
    #expect(!model.isStopped && !model.packageRequestWaiting)
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
    model.start(duration: 60)
    #expect(model.engine.holds.count == 1)
    await gate.open()
    await migration.value
  }

  @Test(arguments: [false, true])
  func aWaitingRequestStopsWhenItIsCancelledOrTheAppStops(cancel: Bool) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let model = makeModel(directory, migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    let migration = Task { await model.helperMigration.run() }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    var ready: Bool?
    let request = Task {
      ready = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting })
    if cancel { request.cancel() } else { model.shutdown() }
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false)
    #expect(
      model.message
        == (cancel
          ? "Dilated is still finishing its launch check. Try again in a moment."
          : "Dilated is already preparing or quitting. If it stays open, try again."))
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
    await gate.open()
    await migration.value
  }

  @Test func aSecondRequestDuringTheWaitIsRefused() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let model = makeModel(directory, migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    let migration = Task { await model.helperMigration.run() }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    var first: Bool?
    Task {
      first = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting })
    var second: Bool?
    Task {
      second = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { second != nil })
    #expect(second == false && first == nil)
    #expect(
      model.message == "Dilated is already preparing or quitting. If it stays open, try again.")
    await gate.open()
    await migration.value
    #expect(try await stallTolerantWait { first != nil })
    #expect(first == true)
  }

  @Test func closedLidOnIsRefusedWithoutWaiting() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let controller = ClosedLidController(
      transport: LocalClosedLidTransport(
        power: SessionPower(),
        environment: {
          ClosedLidEnvironment(powerSource: .ac, thermal: .nominal, lidClosed: false)
        },
        tickInterval: .seconds(3600)))
    let model = makeModel(
      directory, closedLid: controller, migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    model.start(duration: 120)
    try await model.setClosedLid(id: model.engine.holds[0].id, enabled: true)
    // The launch check is running too, and isn't waited for.
    let migration = Task { await model.helperMigration.run() }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false)
    #expect(model.message == "Closed-lid mode is on or changing. Turn it off, then try again.")
    await gate.open()
    await migration.value
  }

  @Test func anOpenPermissionChangeIsRefusedWithoutWaiting() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let migrationGate = HandGate()
    let promptGate = HandGate()
    let permission = ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { _ in nil }, readFile: { _ in nil }, probe: { false }, isAdmin: { true }),
        runner: HeldPrompt(gate: promptGate)))
    let model = makeModel(
      directory, permission: permission,
      migration: gatedMigration(directory, migrationGate))
    defer { model.shutdown() }
    let prompt = Task { await permission.restoreNormalSleep() }
    let migration = Task { await model.helperMigration.run() }
    #expect(
      try await stallTolerantWait { permission.busy && model.helperMigration.running })
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false)
    #expect(
      model.message
        == "A closed-lid permission change is still open. Finish or cancel it, then try again.")
    await promptGate.open()
    await migrationGate.open()
    _ = await prompt.value
    await migration.value
  }

  @Test func aPendingSleepRestoreIsWaitedFor() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = RestoringTransport()
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    try await controller.refresh()
    #expect(controller.restorationPending)
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting || ready != nil })
    #expect(ready == nil)
    transport.restoring = false
    try await controller.refresh()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == true)
  }

  @Test func aSleepRestoreAlreadyRunningIsWaitedFor() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let transport = RestoringTransport()
    transport.restoring = false
    transport.disableGate = gate
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    try await controller.refresh()
    let restore = Task { try? await controller.disable() }
    #expect(try await stallTolerantWait { controller.busy })
    #expect(!controller.hasLease && !controller.pendingEnable && !controller.restorationPending)
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting || ready != nil })
    #expect(ready == nil)
    await gate.open()
    await restore.value
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == true)
  }

  @Test func aSleepRestoreThatNeverFinishesIsRefusedWithItsReason() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let controller = ClosedLidController(
      transport: RestoringTransport(), expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    try await controller.refresh()
    #expect(
      !(await model.prepareForPackage(.update, app: app, waitingUpTo: .milliseconds(50))))
    #expect(
      model.message
        == "Dilated is still turning normal sleep back on. Try again in a moment. If this keeps happening, check the Closed lid page."
    )
    #expect(!model.isStopped)
  }

  @Test func closedLidTurnedOnDuringTheWaitIsRefused() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = RestoringTransport()
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    model.start(duration: 120)
    try await controller.refresh()
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(.update, app: app, waitingUpTo: .seconds(600))
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting })
    // Allowed, it could be turned off again by a restore the request is still retrying.
    let id = model.engine.holds[0].id
    await #expect {
      try await model.setClosedLid(id: id, enabled: true)
    } throws: {
      $0.localizedDescription == "Closed lid is already changing. Wait for it to finish."
    }
    #expect(!controller.hasLease && model.engine.holds[0].closedLid != true)
    transport.restoring = false
    try await controller.refresh()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == true)
  }

  /// A request that waits and is then refused mustn't have cost an armed trigger or the agents
  /// switch their closed lid.
  @Test(arguments: [false, true])
  func automaticClosedLidWaitsOutAPackageRequest(forAgents: Bool) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = RestoringTransport()
    transport.restoring = false
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, permission: readyPermissionModel(), closedLid: controller)
    defer { model.shutdown() }
    model.onClosedLidBatteryWarning = { true }
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "build")])
    rule.closedLid = true
    if forAgents {
      try await model.armClosedLidForAgents()
    } else {
      try model.saveTrigger(rule)
      try model.setTriggersEnabled(true)
      try await model.armClosedLidTrigger(id: rule.id)
    }
    transport.restoring = true
    try await controller.refresh()
    var gone = false
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        .update, app: app, waitingUpTo: .seconds(600), clientHasLeft: { gone })
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting })
    if forAgents {
      var request = ControlRequest(
        action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
      request.agentPhase = .working
      #expect(await model.control(request).ok)
    } else {
      var inputs = TriggerInputs()
      inputs.processesAvailable = true
      inputs.processNames = ["build"]
      model.reconcileTriggers(inputs)
    }
    #expect(model.engine.holds.count == 1)
    #expect(model.automaticLidTask == nil && !controller.hasLease)
    // No suspension between these, so the request is dropped with the restore already over.
    gone = true
    transport.restoring = false
    try await controller.refresh()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false)
    #expect(try await stallTolerantWait { model.engine.holds.first?.closedLid == true })
    #expect(forAgents ? model.closedLidFollowsAgents : model.armedClosedLidTriggers == [rule.id])
  }

  /// Closed lid that's only on for agents is turned off before the wait. A request that ends without
  /// preparing anything gives the switch back, unless something else turned it off meanwhile.
  @Test(arguments: AgentLidWait.allCases)
  func thePreparationGivesTheAgentsSwitchBackOnlyWhenNothingElseEndedIt(
    _ during: AgentLidWait
  ) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let restoreGate = HandGate()
    let promptGate = HandGate()
    let permission = ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { _ in ClosedLidFileInfo(isRegularFile: true, owner: 0, group: 0, mode: 0o440) },
          readFile: { _ in ClosedLidPermission.ruleContent }, probe: { true }, isAdmin: { true }),
        runner: HeldPrompt(gate: promptGate)))
    let transport = RestoringTransport()
    transport.restoring = false
    transport.disableGate = restoreGate
    if during == .restoreFailed { transport.phaseAfterDisable = .failed }
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, permission: permission, closedLid: controller)
    defer { model.shutdown() }
    model.onClosedLidBatteryWarning = { true }
    // Armed but not matching, so closed lid is still on only for agents.
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "build")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try model.setTriggersEnabled(true)
    try await model.armClosedLidTrigger(id: rule.id)
    try await model.armClosedLidForAgents()
    var request = ControlRequest(
      action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
    request.agentPhase = .working
    #expect(await model.control(request).ok)
    let lidIsOn = {
      model.engine.holds.first?.closedLid == true && controller.hasLease && !controller.busy
        && model.automaticLidTask == nil
    }
    #expect(try await stallTolerantWait { lidIsOn() })

    var gone = false
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        .update, app: app, restoringWithin: .seconds(600), clientHasLeft: { gone })
    }
    #expect(try await stallTolerantWait { transport.disables == 1 })
    #expect(!model.closedLidFollowsAgents)
    var prompt: Task<Void, Never>?
    switch during {
    case .clientLeaves, .restoreFailed: gone = true
    case .refused:
      prompt = Task { await permission.restoreNormalSleep() }
      #expect(try await stallTolerantWait { permission.busy })
    case .switchedOff:
      var asked = false
      Task {
        asked = true
        try? await model.disarmClosedLidForAgents()
      }
      #expect(try await stallTolerantWait { asked })
      gone = true
    case .stoppedAll:
      model.stopAll()
      gone = true
    case .nothing: break
    }
    await restoreGate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == (during == .nothing))
    let givenBack = during == .clientLeaves || during == .refused
    #expect(model.closedLidFollowsAgents == givenBack)
    if during != .restoreFailed {
      let armed = givenBack || during == .switchedOff
      #expect(model.armedClosedLidTriggers == (armed ? [rule.id] : []))
    }
    if during == .refused {
      #expect(
        model.message
          == "A closed-lid permission change is still open. Finish or cancel it, then try again.")
      await promptGate.open()
      await prompt?.value
      // Nothing re-queues when a prompt closes, so it comes back with the run's next renewal.
      var renewal = ControlRequest(action: .renew, id: model.engine.holds[0].id, duration: 600)
      renewal.agentPhase = .working
      #expect(await model.control(renewal).ok)
    }
    if givenBack { #expect(try await stallTolerantWait { lidIsOn() }) }
  }

  /// An update turns closed lid for agents off before it starts. One that can't go ahead leaves
  /// Dilated open, so the switch and the armed triggers stay as they were.
  @Test(arguments: AgentLidUpdate.allCases)
  func anUpdateThatStaysOpenGivesTheAgentsSwitchAndTriggersBack(
    _ outcome: AgentLidUpdate
  ) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let restoreGate = HandGate()
    let promptGate = HandGate()
    let deadlineGate = HandGate()
    let permission = ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { _ in ClosedLidFileInfo(isRegularFile: true, owner: 0, group: 0, mode: 0o440) },
          readFile: { _ in ClosedLidPermission.ruleContent }, probe: { true }, isAdmin: { true }),
        runner: HeldPrompt(gate: promptGate)))
    let transport = RestoringTransport()
    transport.restoring = false
    transport.disableGate = restoreGate
    if outcome == .serviceFailed { transport.phaseAfterDisable = .failed }
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, permission: permission, closedLid: controller)
    defer { model.shutdown() }
    model.sleepUntilRestoreDeadline = { _ in await deadlineGate.wait() }
    model.onClosedLidBatteryWarning = { true }
    // Armed but not matching, so closed lid is still on only for agents.
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "build")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try model.setTriggersEnabled(true)
    try await model.armClosedLidTrigger(id: rule.id)
    try await model.armClosedLidForAgents()
    var request = ControlRequest(
      action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
    request.agentPhase = .working
    #expect(await model.control(request).ok)
    let lidIsOn = {
      model.engine.holds.first?.closedLid == true && controller.hasLease && !controller.busy
        && model.automaticLidTask == nil
    }
    #expect(try await stallTolerantWait { lidIsOn() })

    var ready: Bool?
    Task { ready = await model.prepareToUpdate() }
    #expect(try await stallTolerantWait { transport.disables == 1 })
    #expect(!model.closedLidFollowsAgents)
    #expect(model.armedClosedLidTriggers == [rule.id])
    var prompt: Task<Void, Never>?
    switch outcome {
    case .timedOut: await deadlineGate.open()
    case .stoppedAll:
      model.stopAll()
      await deadlineGate.open()
    case .refused:
      prompt = Task { await permission.restoreNormalSleep() }
      #expect(try await stallTolerantWait { permission.busy })
      await restoreGate.open()
    case .serviceFailed, .prepared: await restoreGate.open()
    }
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == (outcome == .prepared))
    let givenBack = outcome == .timedOut || outcome == .refused
    #expect(model.closedLidFollowsAgents == givenBack)
    #expect(model.armedClosedLidTriggers == (givenBack ? [rule.id] : []))
    #expect(model.isStopped == (outcome == .prepared))
    await restoreGate.open()
    await deadlineGate.open()
    await promptGate.open()
    await prompt?.value
    if outcome == .refused {
      // Nothing re-queues when a prompt closes, so it comes back with the run's next renewal.
      var renewal = ControlRequest(action: .renew, id: model.engine.holds[0].id, duration: 600)
      renewal.agentPhase = .working
      #expect(await model.control(renewal).ok)
      #expect(try await stallTolerantWait { lidIsOn() })
    }
  }

  @Test(arguments: FailedPreparation.allCases)
  func aFailedPreparationGivesTheClosedLidArmingBack(_ failure: FailedPreparation) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let world = RuleWorld(outcome: .cancelled)
    let model = makeModel(
      directory, permission: world.model(), closedLid: idleController(),
      migration: failure == .clientLeaves ? gatedMigration(directory, gate) : nil)
    defer { model.shutdown() }
    let rule = try await armClosedLid(model)
    var removing = 0
    let ready: Bool?
    switch failure {
    case .removalStep:
      ready = await model.prepareForPackage(
        .uninstall, app: app,
        removeLoginItem: {
          #expect(model.armedClosedLidTriggers.isEmpty && !model.closedLidFollowsAgents)
          removing += 1
          throw InputError("login removal failed")
        }, removeCommandLine: {}, removeAgentHooks: {})
      #expect(removing == 1)
    case .cancelledRuleRemoval:
      ready = await model.prepareForPackage(
        .uninstall, app: app, removeLidPermission: true, removeLoginItem: {},
        removeCommandLine: {}, removeAgentHooks: {})
      #expect(world.scripts.count == 1)
    case .updateSave:
      try blockSaving(in: directory)
      ready = await model.prepareToUpdate()
    case .updateNowSave:
      try blockSaving(in: directory)
      ready = model.prepareToUpdateNow()
    case .clientLeaves:
      var gone = false
      var result: Bool?
      Task {
        result = await model.prepareForPackage(.update, app: app, clientHasLeft: { gone })
      }
      #expect(try await stallTolerantWait { model.helperMigration.running })
      #expect(model.armedClosedLidTriggers.isEmpty && !model.closedLidFollowsAgents)
      gone = true
      await gate.open()
      #expect(try await stallTolerantWait { result != nil })
      ready = result
    }
    #expect(ready == false && !model.isStopped)
    #expect(model.armedClosedLidTriggers == [rule.id])
    #expect(model.closedLidFollowsAgents)
  }

  @Test(arguments: [PackageIntent.update, .uninstall])
  func nothingIsGivenBackAfterAnUnconfirmedSleepRestore(intent: PackageIntent) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let restoreGate = HandGate()
    let transport = RestoringTransport()
    transport.restoring = false
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(
      directory, permission: readyPermissionModel(), closedLid: controller,
      migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    model.sleepUntilRestoreDeadline = { _ in }
    _ = try await armClosedLid(model)
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        intent, app: app, removeLoginItem: {}, removeCommandLine: {}, removeAgentHooks: {})
    }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    // Sleep turns out to need restoring, and the restore never answers.
    transport.restoring = true
    transport.disableGate = restoreGate
    try await controller.refresh()
    #expect(controller.restorationPending)
    await gate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false && !model.isStopped)
    #expect(model.armedClosedLidTriggers.isEmpty && !model.closedLidFollowsAgents)
    await restoreGate.open()
  }

  @Test func anUpdateWhoseSleepRestoreTimesOutGivesNothingBack() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let restoreGate = HandGate()
    let transport = RestoringTransport()
    transport.restoring = false
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, permission: readyPermissionModel(), closedLid: controller)
    defer { model.shutdown() }
    model.sleepUntilRestoreDeadline = { _ in }
    _ = try await armClosedLid(model)
    // Sleep reads as off with no session of ours, so only the marker asks for the restore.
    transport.restoring = true
    transport.sleepOwned = false
    transport.disableGate = restoreGate
    try await controller.refresh()
    try leaveMarker(in: directory)
    #expect(!controller.restorationPending && model.updateActivity == .idle)
    #expect(!(await model.prepareToUpdate()))
    #expect(!model.isStopped && transport.disables == 1)
    #expect(model.armedClosedLidTriggers.isEmpty && !model.closedLidFollowsAgents)
    await restoreGate.open()
  }

  @Test(arguments: [false, true])
  func aPreparationThatStopsBeforeItsRestoreGivesBackOnlyWhenNoneWasNeeded(
    restoreNeeded: Bool
  ) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    // The old helper's job stays loaded, which refuses the package before the restore.
    let migration = HelperMigration(
      service: FakeHelperRegistration(status: .notRegistered), stateDirectory: directory,
      jobState: {
        await gate.wait()
        return .loaded
      }, revertSleep: { true }, sleep: { _ in })
    let model = makeModel(
      directory, permission: readyPermissionModel(), closedLid: idleController(),
      migration: migration)
    defer { model.shutdown() }
    let rule = try await armClosedLid(model)
    var ready: Bool?
    Task { ready = await model.prepareForPackage(.update, app: app) }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    if restoreNeeded { try leaveMarker(in: directory) }
    await gate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false && !model.isStopped)
    #expect(model.armedClosedLidTriggers == (restoreNeeded ? [] : [rule.id]))
    #expect(model.closedLidFollowsAgents == !restoreNeeded)
  }

  @Test(arguments: PreparationInterruption.allCases)
  func whateverEndsArmingDuringAPreparationWins(
    _ interruption: PreparationInterruption
  ) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let world = RuleWorld(outcome: .succeeded)
    let model = makeModel(
      directory, permission: world.model(), closedLid: idleController(),
      migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    model.settings.stopOnScreenLock = true
    let rule = try await armClosedLid(model)
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        .uninstall, app: app, removeLidPermission: interruption == .permissionRemoved,
        removeLoginItem: { throw InputError("login removal failed") }, removeCommandLine: {},
        removeAgentHooks: {})
    }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    switch interruption {
    case .nothing, .permissionRemoved: break
    case .stoppedAll: model.stopAll()
    case .screenLock: model.handleSystemTransition(.screenLock)
    case .disarmedTrigger: try await model.disarmClosedLidTrigger(id: rule.id)
    case .editedRule:
      var edited = rule
      edited.name = "Edited"
      try model.saveTrigger(edited)
    case .disarmedAgents: try await model.disarmClosedLidForAgents()
    case .triggersOff: model.settings.triggersEnabled = false
    case .policyChange: model.settings.closedLidACOnly.toggle()
    }
    await gate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false && !model.isStopped)
    #expect(world.installed == (interruption != .permissionRemoved))
    let triggers: [PreparationInterruption] = [.nothing, .disarmedAgents]
    let agents: [PreparationInterruption] = [
      .nothing, .disarmedTrigger, .editedRule, .triggersOff,
    ]
    #expect(model.armedClosedLidTriggers == (triggers.contains(interruption) ? [rule.id] : []))
    #expect(model.closedLidFollowsAgents == agents.contains(interruption))
  }

  @Test func aFailedPreparationTurnsClosedLidBackOnForTheAgentsItTurnedOff() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = RestoringTransport()
    transport.restoring = false
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, permission: readyPermissionModel(), closedLid: controller)
    defer { model.shutdown() }
    let rule = try await armClosedLid(model)
    var request = ControlRequest(
      action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
    request.agentPhase = .working
    #expect(await model.control(request).ok)
    let lidIsOn = {
      model.engine.holds.first?.closedLid == true && controller.hasLease && !controller.busy
        && model.automaticLidTask == nil
    }
    #expect(try await stallTolerantWait { lidIsOn() })
    #expect(
      !(await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: { throw InputError("login removal failed") },
        removeCommandLine: {}, removeAgentHooks: {})))
    #expect(transport.disables == 1)
    #expect(model.closedLidFollowsAgents && model.armedClosedLidTriggers == [rule.id])
    #expect(try await stallTolerantWait { lidIsOn() })
    // Coming back by itself doesn't take away why the preparation failed.
    #expect(model.message?.contains("login removal failed") == true)
  }

  /// A Stop while the request waits for its first restore is final, even once automation resumes.
  @Test(arguments: PreparationRequest.allCases, [false, true])
  func aStopDuringTheFirstRestoreKeepsTheAgentsSwitchOff(
    _ request: PreparationRequest, afterStarting: Bool
  ) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let restoreGate = HandGate()
    let promptGate = HandGate()
    let deadlineGate = HandGate()
    let permission = ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { _ in ClosedLidFileInfo(isRegularFile: true, owner: 0, group: 0, mode: 0o440) },
          readFile: { _ in ClosedLidPermission.ruleContent }, probe: { true }, isAdmin: { true }),
        runner: HeldPrompt(gate: promptGate)))
    let transport = RestoringTransport()
    transport.restoring = false
    transport.disableGate = restoreGate
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, permission: permission, closedLid: controller)
    defer { model.shutdown() }
    model.sleepUntilRestoreDeadline = { _ in await deadlineGate.wait() }
    // Only the agents switch, so nothing else is armed for the Stop to take.
    try await turnOnForAnAgentRun(model, controller)

    var ready: Bool?
    Task {
      ready =
        switch request {
        case .update: await model.prepareToUpdate()
        case .package:
          await model.prepareForPackage(
            .uninstall, app: app, removeLoginItem: { throw InputError("login removal failed") },
            removeCommandLine: {}, removeAgentHooks: {}, restoringWithin: .seconds(600))
        }
    }
    #expect(try await stallTolerantWait { transport.disables == 1 })
    model.stopAll()
    model.resumeAutomation()
    var prompt: Task<Void, Never>?
    if !afterStarting {
      // An open permission prompt refuses the request before it prepares anything.
      prompt = Task { _ = await permission.restoreNormalSleep() }
      #expect(try await stallTolerantWait { permission.busy })
    } else if request == .update {
      try blockSaving(in: directory)
    }
    await restoreGate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false && !model.isStopped)
    #expect(!model.closedLidFollowsAgents)
    await promptGate.open()
    await prompt?.value
    try? FileManager.default.removeItem(at: StateStore(directory: directory).file)
    // A later run gets no closed lid either.
    var run = ControlRequest(
      action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
    run.agentPhase = .working
    #expect(await model.control(run).ok)
    await model.automaticLidTask?.value
    #expect(model.engine.holds.map(\.closedLid) == [nil])
    #expect(!controller.hasLease)
    await deadlineGate.open()
  }

  /// Once its restore is done, a request still waiting leaves the switch free to turn on again.
  @Test func theAgentsSwitchTurnedOnAgainByHandDuringTheWaitStaysOn() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let controller = idleController()
    let model = makeModel(
      directory, permission: readyPermissionModel(), closedLid: controller,
      migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    try await turnOnForAnAgentRun(model, controller)
    let migration = Task { await model.helperMigration.run() }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: { throw InputError("login removal failed") },
        removeCommandLine: {}, removeAgentHooks: {}, waitingUpTo: .seconds(600))
    }
    #expect(
      try await stallTolerantWait {
        model.packageRequestWaiting && !controller.hasLease && !controller.busy
      })
    try await model.armClosedLidForAgents()
    await gate.open()
    await migration.value
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false && model.closedLidFollowsAgents)
  }

  @Test func aPackageRequestThatGivesUpLetsClosedLidWaitForMigration() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let started = HandGate()
    let controller = idleController()
    let model = makeModel(
      directory, permission: readyPermissionModel(), closedLid: controller,
      migration: gatedMigration(directory, gate, started: started))
    defer { model.shutdown() }
    try await turnOnForAnAgentRun(model, controller)
    let migration = Task { await model.helperMigration.run() }
    await started.wait()

    #expect(!(await model.prepareForPackage(.update, app: app, waitingUpTo: .zero)))
    #expect(model.helperMigration.running && !model.packageRequestWaiting)
    #expect(model.closedLidFollowsAgents)
    let refusal = model.message
    await model.automaticLidTask?.value
    #expect(model.closedLidFollowsAgents)
    #expect(!controller.hasLease && model.engine.holds.first?.closedLid != true)
    #expect(model.message == refusal)

    await gate.open()
    await migration.value
    await model.automaticLidTask?.value
    #expect(model.closedLidFollowsAgents)
    #expect(controller.hasLease && model.engine.holds.first?.closedLid == true)
  }

  @Test func stoppingThenResumingAfterARefusedPackageRequestKeepsClosedLidOff() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let started = HandGate()
    let controller = idleController()
    let model = makeModel(
      directory, permission: readyPermissionModel(), closedLid: controller,
      migration: gatedMigration(directory, gate, started: started))
    defer { model.shutdown() }
    try await turnOnForAnAgentRun(model, controller)
    let migration = Task { await model.helperMigration.run() }
    await started.wait()

    #expect(!(await model.prepareForPackage(.update, app: app, waitingUpTo: .zero)))
    #expect(model.helperMigration.running && !model.packageRequestWaiting)
    #expect(model.closedLidFollowsAgents && !controller.hasLease)
    model.stopAll()
    #expect(model.engine.automationPaused)
    model.resumeAutomation()
    #expect(!model.engine.automationPaused && !model.closedLidFollowsAgents)

    var run = ControlRequest(
      action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
    run.agentPhase = .working
    #expect(await model.control(run).ok)

    await gate.open()
    await migration.value
    await model.automaticLidTask?.value
    #expect(!model.closedLidFollowsAgents)
    #expect(!controller.hasLease && model.engine.holds.map(\.closedLid) == [nil])
  }

  /// An update refused while a package request waits mustn't give back what that request turned off.
  @Test func aRefusedUpdateLeavesAWaitingRequestsAgentsSwitchAlone() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let restoreGate = HandGate()
    let transport = RestoringTransport()
    transport.restoring = false
    transport.disableGate = restoreGate
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, permission: readyPermissionModel(), closedLid: controller)
    defer { model.shutdown() }
    try await turnOnForAnAgentRun(model, controller)
    var gone = false
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        .update, app: app, restoringWithin: .seconds(600), clientHasLeft: { gone })
    }
    #expect(try await stallTolerantWait { transport.disables == 1 })
    #expect(!(await model.prepareToUpdate()))
    #expect(!model.closedLidFollowsAgents)
    gone = true
    await restoreGate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(model.closedLidFollowsAgents)
  }

  @Test func anUpdateBeingInstalledIsRefusedWithItsReason() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let updater = AppUpdater(driver: nil, activity: { .idle })
    let model = makeModel(directory, updater: updater)
    defer { model.shutdown() }
    updater.updateWillRelaunch()
    #expect(!(await model.prepareForPackage(.update, app: app)))
    #expect(model.message == "Dilated is installing an update. Try again after it reopens.")
  }

  @Test func anUpdateWaitingForTheAppToQuitIsRefusedUntilItsCycleFinishes() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let updater = AppUpdater(driver: nil, activity: { .idle })
    let model = makeModel(directory, updater: updater)
    defer { model.shutdown() }
    updater.updateWillRelaunch()
    updater.relaunchRefused()
    #expect(!(await model.prepareForPackage(.update, app: app)))
    #expect(model.message == "Dilated is installing an update. Try again after it reopens.")
    updater.updateFinished(error: nil)
    #expect(await model.prepareForPackage(.update, app: app))
  }

  @Test func aClientThatLeavesDuringTheWaitPreparesNothing() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let model = makeModel(directory, migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    model.start(duration: 120)
    let migration = Task { await model.helperMigration.run() }
    #expect(try await stallTolerantWait { model.helperMigration.running })
    let message = model.message
    var gone = false
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        .update, app: app, waitingUpTo: .seconds(600), clientHasLeft: { gone })
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting })
    gone = true
    // The launch check is still running, so only the client leaving can have ended the wait.
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false)
    #expect(!model.packageRequestWaiting && !model.isStopped)
    #expect(model.message == message)
    #expect(model.engine.holds.count == 1)
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
    await gate.open()
    await migration.value
    #expect(await model.prepareForPackage(.update, app: app))
  }

  @Test func aClientGoneAsTheBlockerClearsPreparesNothing() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = RestoringTransport()
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    try await controller.refresh()
    let message = model.message
    var gone = false
    var ready: Bool?
    // Through `control`, which reads what the socket server set for this request.
    Task {
      await LocalSocketServer.$clientHasLeft.withValue({ MainActor.assumeIsolated { gone } }) {
        ready = await model.control(.init(action: .prepareUpdate)).ok
      }
    }
    #expect(try await stallTolerantWait { model.packageRequestWaiting })
    // No suspension between these, so the request sees both changes at once.
    gone = true
    transport.restoring = false
    try await controller.refresh()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false)
    #expect(model.message == message)
    #expect(!model.isStopped && !model.packageRequestWaiting)
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
  }

  /// Ctrl-C while the preparation waits on the launch migration it runs itself.
  @Test(arguments: [PackageIntent.update, .uninstall])
  func aClientLeavingDuringTheMigrationChangesNothing(intent: PackageIntent) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let model = makeModel(directory, migration: gatedMigration(directory, gate))
    defer { model.shutdown() }
    model.start(duration: 120)
    let message = model.message
    var removed = false
    var gone = false
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        intent, app: app, removeLoginItem: { removed = true },
        removeCommandLine: { removed = true }, removeAgentHooks: { removed = true },
        clientHasLeft: { gone })
    }
    // Nothing blocks, so it's preparing and held at the migration it runs itself.
    #expect(try await stallTolerantWait { model.helperMigration.running })
    gone = true
    await gate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false && !removed)
    try expectNothingPrepared(model, directory, message: message)
  }

  @Test(arguments: [PackageIntent.update, .uninstall])
  func aClientLeavingDuringTheSleepRestoreChangesNothing(intent: PackageIntent) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let transport = RestoringTransport()
    transport.disableGate = gate
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    model.start(duration: 120)
    let message = model.message
    try leaveMarker(in: directory)
    var removed = false
    var gone = false
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        intent, app: app, removeLoginItem: { removed = true },
        removeCommandLine: { removed = true }, removeAgentHooks: { removed = true },
        restoringWithin: .seconds(600), clientHasLeft: { gone })
    }
    #expect(try await stallTolerantWait { transport.disables == 1 })
    gone = true
    // The restore succeeds, so only the client having gone can stop the preparation.
    transport.restoring = false
    await gate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false && !removed)
    try expectNothingPrepared(model, directory, message: message)
  }

  private func expectNothingPrepared(_ model: AppModel, _ directory: URL, message: String?) throws {
    #expect(model.message == message)
    #expect(!model.isStopped && !model.packageRequestWaiting)
    #expect(model.engine.holds.count == 1)
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
    // Still taking work.
    model.start(duration: 60)
    #expect(model.engine.holds.count == 2)
  }

  @Test func aClientLeavingOnceRemovalStartedDoesNotStopIt() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = makeModel(directory)
    defer { model.shutdown() }
    var gone = false
    #expect(
      await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: { gone = true }, removeCommandLine: {},
        removeAgentHooks: {}, clientHasLeft: { gone }))
    #expect(gone && model.isStopped)
    #expect(
      (try? PackageHandoffStore(directory: directory).requirePrepared(app: app))?.intent
        == .uninstall)
  }

  @Test func aBusyRestoreServiceIsAskedAgain() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = RestoringTransport()
    transport.restoring = false
    transport.busyAnswers = 1
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    // A crash's marker, before the service has reported anything.
    try leaveMarker(in: directory)
    #expect(
      await model.prepareForPackage(.update, app: app, restoringWithin: .seconds(600)))
    #expect(transport.disables == 2)
  }

  @Test func aNormalReadingFromAServiceStillWorkingIsNotTrusted() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = RestoringTransport()
    transport.restoring = false
    transport.phase = .disabling
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    try leaveMarker(in: directory)
    try await controller.refresh()
    #expect(!controller.restorationPending && !controller.busy)
    #expect(await model.prepareForPackage(.update, app: app))
    #expect(transport.disables == 1)
  }

  /// A leftover marker with a sudo rule that no longer works, after sleep came back another way.
  @Test func aNormalReadingAfterAFailedRestoreIsTrusted() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = RestoringTransport()
    transport.restoring = false
    transport.phase = .failed
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    try leaveMarker(in: directory)
    try await controller.refresh()
    #expect(await model.prepareForPackage(.update, app: app))
    #expect(transport.disables == 0)
  }

  /// Sleep now during an enable leaves the marker behind the last normal reading. Once the marker is
  /// gone, sleep is back and quitting doesn't wait for the Mac to sleep.
  @Test(arguments: [true, false])
  func quittingDuringSleepNowRestoresOnlyWhileTheMarkerIsThere(marker: Bool) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let transport = RestoringTransport()
    transport.restoring = false
    transport.sleepGate = gate
    transport.busyAnswers = 1
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    try await controller.refresh()
    if marker { try leaveMarker(in: directory) }
    let sleeping = Task { try? await controller.sleepNow() }
    #expect(try await stallTolerantWait { controller.busy })
    #expect(await model.prepareToQuit(deadline: .seconds(600)))
    #expect(transport.disables == (marker ? 2 : 0))
    await gate.open()
    await sleeping.value
  }

  @Test func aRestoreThatDoesNotAnswerInTimeRemovesNothing() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let transport = RestoringTransport()
    transport.disableGate = gate
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    model.sleepUntilRestoreDeadline = { _ in }
    try leaveMarker(in: directory)
    var removed = false
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        .uninstall, app: app, removeLoginItem: { removed = true },
        removeCommandLine: { removed = true }, removeAgentHooks: { removed = true })
    }
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false)
    #expect(!removed && !model.isStopped)
    #expect(
      model.message
        == "Couldn't prepare the package. Dilated is staying open: Closed lid didn't respond in time. It will time out on its own."
    )
    #expect(throws: (any Error).self) {
      try PackageHandoffStore(directory: directory).requirePrepared(app: app)
    }
    await gate.open()
  }

  private var app: URL { URL(fileURLWithPath: "/Applications/Dilated.app") }
  /// The agents switch on, with one run holding closed lid.
  private func turnOnForAnAgentRun(_ model: AppModel, _ controller: ClosedLidController)
    async throws
  {
    model.onClosedLidBatteryWarning = { true }
    try await model.armClosedLidForAgents()
    var request = ControlRequest(
      action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
    request.agentPhase = .working
    #expect(await model.control(request).ok)
    await model.automaticLidTask?.value
    try #require(model.engine.holds.first?.closedLid == true && controller.hasLease)
  }
  private func idleController() -> ClosedLidController {
    let transport = RestoringTransport()
    transport.restoring = false
    return ClosedLidController(transport: transport, expectedBuild: { "test" })
  }
  /// One trigger and the agents switch set to turn closed lid on, with nothing running.
  private func armClosedLid(_ model: AppModel) async throws -> TriggerRule {
    model.onClosedLidBatteryWarning = { true }
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "build")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try model.setTriggersEnabled(true)
    try await model.armClosedLidTrigger(id: rule.id)
    try await model.armClosedLidForAgents()
    return rule
  }
  /// A folder where the holds file goes, so the next save fails.
  private func blockSaving(in directory: URL) throws {
    let file = StateStore(directory: directory).file
    try? FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
  }
  private func scratch() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }
  private func leaveMarker(in directory: URL) throws {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data().write(to: ClosedLidMarkerStore(directory: directory).file)
  }
  /// A launch migration that stays running until the test opens `gate`.
  private func gatedMigration(_ directory: URL, _ gate: HandGate, started: HandGate? = nil)
    -> HelperMigration
  {
    HelperMigration(
      service: FakeHelperRegistration(status: .notRegistered), stateDirectory: directory,
      jobState: {
        await started?.open()
        await gate.wait()
        return .absent
      }, revertSleep: { true })
  }
  private func makeModel(
    _ directory: URL, permission: ClosedLidPermissionModel? = nil,
    closedLid: ClosedLidController? = nil, migration: HelperMigration? = nil,
    updater: AppUpdater? = nil
  ) -> AppModel {
    AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: closedLid ?? inertClosedLid(),
      helperMigration: migration ?? inertMigration(directory),
      closedLidPermission: permission, updater: updater,
      // Never reach the developer's real ~/.claude and ~/.codex settings from a test.
      agentHooksRemover: {})
  }
}

/// Holds its callers until the test opens it.
private actor HandGate {
  private var opened = false
  private var waiters: [CheckedContinuation<Void, Never>] = []
  func wait() async {
    guard !opened else { return }
    await withCheckedContinuation { waiters.append($0) }
  }
  func open() {
    opened = true
    for waiter in waiters { waiter.resume() }
    waiters = []
  }
}

/// An admin prompt left open until the test answers it.
private struct HeldPrompt: PrivilegedScriptRunning {
  let gate: HandGate
  func run(script: String) async -> PrivilegedScriptOutcome {
    await gate.wait()
    return .cancelled
  }
}

extension PackagePreparationTests {
  /// A preparation waiting at the password dialog can still be cancelled, so running work carries on.
  @Test func renewAndReleaseByIDStillWorkWhileUninstallWaitsAtThePasswordDialog() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let permission = ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { _ in ClosedLidFileInfo(isRegularFile: true, owner: 0, group: 0, mode: 0o440) },
          readFile: { _ in ClosedLidPermission.ruleContent }, probe: { true }, isAdmin: { true }),
        runner: HeldPrompt(gate: gate)))
    let model = makeModel(directory, permission: permission)
    defer { model.shutdown() }
    var lease = ControlRequest(action: .lease, label: "Agent claude", duration: 60)
    lease.agentPhase = .working
    let run = try #require(await model.control(lease).id)
    let other = try #require(await model.control(lease).id)
    let expiry = try #require(model.engine.holds.first { $0.id == run }?.expiry)
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        .uninstall, app: app, removeLidPermission: true, removeLoginItem: {},
        removeCommandLine: {}, removeAgentHooks: {})
    }
    #expect(try await stallTolerantWait { permission.busy })
    var renew = ControlRequest(action: .renew, id: run, duration: 600)
    renew.agentPhase = .working
    #expect(await model.control(renew).ok)
    #expect(try #require(model.engine.holds.first { $0.id == run }?.expiry) > expiry)
    var finish = ControlRequest(action: .release, id: other)
    finish.agentPhase = .finished
    #expect(await model.control(finish).ok)
    #expect(model.engine.holds.map(\.id) == [run])
    for request in [
      lease, .init(action: .start, duration: 60),
      .init(action: .release, label: "Agent claude"), .init(action: .stopAll),
    ] {
      #expect(await model.control(request).code == "unavailable")
    }
    await gate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == false && model.engine.holds.map(\.id) == [run])
    model.shutdown()
    #expect(await model.control(renew).code == "unavailable")
    #expect(await model.control(.init(action: .release, id: run)).code == "unavailable")
  }

  @Test(arguments: [PackageIntent.update, .uninstall])
  func aReleaseDuringPreparationIsInTheSavedState(intent: PackageIntent) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let gate = HandGate()
    let transport = RestoringTransport()
    transport.disableGate = gate
    let controller = ClosedLidController(transport: transport, expectedBuild: { "test" })
    let model = makeModel(directory, closedLid: controller)
    defer { model.shutdown() }
    model.start(duration: 120)
    let timer = try #require(model.engine.holds.first?.id)
    try leaveMarker(in: directory)
    var ready: Bool?
    Task {
      ready = await model.prepareForPackage(
        intent, app: app, removeLoginItem: {}, removeCommandLine: {}, removeAgentHooks: {},
        restoringWithin: .seconds(600))
    }
    #expect(try await stallTolerantWait { transport.disables == 1 })
    // A restore is pending, which a release at any other time would ask for itself.
    try await controller.refresh()
    #expect(controller.restorationPending)
    var released: Bool?
    Task { released = await model.control(.init(action: .release, id: timer)).ok }
    _ = try await stallTolerantWait { released != nil || transport.disables > 1 }
    // The preparation's restore is the only one asked for.
    #expect(released == true && transport.disables == 1)
    transport.restoring = false
    await gate.open()
    #expect(try await stallTolerantWait { ready != nil })
    #expect(ready == true)
    let saved = try StateStore(directory: directory).load()
    #expect(saved.holds.isEmpty && saved.released.map(\.id) == [timer])
  }
}

/// A closed-lid service that reports sleep of ours as still off while `restoring`.
@MainActor private final class RestoringTransport: HelperTransporting {
  var onDisconnect: (() -> Void)?
  var restoring = true
  var disableGate: HandGate?
  var sleepGate: HandGate?
  /// How many disables are answered "busy", with sleep still off, before one is carried out.
  var busyAnswers = 0
  private(set) var disables = 0
  /// Reported in place of on or off until a disable is carried out.
  var phase: HelperPhase?
  /// Reported once a disable is carried out.
  var phaseAfterDisable: HelperPhase?
  /// False when a reading that isn't normal isn't ours to restore.
  var sleepOwned: Bool?
  private var lease: UUID?
  private let generation = UUID()
  func send(_ request: HelperRequest) async throws -> HelperReply {
    if request.action == .enable { lease = UUID() }
    if request.action == .sleep { await sleepGate?.wait() }
    var busy = false
    if request.action == .disable {
      disables += 1
      busy = busyAnswers > 0
      if busy {
        busyAnswers -= 1
        // Only a service mid-operation answers busy, and it goes on reporting that.
        phase = .disabling
      } else {
        await disableGate?.wait()
        lease = nil
        phase = phaseAfterDisable
      }
    }
    let disabled = busy || restoring || lease != nil
    var state = HelperState(
      protocolVersion: HelperIdentity.protocolVersion, buildIdentity: "test",
      generation: generation, ready: true, phase: phase ?? (lease == nil ? .off : .on),
      enabled: lease != nil, leaseID: lease,
      readback: ClosedLidReadback(effectiveDisabled: disabled, storedDisabled: disabled),
      environment: .init(powerSource: .ac, thermal: .nominal, lidClosed: false))
    state.sleepOwned = sleepOwned
    return HelperReply(ok: !busy, code: busy ? "busy" : nil, state: state)
  }
  func invalidate() {}
}

private actor SessionPower: ClosedLidPowerControlling {
  private(set) var disabled = false
  func setSleepDisabled(_ value: Bool) async throws -> ClosedLidReadback {
    disabled = value
    return ClosedLidReadback(effectiveDisabled: value, storedDisabled: value)
  }
  func readback() async -> ClosedLidReadback {
    ClosedLidReadback(effectiveDisabled: disabled, storedDisabled: disabled)
  }
  func sleep() async throws {}
}

/// A sudo rule that is installed until the (fake) admin prompt removes it.
private final class RuleWorld: @unchecked Sendable {
  private let lock = NSLock()
  private var present = true
  private var ran: [String] = []
  private let outcome: PrivilegedScriptOutcome
  init(outcome: PrivilegedScriptOutcome) { self.outcome = outcome }
  var installed: Bool { lock.withLock { present } }
  var scripts: [String] { lock.withLock { ran } }

  private struct Runner: PrivilegedScriptRunning {
    let world: RuleWorld
    func run(script: String) async -> PrivilegedScriptOutcome {
      world.lock.withLock {
        world.ran.append(script)
        if world.outcome == .succeeded { world.present = false }
      }
      return world.outcome
    }
  }

  @MainActor func model() -> ClosedLidPermissionModel {
    ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { [self] _ in
            installed
              ? ClosedLidFileInfo(isRegularFile: true, owner: 0, group: 0, mode: 0o440) : nil
          },
          readFile: { [self] _ in installed ? ClosedLidPermission.ruleContent : nil },
          probe: { [self] in installed }, isAdmin: { true }),
        runner: Runner(world: self)))
  }
}
