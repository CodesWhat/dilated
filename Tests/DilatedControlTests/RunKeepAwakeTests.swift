import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

@MainActor private final class FakeAssertions: AssertionControlling {
  var held: [Hold] = []
  var releases = 0
  var failSynchronize = false
  var activeTypes: Set<String> { held.isEmpty ? [] : ["PreventUserIdleSystemSleep"] }
  func synchronize(holds: [Hold], now: Date) throws {
    if failSynchronize { throw InputError("boom") }
    held = holds
  }
  func releaseAll() {
    held = []
    releases += 1
  }
}

@MainActor private final class Rig {
  var clock = Date(timeIntervalSince1970: 1_000_000)
  var power = PowerState()
  var sent: [ControlRequest] = []
  var replies: [Result<ControlResponse, any Error>] = []
  var snapshot: Result<EngineSnapshot, any Error> = .success(EngineSnapshot())
  var reports: [String] = []
  let assertions = FakeAssertions()
  let keepAwake: RunKeepAwake
  let managedID = UUID()

  init(floor: Int? = nil, closedLid: Bool = false, standalone: Bool = false) throws {
    var local = WakeEngine(power: PowerState(), batteryFloor: floor)
    // Mirrors `dilated run`: an indefinite, local-only hold.
    _ = try local.start(source: .manual, label: "build", duration: nil, now: Date())
    let box = Box()
    keepAwake = RunKeepAwake(
      local: local, managedID: standalone ? nil : managedID, label: "build", displayAwake: false,
      lowPowerOverride: false, closedLid: closedLid, assertions: assertions,
      environment: .init(
        now: { box.rig?.clock ?? Date() }, readPower: { box.rig?.power ?? PowerState() },
        send: { request in
          let rig = box.rig!
          rig.sent.append(request)
          guard !rig.replies.isEmpty else { return ControlResponse(ok: true, id: rig.managedID) }
          return try rig.replies.removeFirst().get()
        },
        loadSnapshot: { try box.rig!.snapshot.get() }, report: { box.rig?.reports.append($0) }))
    box.rig = self
    try assertions.synchronize(holds: local.holds, now: clock)
  }
  final class Box: @unchecked Sendable { weak var rig: Rig? }

  /// The saved state of an app that still has this run's hold.
  func saveHold() throws {
    var engine = WakeEngine()
    var hold = try engine.start(source: .runner, label: "build", duration: 30, now: clock)
    hold.id = managedID
    snapshot = .success(EngineSnapshot(holds: [hold]))
  }

  /// One pass of the command's one-second loop.
  func second() {
    clock.addTimeInterval(1)
    keepAwake.refresh()
  }
}

