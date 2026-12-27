import AppKit
import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// Everything that has to turn closed lid off at once, without sitting out a wait.
enum AgentLidStop: String, CaseIterable, Sendable {
  case stopAll, disarm, sleepNow, userSwitchPause, quit, update, package, policyChange, heat
  case battery, lowPower, limitHeat
}

/// Ways an agent's hold ends that aren't the run finishing.
enum AgentHoldEnd: String, CaseIterable, Sendable {
  case stop, expiry, plainRelease, waitRelease
}

@MainActor struct AgentClosedLidTests {
  @Test func aRunThatBeginsAfterTurningItOnGetsClosedLid() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    #expect(fixture.model.closedLidFollowsAgents && !fixture.model.closedLid.active)
    #expect(fixture.transport.enables == 0)
    let run = try await fixture.begin()
    #expect(fixture.lid(run) && fixture.model.closedLid.active && fixture.power.disabled)
  }

  @Test func turningItOnWithARunActiveCoversThatRun() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let run = try await fixture.begin()
    #expect(!fixture.lid(run))
    try await fixture.model.armClosedLidForAgents()
    #expect(fixture.lid(run) && fixture.power.disabled)
  }

  @Test func aRunGetsNothingWhileItIsOff() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let run = try await fixture.begin()
    #expect(!fixture.lid(run) && !fixture.power.disabled && fixture.transport.actions.isEmpty)
  }

  @Test(arguments: [false, true])
  func theLastRunToFinishLeavesClosedLidOnForAMinute(lidClosed: Bool) async throws {
    let fixture = await AgentLidFixture(lidClosed: lidClosed)
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    let first = try await fixture.begin("first")
    let second = try await fixture.begin("second")
    #expect(fixture.lid(first) && fixture.lid(second))
    await fixture.finish(first)
    fixture.clock += 600
    fixture.model.tick()
    await fixture.drain()
    #expect(fixture.lid(second) && fixture.power.disabled)
    await fixture.finish(second)
    #expect(fixture.model.engine.holds.isEmpty && fixture.model.closedLid.hasLease)
    fixture.clock += 59
    fixture.model.tick()
    await fixture.drain()
    #expect(fixture.model.closedLid.hasLease && fixture.power.disabled)
    #expect(fixture.power.sleeps == 0 && !fixture.transport.actions.contains(.disable))
    fixture.clock += 1
    fixture.model.tick()
    try await fixture.waitForOff()
    #expect(fixture.power.sleeps == (lidClosed ? 1 : 0))
    #expect(fixture.model.closedLidFollowsAgents && fixture.model.timer == nil)
  }

  @Test func aNewTurnDuringTheMinuteKeepsTheSameLease() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin("first"))
    fixture.clock += 30
    let next = try await fixture.begin("second")
    #expect(fixture.lid(next) && fixture.transport.enables == 1)
    #expect(!fixture.transport.actions.contains(.disable))
    fixture.clock += 3600
    fixture.model.tick()
    await fixture.drain()
    #expect(fixture.lid(next) && fixture.power.disabled)
  }

  @Test func theTickKeepsRunningWithNoHoldsWhileWaitingForAnotherTurn() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    let run = try await fixture.begin()
    await fixture.finish(run)
    #expect(fixture.model.engine.holds.isEmpty)
    #expect(fixture.model.timer?.isValid == true && fixture.model.scheduledTickInterval == 1)
    #expect(fixture.model.nextTickInterval() == 1)
    // App Nap could otherwise delay the timer, and with it the sleep.
    #expect(fixture.model.agentLidGraceActivity != nil)
    fixture.clock += 60
    fixture.model.tick()
    try await fixture.waitForOff()
    #expect(fixture.model.agentLidGraceActivity == nil)
  }

  @Test(arguments: AgentLidStop.allCases, [false, true])
  func closedLidGoesOffAtOnce(_ stop: AgentLidStop, waiting: Bool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.stopOnUserSwitch = true
    if stop == .battery { model.settings.batteryFloor = 50 }
    if stop == .limitHeat { model.settings.heatStop = true }
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    if waiting { await fixture.finish(run) }
    #expect(model.closedLid.hasLease && fixture.power.disabled)
    switch stop {
    case .stopAll: model.stopAll()
    case .disarm: try await model.disarmClosedLidForAgents()
    case .sleepNow: await model.sleepNow()
    case .userSwitchPause: model.handleSystemTransition(.userSwitch)
    case .quit: #expect(await model.prepareToQuit(deadline: .seconds(60)))
    case .update:
      #expect(model.prepareToUpdateNow() == nil)
      #expect(await model.prepareToUpdate(deadline: .seconds(60)))
    case .package:
      #expect(
        await model.prepareForPackage(
          .update, app: URL(fileURLWithPath: "/Applications/Dilated.app"),
          waitingUpTo: .seconds(60), restoringWithin: .seconds(60)))
    case .policyChange: model.settings.closedLidACOnly = true
    case .heat:
      fixture.inputs.overheat()
      await fixture.service.tick()
      try? await model.closedLid.refresh()
    case .battery:
      fixture.appPower = .init(onBattery: true, batteryPercent: 40)
      model.refreshPower()
    case .lowPower:
      fixture.appPower = .init(lowPowerMode: true)
      model.refreshPower()
    case .limitHeat:
      fixture.appPower = .init(thermal: .serious)
      model.refreshPower()
    }
    try await fixture.waitForOff()
    #expect(!model.closedLidFollowsAgents)
    #expect(!model.engine.desiredState.closedLid)
  }

  @Test(arguments: AgentHoldEnd.allCases)
  func aHoldThatDoesNotFinishGetsNoExtraMinute(_ end: AgentHoldEnd) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    if end == .waitRelease { model.settings.agentWaitMinutes = 5 }
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    switch end {
    case .stop: model.stop(id: run)
    case .expiry:
      await fixture.renew(run, .working, duration: 1e-9)
      model.tick()
    case .plainRelease: #expect(await model.control(.init(action: .release, id: run)).ok)
    case .waitRelease:
      await fixture.renew(run, .waiting)
      fixture.clock += 300
      model.tick()
    }
    #expect(model.engine.holds.isEmpty)
    try await fixture.waitForOff()
    #expect(model.closedLidFollowsAgents)
  }

  @Test func aRunWaitingHalfAnHourGivesUpClosedLidUntilItWorksAgain() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    await fixture.renew(run, .waiting)
    fixture.clock += TimeInterval(AppModel.agentLidWaitMinutes * 60 - 1)
    model.tick()
    // Another report of the same wait doesn't start it over.
    await fixture.renew(run, .waiting)
    await fixture.drain()
    #expect(fixture.lid(run) && fixture.power.disabled)
    fixture.clock += 1
    model.tick()
    try await fixture.waitForOff()
    #expect(model.engine.holds.map(\.id) == [run] && model.closedLidFollowsAgents)
    await fixture.renew(run, .working)
    try await fixture.settle()
    #expect(fixture.lid(run) && fixture.power.disabled)
  }

  @Test func turningItOnSkipsARunThatHasWaitedTooLong() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let run = try await fixture.begin()
    await fixture.renew(run, .waiting)
    fixture.clock += TimeInterval(AppModel.agentLidWaitMinutes * 60)
    try await fixture.model.armClosedLidForAgents()
    try await fixture.settle()
    #expect(!fixture.lid(run) && !fixture.power.disabled)
  }

  @Test func turningItOffLeavesClosedLidThatWasTurnedOnFromTheMenu() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: manual, enabled: true)
    let own = try await fixture.begin("own")
    try await model.setClosedLid(id: own, enabled: true)
    try await model.armClosedLidForAgents()
    let given = try await fixture.begin("given")
    #expect(fixture.lid(given))
    try await model.disarmClosedLidForAgents()
    #expect(!fixture.lid(given) && fixture.lid(manual) && fixture.lid(own))
    #expect(fixture.power.disabled && !model.closedLidFollowsAgents)
  }

  /// Also for a run that had closed lid from the menu already, which the switch would otherwise
  /// turn straight back on.
  @Test(arguments: [false, true])
  func turningClosedLidOffForARunTurnsTheSwitchOff(fromMenuFirst: Bool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    let first = try await fixture.begin("first")
    if fromMenuFirst { try await model.setClosedLid(id: first, enabled: true) }
    try await model.armClosedLidForAgents()
    let second = try await fixture.begin("second")
    #expect(fixture.lid(first) && fixture.lid(second))
    try await model.setClosedLid(id: first, enabled: false)
    try await fixture.waitForOff()
    #expect(!model.closedLidFollowsAgents && !fixture.lid(second))
    #expect(model.engine.holds.count == 2)
  }

  @Test func turningClosedLidOffForAnotherHoldEndsTheExtraMinute() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: manual, enabled: false)
    try await fixture.waitForOff()
    #expect(model.closedLidFollowsAgents)
  }

  @Test func anotherHoldEndingDuringTheMinuteDoesNotStretchIt() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first?.id)
    fixture.clock += 30
    try await model.setClosedLid(id: manual, enabled: true)
    model.stop(id: manual)
    try await fixture.waitForOff()
  }

  @Test func aLaterRunThatIsStoppedDoesNotInheritTheMinute() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin("first"))
    let next = try await fixture.begin("second")
    model.stop(id: next)
    try await fixture.waitForOff()
  }

  @Test func theClockGoingBackEndsTheMinute() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    fixture.clock -= 1
    fixture.model.tick()
    try await fixture.waitForOff()
  }

  @Test func synchronizingDuringTheMinuteNeitherFailsNorEndsIt() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    try await model.closedLid.refresh()
    try await model.synchronizeClosedLid()
    #expect(model.closedLid.hasLease && fixture.power.disabled)
    #expect(!fixture.transport.actions.contains(.disable))
  }

  @Test func whenHoldsFinishWaitsForTheExtraMinute() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    try model.leaveWhenIdle(.sleep)
    await fixture.finish(run)
    model.tick()
    fixture.clock += 10
    model.tick()
    await fixture.drain()
    #expect(model.engine.leavingPending && fixture.sleepRequests == 0)
    #expect(model.closedLid.hasLease)
    fixture.clock += 50
    model.tick()
    _ = try await stallTolerantWait { fixture.sleepRequests == 1 }
    #expect(fixture.sleepRequests == 1 && !fixture.power.disabled)
  }

  @Test func resettingSettingsDuringTheMinuteEndsIt() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    try await model.resetAllSettings()
    try await fixture.waitForOff()
  }

  @Test func turningTriggersOffLeavesItOn() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    try model.setTriggersEnabled(false)
    try await fixture.settle()
    #expect(model.closedLidFollowsAgents && fixture.lid(run) && fixture.power.disabled)
    try await model.disarmClosedLidForAgents()
    // Nor do triggers being off stop it being turned on.
    try await model.armClosedLidForAgents()
    try await fixture.settle()
    #expect(model.closedLidFollowsAgents && fixture.lid(run))
  }

  @Test func itIsOffAfterDilatedIsOpenedAgain() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    _ = try await fixture.begin()
    fixture.model.shutdown()
    #expect(!fixture.model.closedLidFollowsAgents)
    fixture.model = fixture.makeModel()
    #expect(!fixture.model.closedLidFollowsAgents)
    let enables = fixture.transport.enables
    let run = try await fixture.begin("again")
    #expect(!fixture.lid(run) && fixture.transport.enables == enables)
  }

  @Test func aFailedEnableTurnsItOffAndKeepsTheHold() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    fixture.transport.failEnable = true
    let run = try await fixture.begin()
    #expect(!model.closedLidFollowsAgents && !fixture.lid(run) && !fixture.power.disabled)
    #expect(model.engine.holds.map(\.id) == [run])
    #expect(model.message?.hasPrefix("Closed lid turned off for agents:") == true)
  }

  @Test func onlyHookRunsGetClosedLid() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    model.start(duration: 3600)
    let response = await model.control(.init(action: .lease, label: "build", duration: 600))
    #expect(response.ok)
    try await fixture.settle()
    #expect(!model.engine.desiredState.closedLid && fixture.transport.enables == 0)
  }

  @Test func turningItOffWhileClosedLidIsComingOnLeavesItOff() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    fixture.transport.delayEnableReply = true
    let run = await fixture.start("first")
    await fixture.transport.waitForEnableReply()
    try await model.disarmClosedLidForAgents()
    fixture.transport.releaseReply()
    try await fixture.settle()
    #expect(!fixture.lid(run) && !model.closedLidFollowsAgents)
    try await fixture.waitForOff()
  }

  @Test func aRunThatFinishesWhileClosedLidIsComingOnGetsNoExtraMinute() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    fixture.transport.delayEnableReply = true
    let run = await fixture.start("first")
    await fixture.transport.waitForEnableReply()
    await fixture.finish(run)
    fixture.transport.releaseReply()
    try await fixture.settle()
    try await fixture.waitForOff()
    #expect(model.closedLidFollowsAgents)
  }

  @Test func theMenuItemTurnsItOnAndOff() async throws {
    _ = NSApplication.shared
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    func item() -> NSMenuItem? {
      AwakeMenu.make(model: model, openSettings: {}).item(withTitle: "Agent activity")?.submenu?
        .item(withTitle: "Work with lid closed while agents work")
    }
    #expect(item() == nil)
    let run = try await fixture.begin()
    let off = try #require(item())
    #expect(off.state == .off && off.isEnabled)
    NSApp.sendAction(try #require(off.action), to: off.target, from: off)
    _ = try await stallTolerantWait { model.closedLidFollowsAgents && fixture.lid(run) }
    #expect(item()?.state == .on)
    await fixture.finish(run)
    let on = try #require(item())
    NSApp.sendAction(try #require(on.action), to: on.target, from: on)
    try await fixture.waitForOff()
    #expect(!model.closedLidFollowsAgents)
    model.stopAll()
    _ = try await fixture.model.control(.init(action: .status)).ok
    #expect(AgentClosedLidControls(model: model).blocked)
  }
}

/// The app over the real closed-lid service, with a lid, a clock and power readings a test sets.
@MainActor private final class AgentLidFixture {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var clock: TimeInterval = 1000
  var appPower = PowerState()
  var sleepRequests = 0
  let inputs: AgentLidInputs
  let power = AgentLidPower()
  let service: ClosedLidService
  let transport: AgentLidTransport
  var model: AppModel!

  init(lidClosed: Bool = true) async {
    let inputs = AgentLidInputs(lidClosed: lidClosed)
    self.inputs = inputs
    service = ClosedLidService(
      power: power, environment: { inputs.read() }, clock: { 0 }, buildIdentity: "test-build")
    await service.start()
    transport = AgentLidTransport(service: service)
    model = makeModel()
  }

  func makeModel() -> AppModel {
    AppModel(
      endpoint: .init(stateDirectory: directory),
      // Weak: work a failed test leaves running can ask after the fixture has gone.
      power: { [weak self] in self?.appPower ?? .init() },
      assertions: AgentLidAssertions(),
      closedLid: ClosedLidController(transport: transport, expectedBuild: { "test-build" }),
      helperMigration: inertMigration(directory), closedLidPermission: readyPermissionModel(),
      leavingClock: { [weak self] in self?.clock ?? 0 },
      requestSleep: { [weak self] in self?.sleepRequests += 1 },
      agentHooksRemover: {})
  }

  func close() {
    model.shutdown()
    model = nil
    try? FileManager.default.removeItem(at: directory)
  }

  /// A hook's turn start, without waiting for closed lid.
  func start(_ name: String) async -> UUID {
    var request = ControlRequest(
      action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
    request.agentPhase = .working
    let response = await model.control(request)
    #expect(response.ok, "\(name): \(response.message ?? "")")
    return response.id ?? UUID()
  }

  func begin(_ name: String = "run") async throws -> UUID {
    let id = await start(name)
    try await settle()
    return id
  }

  func renew(_ id: UUID, _ phase: AgentPhase, duration: TimeInterval = 600) async {
    var request = ControlRequest(action: .renew, id: id, duration: duration)
    request.agentPhase = phase
    let response = await model.control(request)
    #expect(response.ok, "\(response.message ?? "")")
  }

  func finish(_ id: UUID) async {
    var request = ControlRequest(action: .release, id: id)
    request.agentPhase = .finished
    let response = await model.control(request)
    #expect(response.ok, "\(response.message ?? "")")
  }

  func lid(_ id: UUID) -> Bool { model.engine.holds.first { $0.id == id }?.closedLid == true }

  /// Gives work the app has queued on the main actor its turn, so that "nothing happened" is checked
  /// after it could have.
  func drain() async {
    for _ in 0..<50 { await Task.yield() }
  }

  /// Waits for the queued closed-lid changes the app started itself. One change can queue the next,
  /// but never this many.
  func settle() async throws {
    for _ in 0..<20 {
      guard let task = model.automaticLidTask else { return }
      await task.value
    }
    Issue.record("closed lid is still being queued")
  }

  /// Waits for sleep to be turned back on by what the app has already asked for. It asks for
  /// nothing itself, and the clock doesn't move.
  func waitForOff() async throws {
    _ = try await stallTolerantWait(poll: .milliseconds(5)) {
      !power.disabled && !model.closedLid.hasLease && !model.closedLid.busy
    }
    #expect(!power.disabled && !model.closedLid.hasLease)
  }
}

@MainActor private final class AgentLidAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}

private final class AgentLidInputs: @unchecked Sendable {
  private let lock = NSLock()
  private var thermal = ClosedLidThermal.nominal
  private let lidClosed: Bool
  init(lidClosed: Bool) { self.lidClosed = lidClosed }
  func read() -> ClosedLidEnvironment {
    lock.withLock {
      ClosedLidEnvironment(powerSource: .ac, thermal: thermal, lidClosed: lidClosed)
    }
  }
  func overheat() { lock.withLock { thermal = .serious } }
}

private final class AgentLidPower: ClosedLidPowerControlling, @unchecked Sendable {
  private let lock = NSLock()
  private var off = false
  private var sleepCount = 0
  /// Whether sleep is disabled now.
  var disabled: Bool { lock.withLock { off } }
  var sleeps: Int { lock.withLock { sleepCount } }
  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    lock.withLock { off = disabled }
    return await readback()
  }
  func readback() async -> ClosedLidReadback {
    ClosedLidReadback(effectiveDisabled: disabled, storedDisabled: disabled)
  }
  func sleep() async throws { lock.withLock { sleepCount += 1 } }
}

@MainActor private final class AgentLidTransport: HelperTransporting {
  var onDisconnect: (() -> Void)?
  var actions: [HelperAction] = []
  var failEnable = false
  var delayEnableReply = false
  private let service: ClosedLidService
  private let owner = UUID()
  private var pending: (HelperReply, CheckedContinuation<HelperReply, Never>)?
  private var waiting: CheckedContinuation<Void, Never>?
  var enables: Int { actions.filter { $0 == .enable }.count }
  init(service: ClosedLidService) { self.service = service }
  func send(_ request: HelperRequest) async throws -> HelperReply {
    actions.append(request.action)
    if failEnable && request.action == .enable { throw HelperClientError.rejected("refused") }
    let response = await service.handle(request, owner: owner)
    if request.action == .enable && delayEnableReply {
      delayEnableReply = false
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
