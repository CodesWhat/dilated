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

/// What ends a run of Dilated, or asks it to get ready to be replaced or removed.
enum AgentLidExit: String, CaseIterable, Sendable {
  case quit, update, package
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
    await fixture.pass(600)
    fixture.model.tick()
    await fixture.drain()
    #expect(fixture.lid(second) && fixture.power.disabled)
    await fixture.finish(second)
    #expect(fixture.power.sleeps == 0 && fixture.sleepRequests == 0)
    #expect(fixture.model.engine.holds.isEmpty && fixture.model.closedLid.hasLease)
    await fixture.pass(59)
    fixture.model.tick()
    await fixture.drain()
    #expect(fixture.model.closedLid.hasLease && fixture.power.disabled)
    #expect(fixture.power.sleeps == 0 && !fixture.transport.actions.contains(.disable))
    await fixture.pass(1)
    fixture.model.tick()
    try await fixture.waitForOff()
    #expect(fixture.power.sleeps == (lidClosed ? 1 : 0) && fixture.sleepRequests == 0)
    #expect(fixture.model.closedLidFollowsAgents && fixture.model.timer == nil)
  }

  @Test func aNewTurnDuringTheMinuteKeepsTheSameLease() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin("first"))
    await fixture.pass(30)
    let next = try await fixture.begin("second")
    #expect(fixture.lid(next) && fixture.transport.enables == 1)
    #expect(!fixture.transport.actions.contains(.disable))
    await fixture.pass(600)
    fixture.model.tick()
    await fixture.drain()
    #expect(fixture.lid(next) && fixture.power.disabled)
    #expect(fixture.power.sleeps == 0 && fixture.sleepRequests == 0)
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
    #expect(fixture.power.sleeps == 0)
    await fixture.pass(60)
    fixture.model.tick()
    try await fixture.waitForOff()
    #expect(fixture.model.agentLidGraceActivity == nil)
    #expect(fixture.power.sleeps == 1 && fixture.sleepRequests == 0)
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
      await fixture.pass(300)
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
    await fixture.pass(TimeInterval(AppModel.agentLidQuietMinutes * 60 - 1))
    model.tick()
    // Another report of the same wait doesn't start it over.
    await fixture.renew(run, .waiting)
    await fixture.drain()
    #expect(fixture.lid(run) && fixture.power.disabled)
    await fixture.pass(1)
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
    await fixture.pass(TimeInterval(AppModel.agentLidQuietMinutes * 60))
    try await fixture.model.armClosedLidForAgents()
    try await fixture.settle()
    #expect(!fixture.lid(run) && !fixture.power.disabled)
  }

  @Test(arguments: [false, true])
  func closedLidAskedForByHandOutlastsWhatTheSwitchGave(quiet: Bool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    #expect(fixture.lid(run))
    try await model.setClosedLid(id: run, enabled: true)
    if quiet {
      await fixture.pass(TimeInterval(AppModel.agentLidQuietMinutes * 60))
      model.tick()
      try await fixture.settle()
      await fixture.drain()
    } else {
      try await model.disarmClosedLidForAgents()
    }
    #expect(fixture.lid(run) && fixture.power.disabled)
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
    await fixture.pass(30)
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
    #expect(fixture.power.sleeps == 0 && fixture.sleepRequests == 0)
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
    await fixture.pass(10)
    model.tick()
    await fixture.drain()
    #expect(model.engine.leavingPending && fixture.sleepRequests == 0)
    #expect(model.closedLid.hasLease && fixture.power.sleeps == 0)
    await fixture.pass(50)
    model.tick()
    _ = try await stallTolerantWait { fixture.sleepRequests == 1 }
    // The service sleeps the shut Mac as closed lid goes off, then the leaving action asks too.
    #expect(fixture.sleepRequests == 1 && fixture.power.sleeps == 1 && !fixture.power.disabled)
  }

  @Test func resettingSettingsDuringTheMinuteEndsIt() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    #expect(model.resetEndsClosedLid)
    try await model.resetAllSettings()
    #expect(!model.closedLidFollowsAgents && !model.resetEndsClosedLid)
    try await fixture.waitForOff()
  }

  @Test func aResetWhileAutomationChecksThePermissionLeavesClosedLidOff() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.closedLidBatteryMinutes = 5
    model.start(duration: 3600)
    let id = try #require(model.engine.holds.first?.id)
    var waiting: CheckedContinuation<Void, Never>?
    fixture.duringPermissionRefresh = { [weak fixture] in
      fixture?.duringPermissionRefresh = nil
      await withCheckedContinuation { waiting = $0 }
    }
    let enabling = Task { try await model.setAutomationClosedLid(id: id, enabled: true) }
    #expect(try await stallTolerantWait { waiting != nil })
    try await model.resetAllSettings()
    waiting?.resume()
    await #expect(throws: (any Error).self) { try await enabling.value }
    #expect(!fixture.lid(id) && fixture.transport.enables == 0)
  }

  /// A user switch sets the hold aside, and the run comes back with it.
  @Test func aRunKeepsItsWaitingTimeAcrossAUserSwitch() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.stopOnUserSwitch = true
    model.settings.resumeOnUserReturn = true
    model.settings.agentWaitMinutes = 5
    let run = try await fixture.begin()
    await fixture.renew(run, .waiting)
    await fixture.pass(200)
    model.handleSystemTransition(.userSwitch)
    model.handleSystemTransition(.userReturn)
    #expect(model.agentMenuTitles == ["Claude Code is waiting for input"])
    await fixture.pass(100)
    model.tick()
    #expect(model.engine.holds.isEmpty)
  }

  @Test func aRunThatFinishesAfterAUserSwitchSaysSo() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.stopOnUserSwitch = true
    model.settings.resumeOnUserReturn = true
    let run = try await fixture.begin()
    model.handleSystemTransition(.userSwitch)
    #expect(model.agentMenuTitles.isEmpty)
    model.handleSystemTransition(.userReturn)
    await fixture.finish(run)
    #expect(model.agentMenuTitles == ["Claude Code finished"])
  }

  @Test(arguments: [AgentPhase.working, .finished])
  func aPromptAnsweredWhileTheUserIsAwayCountsOnReturn(_ phase: AgentPhase) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.stopOnUserSwitch = true
    model.settings.resumeOnUserReturn = true
    model.settings.agentWaitMinutes = 5
    let run = try await fixture.begin()
    await fixture.renew(run, .waiting)
    await fixture.pass(200)
    model.handleSystemTransition(.userSwitch)
    var request = ControlRequest(
      action: phase == .finished ? .release : .renew, id: run, duration: 600)
    request.agentPhase = phase
    let response = await model.control(request)
    // A renewal is still refused and brings nothing back.
    #expect(response.ok == (phase == .finished) && model.engine.holds.isEmpty)
    #expect(model.agentMenuTitles.isEmpty)
    model.handleSystemTransition(.userReturn)
    await fixture.pass(100)
    model.tick()
    if phase == .finished {
      #expect(model.engine.holds.isEmpty && model.agentMenuTitles.isEmpty)
    } else {
      #expect(model.engine.holds.map(\.id) == [run])
      #expect(model.agentMenuTitles == ["Claude Code is working"])
    }
  }

  @Test(arguments: [true, false])
  func aRunsHoldOutlastsALongUserSwitchOnlyWhileItIsRenewed(renewing: Bool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.stopOnUserSwitch = true
    model.settings.resumeOnUserReturn = true
    var away: TimeInterval = 0
    model.leaseDate = { Date().addingTimeInterval(away) }
    let run = try await fixture.begin()
    model.handleSystemTransition(.userSwitch)
    // The renewer's own pace for a set-aside hold, for 25 minutes.
    for _ in 0..<150 {
      away += 10
      guard renewing else { continue }
      let response = await model.control(.init(action: .renew, id: run, duration: 600))
      #expect(!response.ok && response.setAside == true)
    }
    #expect(model.engine.holds.isEmpty && fixture.assertions.syncs > 0)
    model.handleSystemTransition(.userReturn)
    #expect(model.engine.holds.map(\.id) == (renewing ? [run] : []))
    let saved = try StateStore(directory: fixture.directory).load()
    #expect(saved.holds.map(\.id) == (renewing ? [run] : []))
    if renewing { await fixture.renewInBackground(run) }
  }

  @Test func aParkedRunComesBackOnlyWhileItsHoldIsStillSetAside() throws {
    var engine = WakeEngine()
    let hold = try engine.start(
      source: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
    var activity = AgentActivity()
    func parked() {
      _ = activity.transition(id: hold.id, phase: .working, holds: [hold], uptime: 0)
      activity.retain([], setAside: [hold.id])
      #expect(activity.menuTitles(at: 0).isEmpty)
    }
    func back() -> [String] {
      activity.retain([hold.id], setAside: [])
      return activity.menuTitles(at: 0)
    }
    parked()
    #expect(back() == ["Claude Code is working"])
    parked()
    activity.retain([], setAside: [])
    #expect(back().isEmpty)
    parked()
    _ = activity.transition(id: hold.id, phase: .finished, holds: [], uptime: 0)
    #expect(back().isEmpty)
  }

  @Test func aResetThatCannotTurnSleepBackOnIsRefused() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.defaultMinutes = 45
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    fixture.transport.failDisable = true
    await #expect(throws: (any Error).self) { try await model.resetAllSettings() }
    #expect(model.settings.defaultMinutes == 45 && !model.closedLidFollowsAgents)
  }

  @Test func resettingSettingsTurnsItOffWithNoRuns() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    #expect(!model.resetEndsClosedLid)
    try await model.armClosedLidForAgents()
    #expect(!model.resetEndsClosedLid)
    #expect(
      model.resetClosedLidNote == "Resetting also turns off closed lid for agents and triggers. ")
    try await model.resetAllSettings()
    #expect(!model.closedLidFollowsAgents && model.resetClosedLidNote.isEmpty)
    let run = try await fixture.begin()
    #expect(!fixture.lid(run) && fixture.transport.enables == 0)
  }

  /// Both an enable the switch asked for and one asked for by hand.
  @Test(arguments: [false, true])
  func resettingSettingsWhileClosedLidIsComingOnLeavesItOff(byHand: Bool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    if !byHand { try await model.armClosedLidForAgents() }
    fixture.transport.delayEnableReply = true
    var enabling: Task<Void, any Error>?
    let run: UUID
    if byHand {
      model.start(duration: 3600)
      let id = try #require(model.engine.holds.first?.id)
      enabling = Task { try await model.setClosedLid(id: id, enabled: true) }
      run = id
    } else {
      run = await fixture.start("first")
    }
    await fixture.transport.waitForEnableReply()
    #expect(model.resetEndsClosedLid)
    try await model.resetAllSettings()
    fixture.transport.releaseReply()
    _ = await enabling?.result
    try await fixture.settle()
    try await fixture.waitForOff()
    #expect(!fixture.lid(run) && !model.closedLidFollowsAgents && !model.resetEndsClosedLid)
  }

  /// The reply arrives while the preparation is turning closed lid off, or only once it's done.
  @Test(arguments: AgentLidExit.allCases, [false, true])
  func leavingWhileClosedLidIsComingOnLeavesItOff(_ exit: AgentLidExit, replyDuring: Bool)
    async throws
  {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    fixture.transport.delayEnableReply = true
    let run = await fixture.start("first")
    await fixture.transport.waitForEnableReply()
    #expect(fixture.power.disabled && model.closedLid.pendingEnable)
    fixture.transport.releaseOnDisable = replyDuring
    switch exit {
    case .quit: #expect(await model.prepareToQuit(deadline: .seconds(60)))
    case .update:
      #expect(model.prepareToUpdateNow() == nil)
      #expect(await model.prepareToUpdate(deadline: .seconds(60)))
    case .package:
      #expect(
        await model.prepareForPackage(
          .update, app: URL(fileURLWithPath: "/Applications/Dilated.app"),
          waitingUpTo: .seconds(60), restoringWithin: .seconds(60)))
    }
    #expect(!fixture.power.disabled && fixture.transport.replyHeld != replyDuring)
    fixture.transport.releaseReply()
    try await fixture.settle()
    await fixture.drain()
    try await fixture.waitForOff()
    #expect(!fixture.lid(run) && !model.closedLidFollowsAgents && fixture.transport.enables == 1)
  }

  /// Nobody is left to hear about it, so closed lid stays as it was.
  @Test func aPackageRequestWhoseClientHasGoneLeavesClosedLidForAgentsOn() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    #expect(
      !(await model.prepareForPackage(
        .update, app: URL(fileURLWithPath: "/Applications/Dilated.app"),
        clientHasLeft: { true })))
    await fixture.drain()
    #expect(model.closedLidFollowsAgents && fixture.lid(run) && fixture.power.disabled)
    #expect(!fixture.transport.actions.contains(.disable))
  }

  /// What can still arrive once a preparation has shut the app down.
  enum LateCallback: CaseIterable { case power, tick, sleep, enableReply }

  @Test(arguments: [AgentLidExit.update, .package], LateCallback.allCases)
  func nothingIsSavedOrAssertedAfterPreparing(_ exit: AgentLidExit, _ late: LateCallback)
    async throws
  {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.start(duration: 3600)
    let timer = try #require(model.engine.holds.first?.id)
    try await model.armClosedLidForAgents()
    fixture.transport.delayEnableReply = true
    _ = await fixture.start("run")
    await fixture.transport.waitForEnableReply()
    switch exit {
    case .update: #expect(await model.prepareToUpdate(deadline: .seconds(60)))
    case .package:
      #expect(
        await model.prepareForPackage(
          .update, app: URL(fileURLWithPath: "/Applications/Dilated.app"),
          waitingUpTo: .seconds(60), restoringWithin: .seconds(60)))
    case .quit: Issue.record("quit saves no timers")
    }
    #expect(model.isStopped && fixture.transport.replyHeld)
    let store = StateStore(directory: fixture.directory)
    #expect(try store.load().holds.contains { $0.id == timer })
    let syncs = fixture.assertions.syncs
    switch late {
    case .power: model.refreshPower()
    case .tick: model.tick()
    case .sleep: model.handleSystemTransition(.sleep)
    case .enableReply:
      fixture.transport.releaseReply()
      try await fixture.settle()
    }
    await fixture.drain()
    #expect(try store.load().holds.contains { $0.id == timer })
    #expect(fixture.assertions.syncs == syncs)
    fixture.transport.releaseReply()
    try await fixture.settle()
  }

  /// The whole path a hook takes: its input, its run record, the socket and the app. Activity, the
  /// finish event, the waiting limit and closed lid only work if the phase arrives.
  @Test(arguments: [AgentHookTool.claude, .antigravity])
  func aHooksPhaseReachesTheAppOverTheSocket(_ tool: AgentHookTool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.eventActions = actionPerEvent
    model.settings.agentWaitMinutes = 5
    model.begin()
    try await model.armClosedLidForAgents()
    let endpoint = model.endpoint
    let server = try LocalSocketServer(endpoint: endpoint) { await model.control($0) }
    defer { server.stop() }
    let lifecycle = AgentLifecycle(stateDirectory: endpoint.stateDirectory) { request in
      try await withCheckedThrowingContinuation { continuation in
        // `send` blocks, and the app needs this thread to answer.
        DispatchQueue.global().async {
          continuation.resume(
            with: Result {
              try LocalSocketClient.send(request, to: endpoint, receiveSeconds: 60)
            })
        }
      }
    }
    @discardableResult func hook(_ event: String, _ fields: [String: Any] = [:]) async throws
      -> ControlResponse
    {
      var input = fields
      if tool == .antigravity {
        input["hookEventName"] = event
        input["conversationId"] = "c1"
        input["invocationNum"] = 0
      } else {
        input["hook_event_name"] = event
        input["session_id"] = "c1"
      }
      let command = try AgentHookInput.command(
        data: JSONSerialization.data(withJSONObject: input), pid: 42, tool: tool, environment: [:])
      return try await lifecycle.run(command)
    }
    let background = AgentCommand(verb: .renew, agent: tool.rawValue, run: "c1", json: false)
    let claude = tool == .claude
    let begin = claude ? "UserPromptSubmit" : "PreInvocation"
    let working = ["\(tool.title) is working"]

    #expect(try await hook(begin).ok)
    try #require(model.agentMenuTitles == working)
    try await fixture.settle()
    let run = try #require(model.engine.holds.first?.id)
    #expect(fixture.lid(run) && fixture.power.disabled)

    if claude {
      #expect(try await hook("Notification", ["notification_type": "permission_prompt"]).ok)
      #expect(model.agentMenuTitles == ["\(tool.title) is waiting for input"])
    }
    await fixture.pass(120)
    #expect(try await lifecycle.run(background).ok)
    model.tick()
    await fixture.drain()
    #expect(fixture.lid(run) && fixture.power.disabled)
    #expect(try await hook("PostToolUse").ok)
    #expect(model.agentMenuTitles == working)

    #expect(try await hook("Stop").ok)
    #expect(model.agentMenuTitles == ["\(tool.title) finished"])
    #expect(model.engine.holds.isEmpty && model.closedLid.hasLease)
    let finished = FakeEventRunner.Run(
      name: "agent-finished", arguments: ["agent-finished", tool.title, ""])
    try await eventually { fixture.runner.runs.contains(finished) }
    await fixture.pass(59)
    model.tick()
    await fixture.drain()
    #expect(model.closedLid.hasLease && fixture.power.disabled)
    await fixture.pass(1)
    model.tick()
    try await fixture.waitForOff()
    #expect(fixture.runner.runs.filter { $0 == finished }.count == 1)

    // Antigravity never reports waiting.
    guard claude else { return }
    #expect(try await hook(begin).ok)
    #expect(try await hook("Notification", ["notification_type": "permission_prompt"]).ok)
    let waiting = try #require(model.engine.holds.first?.id)
    await fixture.pass(299)
    #expect(try await lifecycle.run(background).ok)
    #expect(model.engine.holds.map(\.id) == [waiting])
    await fixture.pass(1)
    #expect(try await lifecycle.run(background).code == WakeError.holdNotFound.rawValue)
    #expect(model.engine.holds.isEmpty)
  }

  /// The service drops the lease 90 seconds after the last heartbeat, and a shut Mac sleeps.
  @Test(arguments: [false, true])
  func aMissedHeartbeatEndsTheLease(lidClosed: Bool) async throws {
    let fixture = await AgentLidFixture(lidClosed: lidClosed)
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    fixture.inputs.advance(89)
    await fixture.service.tick()
    #expect(fixture.power.disabled && fixture.power.sleeps == 0)
    fixture.inputs.advance(1)
    await fixture.service.tick()
    #expect(!fixture.power.disabled && fixture.power.sleeps == (lidClosed ? 1 : 0))
    try? await model.closedLid.refresh()
    #expect(!model.closedLidFollowsAgents && !fixture.lid(run) && !model.closedLid.hasLease)
    #expect(fixture.sleepRequests == 0)
  }

  /// A manual hold has closed lid, one run's heartbeat is still out, and a run or trigger waits for
  /// its turn behind it.
  private func queuedTurn(_ waiting: WaitingTurn) async throws -> (AgentLidFixture, QueuedTurn) {
    let fixture = await AgentLidFixture()
    let model = fixture.model!
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: manual, enabled: true)
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "build")])
    rule.closedLid = true
    if waiting == .trigger {
      try model.saveTrigger(rule)
      try model.setTriggersEnabled(true)
      try await model.armClosedLidTrigger(id: rule.id)
    }
    try await model.armClosedLidForAgents()
    fixture.transport.delayHeartbeatReply = true
    let first = await fixture.start("first")
    await fixture.transport.waitForEnableReply()
    let second: UUID
    if waiting == .agent {
      second = await fixture.start("second")
    } else {
      var inputs = TriggerInputs()
      inputs.processesAvailable = true
      inputs.processNames = ["build"]
      model.reconcileTriggers(inputs)
      second = try #require(model.engine.holds.first { $0.source == .trigger }?.id)
    }
    #expect(!fixture.lid(second))
    return (fixture, QueuedTurn(manual: manual, first: first, second: second, rule: rule.id))
  }

  private func finishBoth(
    _ fixture: AgentLidFixture, _ turn: QueuedTurn, holdFirst: Bool
  ) async {
    let release = {
      #expect(await fixture.model.control(.init(action: .release, id: turn.manual)).ok)
    }
    if holdFirst {
      await release()
      await fixture.finish(turn.first)
    } else {
      await fixture.finish(turn.first)
      await release()
    }
    await fixture.drain()
  }

  /// The pending request is the finished run's, but a trigger someone set up is still working.
  @Test(arguments: [false, true])
  func aPreparationIsRefusedWhileATriggerWaitsForClosedLid(forUpdate: Bool) async throws {
    let (fixture, turn) = try await queuedTurn(.trigger)
    defer { fixture.close() }
    let model = fixture.model!
    await finishBoth(fixture, turn, holdFirst: false)
    if forUpdate {
      #expect(!(await model.prepareToUpdate()))
    } else {
      #expect(!(await model.prepareForPackage(.update, waitingUpTo: .milliseconds(50))))
    }
    #expect(fixture.power.disabled && fixture.power.sleeps == 0)
    #expect(model.closedLidFollowsAgents && !fixture.transport.actions.contains(.disable))
    fixture.transport.releaseReply()
    try await fixture.settle()
    await fixture.drain()
    #expect(fixture.lid(turn.second) && fixture.power.disabled && fixture.power.sleeps == 0)
  }

  @Test(arguments: WaitingTurn.allCases, [false, true])
  func aTurnStillWaitingKeepsTheLease(_ waiting: WaitingTurn, holdFirst: Bool) async throws {
    let (fixture, turn) = try await queuedTurn(waiting)
    defer { fixture.close() }
    await finishBoth(fixture, turn, holdFirst: holdFirst)
    #expect(fixture.power.disabled && fixture.power.sleeps == 0)
    #expect(!fixture.transport.actions.contains(.disable))
    fixture.transport.releaseReply()
    try await fixture.settle()
    await fixture.drain()
    #expect(fixture.lid(turn.second) && fixture.power.disabled)
    #expect(fixture.power.sleeps == 0 && fixture.sleepRequests == 0)
    #expect(!fixture.transport.actions.contains(.disable) && fixture.model.message == nil)
  }

  /// However the waiting turn drops out, closed lid still goes off.
  @Test(arguments: WaitingTurn.allCases, WaitingExit.allCases)
  func aWaitingTurnThatDropsOutLeavesNoLease(_ waiting: WaitingTurn, _ exit: WaitingExit)
    async throws
  {
    // Only agent runs go quiet.
    guard waiting == .agent || exit != .stalls else { return }
    let (fixture, turn) = try await queuedTurn(waiting)
    defer { fixture.close() }
    let model = fixture.model!
    await finishBoth(fixture, turn, holdFirst: true)
    try #require(fixture.power.disabled && !fixture.transport.actions.contains(.disable))
    switch exit {
    case .fails:
      // As after an import: nobody can answer the battery warning when its turn comes.
      model.settings.closedLidBatteryWarningAccepted = false
      fixture.appPower = .init(onBattery: true, batteryPercent: 80)
      fixture.transport.releaseReply()
      try await fixture.settle()
    case .ends:
      if waiting == .agent {
        await fixture.finish(turn.second)
      } else {
        var inputs = TriggerInputs()
        inputs.processesAvailable = true
        model.reconcileTriggers(inputs)
      }
    case .stalls:
      await fixture.pass(TimeInterval(AppModel.agentLidQuietMinutes * 60))
      model.tick()
    case .paused: model.stopAll()
    case .disarmed:
      if waiting == .agent {
        try await model.disarmClosedLidForAgents()
      } else {
        try await model.disarmClosedLidTrigger(id: turn.rule)
      }
    }
    try await fixture.waitForOff()
    fixture.transport.releaseReply()
    try await fixture.settle()
    #expect(!fixture.lid(turn.second) && !fixture.power.disabled && !model.closedLid.hasLease)
  }

  /// With no lease yet, undoing the enable would still undo what the next run is waiting for.
  @Test func aTurnWaitingBehindAnEnableKeepsIt() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    fixture.transport.delayEnableReply = true
    let first = await fixture.start("first")
    await fixture.transport.waitForEnableReply()
    let second = await fixture.start("second")
    await fixture.finish(first)
    await fixture.drain()
    #expect(fixture.power.disabled && fixture.power.sleeps == 0)
    fixture.transport.releaseReply()
    try await fixture.settle()
    await fixture.drain()
    #expect(fixture.lid(second) && fixture.power.disabled && fixture.power.sleeps == 0)
    #expect(!fixture.transport.actions.contains(.disable) && fixture.model.message == nil)
  }

  /// The restore is queued, not sent, when a run begins.
  @Test func aRunThatBeginsBeforeTheRestoreIsSentKeepsTheLease() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: manual, enabled: true)
    try await model.armClosedLidForAgents()
    model.stop(id: manual)
    let run = await fixture.start("run")
    await fixture.drain()
    try await fixture.settle()
    #expect(fixture.lid(run) && fixture.power.disabled && fixture.power.sleeps == 0)
    #expect(!fixture.transport.actions.contains(.disable))
  }

  @Test func aSecondResetStillHasToTurnSleepBackOn() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.defaultMinutes = 45
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    fixture.transport.failDisable = true
    await #expect(throws: (any Error).self) { try await model.resetAllSettings() }
    #expect(model.resetEndsClosedLid && fixture.power.disabled)
    await #expect(throws: (any Error).self) { try await model.resetAllSettings() }
    #expect(model.settings.defaultMinutes == 45 && fixture.power.disabled)
    fixture.transport.failDisable = false
    try await model.resetAllSettings()
    #expect(model.settings.defaultMinutes == 0 && !fixture.power.disabled)
    #expect(!model.resetEndsClosedLid)
  }

  /// The finish can arrive before the tick that takes closed lid off the run.
  @Test(arguments: [false, true])
  func aFinishAfterGivingClosedLidUpEarnsNoMinute(waiting: Bool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    let quiet = TimeInterval(AppModel.agentLidQuietMinutes * 60)
    if waiting {
      // Reported again part way, so it has waited half an hour without being silent that long.
      await fixture.renew(run, .waiting)
      await fixture.pass(quiet / 2)
      await fixture.renew(run, .waiting)
      await fixture.pass(quiet / 2)
    } else {
      await fixture.pass(quiet)
    }
    try #require(fixture.lid(run))
    await fixture.finish(run)
    try #require(model.agentLidGraceActivity == nil)
    try await fixture.waitForOff()
    #expect(fixture.power.sleeps == 1)
  }

  /// A safety stop can turn the switch off while the menu or the page still shows it on. One stale
  /// click each, so a wrong toggle can't be undone by a second one.
  @Test(arguments: [false, true], [false, true])
  func aClickDoesWhatWasShownWhenItWasDrawn(shownOn: Bool, fromMenu: Bool) async throws {
    _ = NSApplication.shared
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    _ = try await fixture.begin()
    if shownOn { try await model.armClosedLidForAgents() }
    let click: () -> Void
    if fromMenu {
      let item = try #require(
        AwakeMenu.make(model: model, openSettings: {}).item(withTitle: "Agent activity")?.submenu?
          .item(withTitle: "Work with lid closed while agents work"))
      #expect(item.state == (shownOn ? .on : .off))
      click = { NSApp.sendAction(item.action!, to: item.target, from: item) }
    } else {
      click = AgentClosedLidControls(model: model).click()
    }
    if shownOn {
      try await model.disarmClosedLidForAgents()
    } else {
      try await model.armClosedLidForAgents()
    }
    var done = 0
    model.onAgentClosedLidClickDone = { done += 1 }
    click()
    _ = try await stallTolerantWait { done == 1 }
    #expect(model.closedLidFollowsAgents == !shownOn)
    // Drawn again, the same control does change it.
    AgentClosedLidControls(model: model).click()()
    _ = try await stallTolerantWait { done == 2 }
    #expect(model.closedLidFollowsAgents == shownOn)
  }

  @Test func theStatusSaysClosedLidIsStillOnAfterTheLastRun() async throws {
    _ = NSApplication.shared
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    await fixture.finish(try await fixture.begin())
    let ending = "Closed lid is still on, turning off shortly"
    #expect(model.statusText == ending)
    let menu = AwakeMenu.make(model: model, openSettings: {})
    #expect(menu.items.first?.title == ending)
    // The header says it, so the line under it doesn't repeat that closed lid is on.
    #expect(menu.item(withTitle: "Closed lid is on") == nil)
    await fixture.pass(60)
    model.tick()
    try await fixture.waitForOff()
    #expect(model.statusText == "Sleeping normally")
    AwakeMenu.refreshStatus(in: menu, model: model)
    #expect(menu.items.first?.title == "Sleeping normally")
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

  /// A manual hold's closed lid and an armed trigger aren't the switch's to turn off.
  @Test func aFailedEnableTurnsOffOnlyWhatTheSwitchTurnedOn() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "no-such-process")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try model.setTriggersEnabled(true)
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: manual, enabled: true)
    try await model.armClosedLidTrigger(id: rule.id)
    try await model.armClosedLidForAgents()
    let first = try await fixture.begin("first")
    #expect(fixture.lid(first))
    // As after an import: the next automatic enable on battery is refused.
    model.settings.closedLidBatteryWarningAccepted = false
    fixture.appPower = .init(onBattery: true, batteryPercent: 80)
    model.refreshPower()
    let second = try await fixture.begin("second")
    #expect(!model.closedLidFollowsAgents && !fixture.lid(first) && !fixture.lid(second))
    #expect(fixture.lid(manual) && fixture.power.disabled)
    #expect(model.armedClosedLidTriggers == [rule.id])
    #expect(model.engine.holds.count == 3)
    #expect(model.message?.hasPrefix("Closed lid turned off for agents:") == true)
  }

  @Test func aServiceThatFailsDuringAnEnableEndsEveryClosedLid() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: manual, enabled: true)
    try await model.armClosedLidForAgents()
    fixture.transport.failHeartbeat = true
    let run = try await fixture.begin()
    #expect(!model.closedLidFollowsAgents && !fixture.lid(manual) && !fixture.lid(run))
    #expect(model.engine.holds.count == 2)
    try await fixture.waitForOff()
  }

  /// Turned on plugged in, then unplugged: nobody is there to answer the warning by then.
  @Test func turningItOnPluggedInAsksSoALaterRunOnBatteryGetsClosedLid() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    #expect(fixture.warnings == 1 && model.settings.closedLidBatteryWarningAccepted)
    await fixture.finish(try await fixture.begin("first"))
    await fixture.pass(60)
    model.tick()
    try await fixture.waitForOff()
    fixture.appPower = .init(onBattery: true, batteryPercent: 80)
    model.refreshPower()
    let second = try await fixture.begin("second")
    #expect(fixture.lid(second) && model.closedLidFollowsAgents && fixture.power.disabled)
    #expect(fixture.warnings == 1)
  }

  @Test func decliningTheBatteryWarningLeavesItOff() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    fixture.acceptsWarning = false
    await #expect(throws: (any Error).self) { try await model.armClosedLidForAgents() }
    #expect(fixture.warnings == 1 && !model.closedLidFollowsAgents)
    let run = try await fixture.begin()
    #expect(!fixture.lid(run) && fixture.transport.enables == 0)
  }

  @Test func aRunOnBatteryWithTheAdapterOnlyLimitIsToldAboutTheAdapter() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.closedLidBatteryWarningAccepted = false
    model.settings.closedLidACOnly = true
    try await model.armClosedLidForAgents()
    fixture.appPower = .init(onBattery: true, batteryPercent: 80)
    fixture.inputs.unplug()
    model.refreshPower()
    let run = try await fixture.begin()
    #expect(!model.closedLidFollowsAgents && !fixture.lid(run) && !fixture.power.disabled)
    #expect(model.message?.contains("power adapter") == true)
  }

  @Test func resettingSettingsAlsoTurnsOffATriggerThatHasNotStarted() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "no-such-process")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try model.setTriggersEnabled(true)
    try await model.armClosedLidTrigger(id: rule.id)
    #expect(model.armedClosedLidTriggers == [rule.id])
    #expect(
      model.resetClosedLidNote == "Resetting also turns off closed lid for agents and triggers. ")
    try await model.resetAllSettings()
    #expect(model.armedClosedLidTriggers.isEmpty && model.triggerRules.count == 1)
  }

  @Test func turningItOnWithThePowerAdapterOnlyLimitDoesNotAsk() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.settings.closedLidACOnly = true
    fixture.appPower = .init(onBattery: true, batteryPercent: 80)
    model.refreshPower()
    try await model.armClosedLidForAgents()
    #expect(fixture.warnings == 0 && model.closedLidFollowsAgents)
  }

  @Test(arguments: [false, true])
  func turningATriggerOnPluggedInAsksToo(accepts: Bool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    fixture.acceptsWarning = accepts
    var rule = TriggerRule(name: "Build", criteria: [.process(name: "no-such-process")])
    rule.closedLid = true
    try model.saveTrigger(rule)
    try model.setTriggersEnabled(true)
    if accepts {
      try await model.armClosedLidTrigger(id: rule.id)
    } else {
      await #expect(throws: (any Error).self) { try await model.armClosedLidTrigger(id: rule.id) }
    }
    #expect(fixture.warnings == 1 && model.armedClosedLidTriggers == (accepts ? [rule.id] : []))
  }

  /// An interrupted turn can report nothing at all, while the hold goes on being renewed.
  @Test func aRunWithNoHookEventForHalfAnHourGivesUpClosedLidUntilTheNextOne() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    await fixture.pass(30 * 60 - 1)
    await fixture.renewInBackground(run)
    model.tick()
    await fixture.drain()
    #expect(fixture.lid(run) && fixture.power.disabled)
    await fixture.pass(1)
    await fixture.renewInBackground(run)
    model.tick()
    // No extra minute: the clock doesn't move again.
    try await fixture.waitForOff()
    #expect(model.agentLidGraceActivity == nil)
    #expect(model.engine.holds.map(\.id) == [run] && model.closedLidFollowsAgents)
    await fixture.renewInBackground(run)
    model.tick()
    await fixture.drain()
    try await fixture.settle()
    #expect(!fixture.lid(run) && !fixture.power.disabled)
    await fixture.renew(run, .working)
    try await fixture.settle()
    #expect(fixture.lid(run) && fixture.power.disabled)
  }

  @Test func anotherRunFinishingDoesNotCancelClosedLidThatIsComingOn() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    model.start(duration: 3600)
    let manual = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: manual, enabled: true)
    try await model.armClosedLidForAgents()
    fixture.transport.delayHeartbeatReply = true
    let working = await fixture.start("working")
    await fixture.transport.waitForEnableReply()
    let other = await fixture.start("other")
    #expect(await model.control(.init(action: .release, id: manual)).ok)
    await fixture.finish(other)
    fixture.transport.releaseReply()
    try await fixture.settle()
    #expect(model.closedLidFollowsAgents && fixture.lid(working) && fixture.power.disabled)
    #expect(!fixture.transport.actions.contains(.disable) && model.message == nil)
    #expect(fixture.power.sleeps == 0 && fixture.sleepRequests == 0)
  }

  @Test func aHookEventWhileClosedLidIsBeingUndoneTurnsItOnAgain() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    fixture.transport.delayEnableReply = true
    let run = await fixture.start("run")
    await fixture.transport.waitForEnableReply()
    await fixture.pass(1801)
    fixture.transport.duringDisable = {
      await fixture.renew(run, .working)
      fixture.transport.releaseReply()
    }
    await fixture.renewInBackground(run)
    _ = try await stallTolerantWait(poll: .milliseconds(5)) {
      fixture.lid(run) || !model.closedLidFollowsAgents
    }
    #expect(fixture.transport.actions.contains(.disable))
    #expect(model.closedLidFollowsAgents && fixture.lid(run) && fixture.power.disabled)
    // Silent for half an hour, the run had given closed lid up, so the shut Mac slept before the
    // next event turned it back on.
    #expect(fixture.power.sleeps == 1 && fixture.sleepRequests == 0)
  }

  @Test func eachHookEventStartsTheHalfHourAgain() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    try await fixture.model.armClosedLidForAgents()
    let run = try await fixture.begin()
    for _ in 0..<3 {
      await fixture.pass(20 * 60)
      await fixture.renew(run, .working)
      fixture.model.tick()
      await fixture.drain()
      #expect(fixture.lid(run) && fixture.power.disabled)
    }
    #expect(!fixture.transport.actions.contains(.disable))
  }

  @Test func aRunThatGaveUpClosedLidFinishesWithNoExtraMinute() async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    try await model.armClosedLidForAgents()
    let run = try await fixture.begin()
    await fixture.pass(30 * 60)
    model.tick()
    try await fixture.waitForOff()
    await fixture.finish(run)
    await fixture.drain()
    #expect(model.agentLidGraceActivity == nil && !model.closedLid.hasLease)
    #expect(!fixture.power.disabled && fixture.transport.enables == 1)
  }

  @Test(arguments: [false, true])
  func theLastRunAlsoGetsTheMinuteWithClosedLidFromTheMenu(turnedOnFirst: Bool) async throws {
    let fixture = await AgentLidFixture()
    defer { fixture.close() }
    let model = fixture.model!
    if turnedOnFirst { try await model.armClosedLidForAgents() }
    // With the switch already on, the run has closed lid from the switch before the menu is used.
    let run = try await fixture.begin()
    try await model.setClosedLid(id: run, enabled: true)
    if !turnedOnFirst { try await model.armClosedLidForAgents() }
    await fixture.finish(run)
    await fixture.pass(59)
    model.tick()
    await fixture.drain()
    #expect(model.closedLid.hasLease && fixture.power.disabled)
    await fixture.pass(1)
    model.tick()
    try await fixture.waitForOff()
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

enum WaitingTurn: CaseIterable, Sendable { case agent, trigger }
enum WaitingExit: CaseIterable, Sendable { case fails, ends, stalls, paused, disarmed }

private struct QueuedTurn {
  let manual: UUID
  let first: UUID
  let second: UUID
  let rule: UUID
}

/// The app over the real closed-lid service, with a lid, a clock and power readings a test sets.
@MainActor private final class AgentLidFixture {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  var clock: TimeInterval = 1000
  var appPower = PowerState()
  var sleepRequests = 0
  var warnings = 0
  var acceptsWarning = true
  let inputs: AgentLidInputs
  let power = AgentLidPower()
  let service: ClosedLidService
  let transport: AgentLidTransport
  let assertions = AgentLidAssertions()
  let runner = FakeEventRunner()
  var model: AppModel!
  /// Runs inside the next permission refresh.
  var duringPermissionRefresh: (@MainActor () async -> Void)?

  init(lidClosed: Bool = true) async {
    let inputs = AgentLidInputs(lidClosed: lidClosed)
    self.inputs = inputs
    service = ClosedLidService(
      power: power, environment: { inputs.read() }, clock: { inputs.now() },
      buildIdentity: "test-build")
    await service.start()
    transport = AgentLidTransport(service: service)
    model = makeModel()
  }

  func makeModel() -> AppModel {
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      // Weak: work a failed test leaves running can ask after the fixture has gone.
      power: { [weak self] in self?.appPower ?? .init() },
      assertions: assertions,
      closedLid: ClosedLidController(transport: transport, expectedBuild: { "test-build" }),
      helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel(recovery: { [weak self] in
        await self?.duringPermissionRefresh?()
        return .notChecked
      }),
      updater: AppUpdater(driver: nil, activity: { .starting }),
      leavingClock: { [weak self] in self?.clock ?? 0 },
      requestSleep: { [weak self] in self?.sleepRequests += 1 },
      requestLeaving: { _, _ in }, eventRunner: runner,
      agentHooksRemover: {})
    model.onClosedLidBatteryWarning = { [weak self] in
      self?.warnings += 1
      return self?.acceptsWarning == true
    }
    return model
  }

  func close() {
    model.shutdown()
    model = nil
    try? FileManager.default.removeItem(at: directory)
  }

  /// Time passes for the app and the service, with the heartbeat the app sends every 20 seconds.
  func pass(_ seconds: TimeInterval) async {
    var left = seconds
    while left > 0 {
      let step = min(20, left)
      left -= step
      clock += step
      inputs.advance(step)
      if model.closedLid.hasLease { try? await model.closedLid.heartbeat() }
    }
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

  /// The renewer's own request, which reports nothing about the run.
  func renewInBackground(_ id: UUID) async {
    let response = await model.control(.init(action: .renew, id: id, duration: 600))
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
  private(set) var syncs = 0
  func synchronize(holds: [Hold], now: Date) throws { syncs += 1 }
  func releaseAll() {}
}

private final class AgentLidInputs: @unchecked Sendable {
  private let lock = NSLock()
  private var thermal = ClosedLidThermal.nominal
  private var onBattery = false
  private var seconds: TimeInterval = 0
  private let lidClosed: Bool
  init(lidClosed: Bool) { self.lidClosed = lidClosed }
  /// The service's own clock, which its 90-second lease runs on.
  func now() -> TimeInterval { lock.withLock { seconds } }
  func advance(_ step: TimeInterval) { lock.withLock { seconds += step } }
  func read() -> ClosedLidEnvironment {
    lock.withLock {
      ClosedLidEnvironment(
        powerSource: onBattery ? .battery : .ac, batteryPercent: onBattery ? 80 : nil,
        thermal: thermal, lidClosed: lidClosed)
    }
  }
  func overheat() { lock.withLock { thermal = .serious } }
  func unplug() { lock.withLock { onBattery = true } }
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
  var failHeartbeat = false
  var failDisable = false
  var delayEnableReply = false
  var delayHeartbeatReply = false
  /// Runs once, while the request to turn closed lid off is out.
  var duringDisable: (() async -> Void)?
  /// Delivers a held enable reply while the request to turn closed lid off is out.
  var releaseOnDisable = false
  var replyHeld: Bool { pending != nil }
  private let service: ClosedLidService
  private let owner = UUID()
  private var pending: (HelperReply, CheckedContinuation<HelperReply, Never>)?
  private var waiting: CheckedContinuation<Void, Never>?
  var enables: Int { actions.filter { $0 == .enable }.count }
  init(service: ClosedLidService) { self.service = service }
  func send(_ request: HelperRequest) async throws -> HelperReply {
    actions.append(request.action)
    if failEnable && request.action == .enable { throw HelperClientError.rejected("refused") }
    if failHeartbeat && request.action == .heartbeat {
      throw HelperClientError.rejected("refused")
    }
    if failDisable && request.action == .disable { throw HelperClientError.rejected("refused") }
    if releaseOnDisable && request.action == .disable { releaseReply() }
    if request.action == .disable, let run = duringDisable {
      duringDisable = nil
      await run()
    }
    let response = await service.handle(request, owner: owner)
    if (request.action == .enable && delayEnableReply)
      || (request.action == .heartbeat && delayHeartbeatReply)
    {
      if request.action == .enable { delayEnableReply = false } else { delayHeartbeatReply = false }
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
    // A restore that can't run stays owed: the service mustn't make it on the disconnect.
    guard !failDisable else { return }
    let service = service
    let owner = owner
    Task { await service.disconnected(owner: owner) }
  }
}