@MainActor struct RunKeepAwakeTests {
  @Test func aGapLongerThanTheLeaseKeepsTheLocalAssertion() throws {
    let rig = try Rig()
    rig.clock.addTimeInterval(600)
    rig.keepAwake.refresh()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.assertions.held.count == 1)
    #expect(rig.assertions.releases == 0)
    #expect(rig.reports.isEmpty)
    #expect(rig.sent.first?.action == .renew)
  }

  @Test func anExpiredAppLeaseIsRegisteredAgainAfterTheGap() throws {
    let rig = try Rig()
    let fresh = UUID()
    rig.replies = [
      .success(ControlResponse(ok: false, message: "That hold has ended.")),
      .success(ControlResponse(ok: true, id: fresh)),
    ]
    rig.clock.addTimeInterval(120)
    rig.keepAwake.refresh()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.keepAwake.managedID == fresh)
    #expect(rig.sent.map(\.action) == [.renew, .runner])
    #expect(rig.reports.isEmpty)
  }

  @Test func aReleasedHoldIsNotRegisteredAgain() throws {
    let rig = try Rig()
    rig.replies = [
      .success(ControlResponse(ok: false, message: "That hold has ended.", released: true))
    ]
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.sent.map(\.action) == [.renew])
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.count == 1)
    #expect(rig.reports[0].contains("released"))
  }

  @Test func reRegisteringKeepsTheClosedLidRequest() throws {
    let rig = try Rig(closedLid: true)
    rig.replies = [.success(ControlResponse(ok: false, message: "gone"))]
    rig.keepAwake.refresh()
    #expect(rig.sent.map(\.action) == [.renew, .runner])
    #expect(rig.sent[1].closedLid)
    let plain = try Rig()
    plain.replies = [.success(ControlResponse(ok: false, message: "gone"))]
    plain.keepAwake.refresh()
    #expect(!plain.sent[1].closedLid)
  }

  @Test func aStoppedRunIsReportedAndReleasedWithoutThrowing() throws {
    let rig = try Rig()
    rig.replies = [
      .success(ControlResponse(ok: false, message: "That hold has ended.")),
      .success(ControlResponse(ok: false, message: "Automation is paused.")),
    ]
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.count == 1)
    #expect(rig.reports[0].contains("Automation is paused."))
    #expect(rig.reports[0].contains("still running"))
    rig.keepAwake.refresh()
    #expect(rig.sent.count == 2)
    #expect(rig.reports.count == 1)
  }

  @Test func standaloneRunReleasesItsLocalHoldWhenItReadsAPause() throws {
    let rig = try Rig(standalone: true)
    rig.replies = Array(repeating: .failure(AppConnectionUnavailable(text: "down")), count: 2)
    rig.keepAwake.refresh()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.keepAwake.managedID == nil)
    rig.snapshot = .success(EngineSnapshot(automationPaused: true))
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.first?.contains("still running") == true)
  }

  @Test func aPersistedStopEndsKeepAwakeWhenTheAppIsUnreachable() throws {
    let rig = try Rig()
    rig.replies = [.failure(AppConnectionUnavailable(text: "down"))]
    rig.snapshot = .success(EngineSnapshot(automationPaused: true))
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.count == 1)
  }

  @Test func aPersistedSingleHoldReleaseEndsKeepAwakeWhenTheAppIsUnreachable() throws {
    let rig = try Rig()
    rig.replies = [.failure(AppConnectionUnavailable(text: "down"))]
    rig.snapshot = .success(
      EngineSnapshot(released: [ReleasedHold(id: rig.managedID, at: rig.clock)]))
    rig.clock.addTimeInterval(60)
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.count == 1)
  }

  @Test func anOldOrUnrelatedPersistedReleaseKeepsTheLocalHold() throws {
    let rig = try Rig()
    rig.replies = [.failure(AppConnectionUnavailable(text: "down"))]
    rig.snapshot = .success(
      EngineSnapshot(released: [
        ReleasedHold(id: UUID(), at: rig.clock),
        ReleasedHold(
          id: rig.managedID, at: rig.clock.addingTimeInterval(-WakeEngine.releasedMaxAge - 1)),
      ]))
    rig.keepAwake.refresh()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 0)
  }

  @Test func anUnreachableAppWithoutAStopKeepsTheLocalHold() throws {
    let rig = try Rig()
    rig.replies = [.failure(AppConnectionUnavailable(text: "down"))]
    rig.clock.addTimeInterval(300)
    rig.keepAwake.refresh()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 0)
    #expect(rig.reports.isEmpty)
  }

  @Test func aQuittingAppIsRenewedWithOnceItAnswersAgain() throws {
    let rig = try Rig()
    rig.replies = [.success(unavailable), .success(unavailable)]
    rig.keepAwake.refresh()
    rig.second()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.assertions.held.count == 1)
    #expect(rig.assertions.releases == 0)
    #expect(rig.reports.isEmpty)
    rig.second()
    #expect(rig.sent.map(\.action) == [.renew, .renew, .renew])
    #expect(rig.keepAwake.managedID == rig.managedID)
    #expect(rig.keepAwake.keepingAwake)
  }

  @Test(arguments: [false, true])
  func aQuittingAppIsRegisteredWithOnceItAnswersAgain(standalone: Bool) throws {
    let rig = try Rig(standalone: standalone)
    let gone = ControlResponse(ok: false, message: "That hold has ended.")
    let fresh = UUID()
    let attempt: [Result<ControlResponse, any Error>] =
      standalone ? [.success(unavailable)] : [.success(gone), .success(unavailable)]
    rig.replies = attempt
    rig.keepAwake.refresh()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.assertions.held.count == 1)
    #expect(rig.assertions.releases == 0)
    #expect(rig.reports.isEmpty)
    rig.replies =
      (standalone ? [] : [.success(gone)])
      + [.success(ControlResponse(ok: true, id: fresh))]
    rig.second()
    let pass: [ControlAction] = standalone ? [.runner] : [.renew, .runner]
    #expect(rig.sent.map(\.action) == pass + pass)
    #expect(rig.keepAwake.managedID == fresh)
    #expect(rig.reports.isEmpty)
  }

  @Test func aQuittingAppWithASavedPauseEndsKeepAwake() throws {
    let rig = try Rig()
    rig.replies = [.success(unavailable)]
    rig.snapshot = .success(EngineSnapshot(automationPaused: true))
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.sent.map(\.action) == [.renew])
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.first?.contains("paused") == true)
  }

  @Test func aQuittingAppWithASavedReleaseOfThisHoldEndsKeepAwake() throws {
    let rig = try Rig()
    rig.replies = [.success(unavailable)]
    rig.snapshot = .success(
      EngineSnapshot(released: [ReleasedHold(id: rig.managedID, at: rig.clock)]))
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.sent.map(\.action) == [.renew])
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.first?.contains("released") == true)
  }

  @Test func aHoldSetAsideForTheUsersReturnIsWaitedFor() throws {
    let rig = try Rig()
    rig.replies = Array(repeating: .success(setAside), count: 3)
    for _ in 1...3 { rig.second() }
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.assertions.held.isEmpty)
    #expect(rig.assertions.releases == 1)
    #expect(rig.sent.map(\.action) == [.renew, .renew, .renew])
    #expect(rig.reports == [paused])
  }

  @Test(arguments: [false, true])
  func aLeaseThatRanOutWhileTheUserWasAwayIsWaitedFor(alreadyWaiting: Bool) throws {
    let rig = try Rig()
    let lapsed: [Result<ControlResponse, any Error>] = [.success(notFound), .success(refused)]
    rig.replies = (alreadyWaiting ? [.success(setAside)] : []) + lapsed + lapsed
    for _ in 1...(alreadyWaiting ? 3 : 2) { rig.second() }
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.keepAwake.managedID == rig.managedID)
    #expect(rig.assertions.held.isEmpty)
    #expect(rig.assertions.releases == 1)
    #expect(
      rig.sent.map(\.action)
        == (alreadyWaiting ? [.renew] : []) + [.renew, .runner, .renew, .runner])
    #expect(rig.reports == [paused])
  }

  @Test(arguments: [false, true])
  func aRenewOrRegisterThatSucceedsEndsTheWait(lapsed: Bool) throws {
    let rig = try Rig()
    let next = lapsed ? UUID() : rig.managedID
    rig.replies = [.success(setAside)]
    rig.second()
    #expect(rig.assertions.held.isEmpty)
    rig.replies =
      (lapsed ? [.success(notFound)] : []) + [.success(ControlResponse(ok: true, id: next))]
    rig.second()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.keepAwake.managedID == next)
    #expect(rig.assertions.held.count == 1)
    #expect(rig.reports == [paused])
  }

  @Test(arguments: [false, true])
  func aStopEndsKeepAwakeWithoutRegistering(waiting: Bool) throws {
    let rig = try Rig()
    if waiting {
      rig.replies = [.success(setAside)]
      rig.second()
      #expect(rig.keepAwake.keepingAwake)
    }
    rig.replies = [.success(refused)]
    rig.second()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.sent.allSatisfy { $0.action == .renew })
    #expect(rig.assertions.held.isEmpty)
    #expect(rig.reports.last?.hasPrefix("Keep-awake ended: Automation is paused.") == true)
    #expect(rig.reports.count == (waiting ? 2 : 1))
  }

  @Test func aReleaseEndsAWaitingRun() throws {
    let rig = try Rig()
    var released = notFound
    released.released = true
    rig.replies = [.success(setAside), .success(released)]
    rig.second()
    #expect(rig.keepAwake.keepingAwake)
    rig.second()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.sent.map(\.action) == [.renew, .renew])
    #expect(rig.reports.last?.contains("the hold was released") == true)
  }

  @Test(arguments: [false, true])
  func aWaitingRunChecksTheSavedStateWhileTheAppCantAnswer(unreachable: Bool) throws {
    let rig = try Rig()
    let silent: Result<ControlResponse, any Error> =
      unreachable ? .failure(AppConnectionUnavailable(text: "down")) : .success(unavailable)
    rig.replies = [.success(setAside), silent]
    rig.second()
    rig.second()
    #expect(rig.keepAwake.keepingAwake)
    #expect(rig.assertions.held.isEmpty)
    #expect(rig.reports == [paused])
    // The app that was keeping the hold aside quit, which saves the pause.
    rig.snapshot = .success(EngineSnapshot(automationPaused: true))
    rig.replies = [silent]
    rig.second()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.reports.last?.contains("automation is paused") == true)
  }

  @Test func aPowerLimitStillEndsAWaitingRun() throws {
    let rig = try Rig()
    rig.replies = [.success(setAside)]
    rig.second()
    #expect(rig.keepAwake.keepingAwake)
    rig.power = PowerState(lowPowerMode: true)
    rig.second()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.reports.count == 2)
    #expect(rig.sent.count == 1)
  }

  @Test func aRunThatHasWaitedNoLongerAsksForClosedLid() throws {
    let rig = try Rig(closedLid: true)
    let again: [Result<ControlResponse, any Error>] = [
      .success(notFound), .success(ControlResponse(ok: true, id: rig.managedID)),
    ]
    rig.replies = [.success(setAside)] + again + again
    for _ in 1...3 { rig.second() }
    let registered = rig.sent.filter { $0.action == .runner }
    #expect(registered.map(\.closedLid) == [false, false])
  }

  private var paused: String {
    "Keep-awake is paused until you return. The command is still running."
  }

  /// The app's answer to a renew while it keeps the hold for the user's return.
  private var setAside: ControlResponse {
    var response = refused
    response.setAside = true
    return response
  }

  private var refused: ControlResponse {
    ControlResponse(ok: false, message: "Automation is paused.", code: "automationPaused")
  }

  /// Worded unlike anything the runner could match on: only the code counts.
  private var notFound: ControlResponse {
    ControlResponse(ok: false, message: "Introuvable.", code: "holdNotFound")
  }

  private var unavailable: ControlResponse {
    ControlResponse(ok: false, message: "Dilated is quitting.", code: "unavailable")
  }

  @Test func anUnreadableStateFileIsReportedNotThrown() throws {
    let rig = try Rig()
    rig.replies = [.failure(AppConnectionUnavailable(text: "down"))]
    rig.snapshot = .failure(InputError("corrupt"))
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.reports.count == 1)
    #expect(rig.reports[0].contains("corrupt"))
  }

  @Test func aRefreshFailureIsReportedAndReleased() throws {
    let rig = try Rig()
    rig.assertions.failSynchronize = true
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.count == 1)
    #expect(rig.reports[0].contains("boom"))
  }

  @Test func lowPowerModeStillReleasesAndSaysWhy() throws {
    let rig = try Rig()
    rig.power = PowerState(lowPowerMode: true)
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports.count == 1)
    #expect(rig.sent.isEmpty)
  }

  @Test func theBatteryFloorStillReleases() throws {
    let rig = try Rig(floor: 20)
    rig.power = PowerState(onBattery: true, batteryPercent: 10)
    rig.keepAwake.refresh()
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 1)
    #expect(rig.reports[0].contains("battery"))
  }

  @Test func aHeldRunRenewsEveryTenSecondsInsideTheSameLease() throws {
    let rig = try Rig()
    try rig.saveHold()
    var renewedAt: [Int] = []
    for second in 1...31 {
      let before = rig.sent.count
      rig.second()
      if rig.sent.count > before { renewedAt.append(second) }
    }
    #expect(renewedAt == [1, 11, 21, 31])
    #expect(rig.sent.allSatisfy { $0.action == .renew && $0.duration == 30 })
    #expect(rig.keepAwake.keepingAwake)
  }

  @Test func aStopIsActedOnAtTheNextRefreshBetweenRenewals() throws {
    let rig = try Rig()
    try rig.saveHold()
    rig.second()
    rig.second()
    #expect(rig.sent.count == 1)
    rig.snapshot = .success(
      EngineSnapshot(released: [ReleasedHold(id: rig.managedID, at: rig.clock)]))
    rig.replies = [.success(ControlResponse(ok: false, message: "gone", released: true))]
    rig.second()
    #expect(rig.sent.count == 2)
    #expect(!rig.keepAwake.keepingAwake)
    #expect(rig.assertions.releases == 1)
  }

  @Test func aPauseIsActedOnAtTheNextRefreshEvenWithTheHoldStillSaved() throws {
    let rig = try Rig()
    try rig.saveHold()
    rig.second()
    var saved = try rig.snapshot.get()
    saved.automationPaused = true
    rig.snapshot = .success(saved)
    rig.replies = Array(repeating: .failure(AppConnectionUnavailable(text: "down")), count: 1)
    rig.second()
    #expect(rig.sent.count == 2)
    #expect(!rig.keepAwake.keepingAwake)
  }

  @Test func aRestartedAppIsRegisteredWithAtTheNextRefresh() throws {
    let rig = try Rig()
    try rig.saveHold()
    rig.second()
    // A new app drops runner holds when it loads, then saves.
    rig.snapshot = .success(EngineSnapshot())
    let fresh = UUID()
    rig.replies = [
      .success(ControlResponse(ok: false, message: "gone")),
      .success(ControlResponse(ok: true, id: fresh)),
    ]
    rig.second()
    #expect(rig.sent.map(\.action) == [.renew, .renew, .runner])
    #expect(rig.keepAwake.managedID == fresh)
  }

  @Test func aFailedRenewalIsRetriedAtTheNextRefresh() throws {
    let rig = try Rig()
    try rig.saveHold()
    rig.second()
    rig.replies = [.failure(AppConnectionUnavailable(text: "down"))]
    rig.clock.addTimeInterval(10)
    rig.keepAwake.refresh()
    rig.second()
    rig.second()
    #expect(rig.sent.count == 3)
  }

  @Test func aClockSetBackOrUnreadableStateRenewsAtOnce() throws {
    let rig = try Rig()
    try rig.saveHold()
    rig.second()
    rig.clock.addTimeInterval(-3600)
    rig.keepAwake.refresh()
    #expect(rig.sent.count == 2)
    rig.snapshot = .failure(InputError("corrupt"))
    rig.second()
    #expect(rig.sent.count == 3)
    #expect(rig.keepAwake.keepingAwake)
  }
}

/// `dilated run` against the app's own router and engine, on a hand-set clock.
@MainActor private final class Session {
  var clock = Date(timeIntervalSince1970: 1_000_000)
  var engine = WakeEngine()
  var sent: [ControlAction] = []
  var reply: ControlResponse?
  var reports: [String] = []
  let assertions = FakeAssertions()
  var keepAwake: RunKeepAwake!

  init() throws {
    var local = WakeEngine()
    _ = try local.start(source: .manual, label: "build", duration: nil, now: clock)
    let registered = ControlRouter.handle(
      ControlRequest(action: .runner, label: "build", duration: RunKeepAwake.leaseSeconds),
      engine: &engine, now: clock)
    keepAwake = RunKeepAwake(
      local: local, managedID: try #require(registered.id), label: "build", displayAwake: false,
      lowPowerOverride: false, assertions: assertions,
      environment: .init(
        now: { [unowned self] in clock }, readPower: { PowerState() },
        send: { [unowned self] request in
          sent.append(request.action)
          let response = ControlRouter.handle(request, engine: &engine, now: clock)
          reply = response
          return response
        },
        loadSnapshot: { [unowned self] in engine.snapshot },
        report: { [unowned self] in reports.append($0) }))
    try assertions.synchronize(holds: local.holds, now: clock)
  }

  func run(seconds: Int) {
    for _ in 0..<seconds {
      clock.addTimeInterval(1)
      engine.tick(now: clock)
      keepAwake.refresh()
    }
  }
}

@MainActor struct RunUserSwitchTests {
  /// The run keeps asking while the user is away, so its lease is kept and the same hold comes back.
  @Test(arguments: [5, 90])
  func keepAwakeComesBackWithTheUser(away: Int) throws {
    let session = try Session()
    let first = try #require(session.keepAwake.managedID)
    session.run(seconds: 2)
    session.engine.suspendForUserSwitch(capture: true, now: session.clock)
    session.run(seconds: away)
    #expect(session.keepAwake.keepingAwake)
    #expect(session.assertions.held.isEmpty)
    #expect(session.engine.holds.isEmpty)
    #expect(
      session.reports == [
        "Keep-awake is paused until you return. The command is still running."
      ])

    _ = session.engine.resumeAfterUserReturn(now: session.clock)
    session.run(seconds: 1)
    #expect(session.keepAwake.keepingAwake)
    #expect(session.assertions.held.count == 1)
    #expect(session.engine.holds.map(\.id) == [try #require(session.keepAwake.managedID)])
    #expect(session.keepAwake.managedID == first)
    #expect(session.reports.count == 1)
  }

  /// A run that couldn't ask for longer than its lease registers again once the user is back.
  @Test func aRunThatStoppedAskingWhileAwayRegistersAgain() throws {
    let session = try Session()
    let first = try #require(session.keepAwake.managedID)
    session.run(seconds: 2)
    session.engine.suspendForUserSwitch(capture: true, now: session.clock)
    session.run(seconds: 2)
    session.clock += 90
    session.run(seconds: 2)
    #expect(session.keepAwake.keepingAwake)
    _ = session.engine.resumeAfterUserReturn(now: session.clock)
    #expect(session.engine.holds.isEmpty)
    session.run(seconds: 1)
    #expect(session.keepAwake.keepingAwake)
    let second = try #require(session.keepAwake.managedID)
    #expect(second != first)
    #expect(session.engine.holds.map(\.id) == [second])
  }

  @Test(arguments: [5, 90])
  func aStopWhileAwayIsFinal(away: Int) throws {
    let session = try Session()
    session.run(seconds: 2)
    session.engine.suspendForUserSwitch(capture: true, now: session.clock)
    session.run(seconds: away)
    #expect(session.keepAwake.keepingAwake)
    session.engine.stopAll(now: session.clock)
    session.sent = []
    session.run(seconds: 2)
    // A plain pause, not a missing hold, so there's nothing to register again.
    #expect(session.reply?.code == "automationPaused")
    #expect(session.reply?.setAside == nil)
    #expect(session.sent == [.renew])
    #expect(!session.keepAwake.keepingAwake)
    #expect(session.assertions.held.isEmpty)
    _ = session.engine.resumeAfterUserReturn(now: session.clock)
    #expect(session.engine.holds.isEmpty)
  }

  @Test func withoutResumeOnReturnTheSwitchEndsKeepAwake() throws {
    let session = try Session()
    session.run(seconds: 2)
    session.engine.suspendForUserSwitch(capture: false, now: session.clock)
    session.run(seconds: 2)
    #expect(!session.keepAwake.keepingAwake)
    #expect(session.assertions.held.isEmpty)
    #expect(session.reports.count == 1)
    #expect(
      session.reports.first?.hasPrefix(
        "Keep-awake ended: \(WakeError.automationPaused.localizedDescription)") == true)
  }
}
