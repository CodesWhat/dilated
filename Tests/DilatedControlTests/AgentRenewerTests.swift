import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

/// The app: the real router over a real engine, with a clock the test moves.
private final class RenewerApp: @unchecked Sendable {
  private let lock = NSLock()
  private var engine = WakeEngine()
  private var clock = Date(timeIntervalSince1970: 1_800_000_000)
  private var log: [ControlRequest] = []
  var unavailable = false
  private var tries = 0

  var now: Date { lock.withLock { clock } }
  var attempts: Int { lock.withLock { tries } }
  var requests: [ControlRequest] { lock.withLock { log } }
  var renewCount: Int { requests.filter { $0.action == .renew }.count }
  var holdCount: Int {
    lock.withLock {
      engine.tick(now: clock)
      return engine.holds.count
    }
  }
  func advance(_ seconds: TimeInterval) { lock.withLock { clock.addTimeInterval(seconds) } }
  func stopAll() { lock.withLock { engine.stopAll(now: clock) } }
  func stopHolds() {
    lock.withLock {
      for hold in engine.userReturnRestoration?.holds ?? [] {
        engine.stop(id: hold.id, now: clock)
      }
    }
  }
  func switchUser() { lock.withLock { engine.suspendForUserSwitch(capture: true, now: clock) } }
  func userReturns() { lock.withLock { _ = engine.resumeAfterUserReturn(now: clock) } }
  func discardReturn() { lock.withLock { engine.discardUserReturnRestoration() } }

  func send(_ request: ControlRequest) throws -> ControlResponse {
    try lock.withLock {
      tries += 1
      if unavailable { throw AppConnectionUnavailable(text: "Start the app first") }
      log.append(request)
      return ControlRouter.handle(request, engine: &engine, now: clock)
    }
  }
}

/// Pids the test can kill, and a hand-driven timer and exit watch standing in for dispatch.
private final class RenewerWorld: @unchecked Sendable {
  private let lock = NSLock()
  private var alive: Set<Int32> = []
  private var exitHandler: (@Sendable () -> Void)?
  private var tickHandler: (@Sendable () -> Void)?
  private var interval: Duration?
  var tickInterval: Duration? { lock.withLock { interval } }
  var uid: uid_t = 501
  var owners: [Int32: uid_t] = [:]

  func spawn(_ pid: Int32) { lock.withLock { _ = alive.insert(pid) } }
  func kill(_ pid: Int32) {
    let handler = lock.withLock { () -> (@Sendable () -> Void)? in
      alive.remove(pid)
      return exitHandler
    }
    handler?()
  }

  var pids: AgentPIDs {
    AgentPIDs(
      startMicros: { pid in
        self.lock.withLock { self.alive.contains(pid) ? 7_000 + Int64(pid) : nil }
      },
      owner: { pid in self.lock.withLock { self.owners[pid] } },
      uid: { self.uid })
  }

  func makeTicker() -> @Sendable (Duration, @escaping @Sendable () -> Void) -> @Sendable () -> Void
  {
    { interval, handler in
      self.lock.withLock {
        self.interval = interval
        self.tickHandler = handler
      }
      return { self.lock.withLock { self.tickHandler = nil } }
    }
  }

  func makeOnExit()
    -> @Sendable (Int32, Int64, @escaping @Sendable () -> Void) -> @Sendable () -> Void
  {
    { _, _, handler in
      self.lock.withLock { self.exitHandler = handler }
      return { self.lock.withLock { self.exitHandler = nil } }
    }
  }

  var registered: Bool { lock.withLock { tickHandler != nil && exitHandler != nil } }
  func tick() { lock.withLock { tickHandler }?() }
}

private func settle(_ condition: () -> Bool) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: .seconds(60))
  while ContinuousClock.now < deadline {
    if condition() { return true }
    try? await Task.sleep(for: .milliseconds(5))
  }
  return condition()
}

private final class RenewerRig: @unchecked Sendable {
  let app = RenewerApp()
  let world = RenewerWorld()
  let directory: URL
  let agentPID: Int32 = 4242
  var agent = "claude"
  let spawned = SpawnLog()

  final class SpawnLog: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [(agent: String, run: String, pid: Int32)] = []
    var count: Int { lock.withLock { all.count } }
    func add(_ agent: String, _ run: String, _ pid: Int32) {
      lock.withLock { all.append((agent, run, pid)) }
    }
  }

  init(folders: TestFolders) {
    directory = folders.url("agent-renewer-")
    world.spawn(agentPID)
  }

  func lifecycle(spawning: Bool = false) -> AgentLifecycle {
    let app = app
    let world = world
    let spawned = spawned
    let spawner: @Sendable (AgentCommand, Int32) throws -> Int32 = { command, pid in
      spawned.add(command.agent, command.run, pid)
      let child = 5000 + Int32(spawned.count)
      world.spawn(child)
      return child
    }
    return AgentLifecycle(
      stateDirectory: directory, pids: world.pids, spawnRenewer: spawning ? spawner : nil
    ) { try app.send($0) }
  }

  func command(_ verb: AgentCommand.Verb, pid: Int32? = nil) -> AgentCommand {
    AgentCommand(verb: verb, agent: agent, run: "r1", json: false, pid: pid)
  }

  func renewer() -> AgentRenewer {
    let app = app
    return AgentRenewer(
      agent: agent, run: "r1", pid: agentPID, lifecycle: lifecycle(), pids: world.pids,
      now: { app.now }, ticker: world.makeTicker(), onExit: world.makeOnExit())
  }

  /// Runs the renewer on a task and waits until its timer and exit watch are registered.
  func start() async -> Task<AgentRenewer.Exit, Never> {
    let task = Task { await self.renewer().run() }
    _ = await settle { self.world.registered }
    return task
  }

  /// The next tick, however long the renewer's timer is set to.
  func tickOnInterval() async {
    app.advance(TimeInterval(world.tickInterval?.components.seconds ?? 0))
    let attempts = app.attempts
    world.tick()
    _ = await settle { self.app.attempts > attempts }
  }

  func waitForTimer(_ interval: Duration) async -> Bool {
    await settle { self.world.registered && self.world.tickInterval == interval }
  }

  func tickAndWait(renewals expected: Int) async -> Bool {
    app.advance(120)
    world.tick()
    return await settle { self.app.renewCount == expected }
  }
}

struct AgentRenewerTests {
  private let folders = TestFolders()

  @Test func renewsEveryTwoMinutesWhileThePidIsAlive() async throws {
    let rig = RenewerRig(folders: folders)
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    #expect(rig.world.tickInterval == .seconds(120))
    #expect(AgentRenewer.interval == .seconds(120))
    for expected in 1...3 {
      #expect(await rig.tickAndWait(renewals: expected))
    }
    #expect(rig.app.holdCount == 1)
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .agentExited)
  }

  @Test func interruptedHookTurnEventuallyStopsEvenWhileClaudeLives() async throws {
    let rig = RenewerRig(folders: folders)
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    _ = try await rig.lifecycle().run(begin, now: rig.app.now)
    let task = await rig.start()
    for expected in 1...29 {
      #expect(await rig.tickAndWait(renewals: expected))
    }
    #expect(rig.app.holdCount == 1)
    rig.app.advance(120)
    rig.world.tick()
    #expect(await settle { !rig.world.registered })
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .holdEnded)
    rig.app.advance(AgentLifecycle.leaseSeconds)
    #expect(rig.app.holdCount == 0)
  }

  /// The desktop app's server outlives every turn, and a cancelled one reports nothing.
  @Test func antigravityStopsRenewingAfterThirtyQuietMinutesWhileItsProcessLives() async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = "antigravity"
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    _ = try await rig.lifecycle().run(begin, now: rig.app.now)
    let task = await rig.start()
    for expected in 1...14 {
      #expect(await rig.tickAndWait(renewals: expected))
    }
    rig.app.advance(120)
    rig.world.tick()
    #expect(await settle { !rig.world.registered })
    // Ends a renewer that wrongly carried on, so the test fails instead of hanging.
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .holdEnded)
    #expect(rig.app.renewCount == 14)
    // The last renewal was at 28 minutes, so its lease runs to 38.
    rig.app.advance(479)
    #expect(rig.app.holdCount == 1)
    rig.app.advance(1)
    #expect(rig.app.holdCount == 0)
  }

  @Test func antigravityRenewerStopsAndKeepsTheRecordWhenTheHoldIsEnded() async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = "antigravity"
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    _ = try await rig.lifecycle().run(begin, now: rig.app.now)
    let task = await rig.start()
    rig.app.stopAll()
    rig.app.advance(120)
    rig.world.tick()
    #expect(await settle { !rig.world.registered })
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .holdEnded)
    #expect(rig.lifecycle().currentRecord(for: rig.command(.renew))?.ended == true)
  }

  @Test func toolHookRestartsAnExpiredRenewerBeforeTheLeaseLapses() async throws {
    let rig = RenewerRig(folders: folders)
    let lifecycle = rig.lifecycle(spawning: true)
    let begin = try ClaudeHookInput.command(
      data: Data(#"{"session_id":"r1","hook_event_name":"UserPromptSubmit"}"#.utf8),
      pid: rig.agentPID)
    _ = try await lifecycle.run(begin, now: rig.app.now)
    let task = await rig.start()
    for expected in 1...29 {
      #expect(await rig.tickAndWait(renewals: expected))
    }
    rig.app.advance(120)
    rig.world.tick()
    #expect(await settle { !rig.world.registered })
    #expect(await task.value == .holdEnded)
    rig.world.kill(5001)
    #expect(rig.app.holdCount == 1)
    let hook = try ClaudeHookInput.command(
      data: Data(#"{"session_id":"r1","hook_event_name":"PreToolUse"}"#.utf8), pid: rig.agentPID)
    #expect(hook.pid == rig.agentPID)
    #expect(try await lifecycle.run(hook, now: rig.app.now).ok)
    #expect(rig.spawned.count == 2)
  }

  @Test func realHookActivityExtendsTheQuietTurnWindow() async throws {
    let rig = RenewerRig(folders: folders)
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    _ = try await rig.lifecycle().run(begin, now: rig.app.now)
    let task = await rig.start()
    for expected in 1...20 {
      #expect(await rig.tickAndWait(renewals: expected))
    }
    var hook = rig.command(.renew)
    hook.decidedByHook = true
    #expect(try await rig.lifecycle().run(hook, now: rig.app.now).ok)
    for expected in 22...41 {
      #expect(await rig.tickAndWait(renewals: expected))
    }
    #expect(rig.app.holdCount == 1)
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .agentExited)
  }

  @Test(arguments: [false, true])
  func anOlderAntigravityReportKeepsTheLaterQuietDeadline(setAside: Bool) async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = "antigravity"
    let lifecycle = rig.lifecycle()
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    let started = try await lifecycle.run(begin, now: rig.app.now, hookReportUptime: 1)
    try #require(started.ok)
    rig.app.advance(10)
    let older = rig.app.now
    rig.app.advance(10)
    let newer = rig.app.now
    if setAside { rig.app.switchUser() }

    var report = rig.command(.renew)
    report.decidedByHook = true
    let latest = try await lifecycle.run(report, now: newer, hookReportUptime: 3)
    #expect(latest.ok == !setAside && (latest.setAside == true) == setAside)
    #expect(lifecycle.currentRecord(for: report)?.hookRenewUntil == newer + 1800)

    let late = try await lifecycle.run(report, now: older, hookReportUptime: 2)
    #expect(late.ok == !setAside && (late.setAside == true) == setAside)
    #expect(lifecycle.currentRecord(for: report)?.hookRenewUntil == newer + 1800)
    #expect(lifecycle.currentRecord(for: report)?.hookReportUptime == 3)
  }

  @Test(arguments: [false, true], [false, true])
  func aNewAntigravityReportResetsTheQuietDeadlineAfterClockRollback(
    setAside: Bool, legacy: Bool
  ) async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = "antigravity"
    let lifecycle = rig.lifecycle()
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    let started = try await lifecycle.run(begin, now: rig.app.now, hookReportUptime: 1)
    try #require(started.ok)
    if legacy {
      var record = try #require(lifecycle.currentRecord(for: begin))
      record.hookReportUptime = nil
      let file = lifecycle.directory.appendingPathComponent("antigravity.r1.json")
      try PrivateFile.write(WireJSON.encode(record), to: file)
    }
    rig.app.advance(-3540)
    let corrected = rig.app.now
    if setAside { rig.app.switchUser() }

    var report = rig.command(.renew)
    report.decidedByHook = true
    let renewed = try await lifecycle.run(report, now: corrected, hookReportUptime: 2)
    #expect(renewed.ok == !setAside && (renewed.setAside == true) == setAside)
    let quiet = AgentLifecycle.hookQuietSeconds(for: rig.agent)
    #expect(lifecycle.currentRecord(for: report)?.hookRenewUntil == corrected + quiet)

    let poll = rig.command(.renew)
    // Keep the lease current up to the cutoff and ensure background polls don't change it.
    for _ in 0..<3 {
      rig.app.advance(480)
      let response = try await lifecycle.run(poll, now: rig.app.now)
      #expect(response.ok == !setAside && (response.setAside == true) == setAside)
    }
    #expect(lifecycle.currentRecord(for: report)?.hookReportUptime == 2)
    #expect(lifecycle.currentRecord(for: report)?.hookRenewUntil == corrected + quiet)
    rig.app.advance(quiet - 1440)
    let attempts = rig.app.attempts
    let expired = try await lifecycle.run(poll, now: rig.app.now)
    #expect(expired.code == WakeError.holdNotFound.rawValue)
    #expect(rig.app.attempts == attempts)
  }

  @Test func stopsRenewingOnceEndRemovesTheRecord() async throws {
    let rig = RenewerRig(folders: folders)
    let lifecycle = rig.lifecycle()
    _ = try await lifecycle.run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    #expect(await rig.tickAndWait(renewals: 1))
    _ = try await lifecycle.run(rig.command(.end), now: rig.app.now)
    rig.app.advance(120)
    rig.world.tick()
    #expect(await task.value == .recordGone)
    #expect(rig.app.renewCount == 1)
    #expect(rig.app.holdCount == 0)
  }

  @Test func stopsRenewingOnceThePidExits() async throws {
    let rig = RenewerRig(folders: folders)
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    #expect(await rig.tickAndWait(renewals: 1))
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .agentExited)
    #expect(rig.app.renewCount == 1)
  }

  @Test func aTickAfterTheAgentVanishedRenewsNothing() async throws {
    let rig = RenewerRig(folders: folders)
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    // The pid is gone and a tick lands before the exit event does.
    rig.world.kill(rig.agentPID)
    rig.world.tick()
    #expect(await task.value == .agentExited)
    #expect(rig.app.renewCount == 0)
  }

  /// The renewer keeps the hold from lapsing however long the user is away, and no longer.
  @Test(arguments: ["claude", "antigravity"], [true, false])
  func aLongUserSwitchKeepsTheHoldOnlyWhileTheRenewerRuns(
    _ agent: String, killed: Bool
  ) async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = agent
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    let start = rig.app.now
    _ = try await rig.lifecycle().run(begin, now: start)
    let task = await rig.start()
    rig.app.switchUser()
    #expect(await rig.tickAndWait(renewals: 1))
    #expect(await rig.waitForTimer(AgentRenewer.setAsideInterval))
    while rig.world.registered, rig.app.now < start.addingTimeInterval(25 * 60) {
      await rig.tickOnInterval()
    }
    #expect(rig.app.holdCount == 0)
    if killed {
      rig.world.kill(rig.agentPID)
      #expect(await task.value == .agentExited)
      rig.app.advance(AgentLifecycle.leaseSeconds)
    }
    rig.app.userReturns()
    #expect(rig.app.holdCount == (killed ? 0 : 1))
    guard !killed else { return }
    await rig.tickOnInterval()
    #expect(await settle { rig.world.tickInterval == AgentRenewer.interval })
    #expect(rig.app.holdCount == 1)
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .agentExited)
  }

  /// A hook's word while the user is away counts as it does otherwise, so the renewer goes on past
  /// its quiet limit. Its own polls don't count.
  @Test(arguments: [true, false])
  func onlyHookWordKeepsTheRenewerGoingThroughALongUserSwitch(reporting: Bool) async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = "antigravity"
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    let start = rig.app.now
    _ = try await rig.lifecycle().run(begin, now: start)
    let task = await rig.start()
    rig.app.switchUser()
    #expect(await rig.tickAndWait(renewals: 1))
    #expect(await rig.waitForTimer(AgentRenewer.setAsideInterval))
    var lastWord = start
    while rig.world.registered, rig.app.now < start.addingTimeInterval(45 * 60) {
      if reporting, rig.app.now.timeIntervalSince(lastWord) >= 300 {
        lastWord = rig.app.now
        let before = try #require(rig.lifecycle().currentRecord(for: begin))
        var word = begin
        word.continuesTurn = true
        let response = try await rig.lifecycle().run(word, now: lastWord)
        #expect(!response.ok && response.setAside == true)
        #expect(response.code == WakeError.automationPaused.rawValue)
        let after = try #require(rig.lifecycle().currentRecord(for: begin))
        #expect(
          after.hookRenewUntil
            == lastWord.addingTimeInterval(AgentLifecycle.hookQuietSeconds(for: rig.agent)))
        #expect(after.lastRenew == before.lastRenew && after.ended == before.ended)
      }
      rig.app.advance(10)
      let attempts = rig.app.attempts
      rig.world.tick()
      _ = await settle { rig.app.attempts > attempts || !rig.world.registered }
    }
    guard reporting else {
      #expect(!rig.world.registered)
      // A renewer that wrongly goes on would never finish on its own.
      rig.world.kill(rig.agentPID)
      #expect(await task.value == .holdEnded)
      let quiet = rig.app.now.timeIntervalSince(start)
      #expect(quiet >= 30 * 60 && quiet <= 30 * 60 + 10)
      return
    }
    #expect(rig.world.registered)
    rig.app.userReturns()
    #expect(rig.app.holdCount == 1)
    await rig.tickOnInterval()
    #expect(await settle { rig.world.tickInterval == AgentRenewer.interval })
    // Longer than the lease, so only the renewer can have kept it.
    for _ in 1...8 { await rig.tickOnInterval() }
    #expect(rig.app.holdCount == 1)
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .agentExited)
  }

  enum Gone: CaseIterable { case discarded, stopped }

  /// The user may be back just before the lease ends, with the turn still in one long step.
  @Test(arguments: ["claude", "antigravity"])
  func theRenewerSavesAHoldThatComesBackNearItsDeadline(_ agent: String) async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = agent
    var begin = rig.command(.begin)
    begin.decidedByHook = true
    let start = rig.app.now
    _ = try await rig.lifecycle().run(begin, now: start)
    let task = await rig.start()
    // The lease now ends 720 seconds in.
    #expect(await rig.tickAndWait(renewals: 1))
    rig.app.switchUser()
    #expect(await rig.tickAndWait(renewals: 2))
    #expect(await rig.waitForTimer(AgentRenewer.setAsideInterval))
    // A wrongly ended renewer has no timer left, so don't wait on it.
    while rig.world.registered,
      rig.app.now.addingTimeInterval(
        TimeInterval(rig.world.tickInterval?.components.seconds ?? 0))
        <= start.addingTimeInterval(690)
    {
      await rig.tickOnInterval()
    }
    #expect(rig.app.holdCount == 0)
    rig.app.userReturns()
    #expect(rig.app.holdCount == 1)
    await rig.tickOnInterval()
    #expect(await settle { rig.world.tickInterval == AgentRenewer.interval })
    // Past the end the lease had when the user left.
    for _ in 1...3 { await rig.tickOnInterval() }
    #expect(rig.app.holdCount == 1)
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .agentExited)
  }

  @Test(arguments: ["claude", "antigravity"], Gone.allCases)
  func theRenewerStopsAtAUserSwitchThatWontBringItsHoldBack(
    _ agent: String, _ gone: Gone
  ) async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = agent
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    rig.app.switchUser()
    #expect(await rig.tickAndWait(renewals: 1))
    // It waits for the return: another renewal follows on the short timer.
    #expect(await rig.waitForTimer(AgentRenewer.setAsideInterval))
    await rig.tickOnInterval()
    #expect(rig.app.renewCount == 2)
    switch gone {
    case .discarded: rig.app.discardReturn()
    case .stopped: rig.app.stopHolds()
    }
    await rig.tickOnInterval()
    #expect(rig.app.renewCount == 3)
    #expect(await task.value == .holdEnded)
  }

  /// Past its own end a set-aside hold can't come back, so there's nothing left to wait for.
  @Test(arguments: ["claude", "antigravity"])
  func theRenewerExitsOnceASetAsideHoldHasRunOut(_ agent: String) async throws {
    let rig = RenewerRig(folders: folders)
    rig.agent = agent
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    rig.app.switchUser()
    #expect(await rig.tickAndWait(renewals: 1))
    #expect(await rig.waitForTimer(AgentRenewer.setAsideInterval))
    rig.app.advance(AgentLifecycle.leaseSeconds)
    rig.world.tick()
    #expect(await settle { !rig.world.registered })
    // Ends a renewer that wrongly carried on, so the test fails instead of hanging.
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .holdEnded)
  }

  @Test func exitsWhenTheHoldIsNotFound() async throws {
    let rig = RenewerRig(folders: folders)
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    // Past the TTL the app has dropped the hold, so the renew comes back not-found.
    rig.app.advance(601)
    rig.world.tick()
    #expect(await task.value == .holdEnded)
    #expect(rig.app.requests.filter { $0.action == .lease }.count == 1)
    #expect(rig.app.holdCount == 0)
  }

  @Test func exitsWhenAutomationIsPausedAndCreatesNothing() async throws {
    let rig = RenewerRig(folders: folders)
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    rig.app.stopAll()
    rig.world.tick()
    #expect(await task.value == .holdEnded)
    #expect(rig.app.holdCount == 0)
    #expect(rig.app.requests.filter { $0.action == .lease }.count == 1)
  }

  @Test func exitsAfterTheAppIsUnavailableTwiceInARow() async throws {
    let rig = RenewerRig(folders: folders)
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    let base = rig.app.attempts
    rig.app.unavailable = true
    rig.world.tick()
    // One miss is tolerated, and a success in between resets the count.
    #expect(await settle { rig.app.attempts == base + 1 })
    rig.app.unavailable = false
    #expect(await rig.tickAndWait(renewals: 1))
    rig.app.unavailable = true
    rig.world.tick()
    #expect(await settle { rig.app.attempts == base + 3 })
    rig.world.tick()
    #expect(await task.value == .appUnavailable)
  }

  @Test func noSecondRenewerOnADuplicateBegin() async throws {
    let rig = RenewerRig(folders: folders)
    let lifecycle = rig.lifecycle(spawning: true)
    let begin = rig.command(.begin, pid: rig.agentPID)
    let first = try await lifecycle.run(begin, now: rig.app.now)
    let second = try await lifecycle.run(begin, now: rig.app.now)
    #expect(first.ok && second.ok && first.id == second.id)
    #expect(rig.spawned.count == 1)
    let record = try #require(lifecycle.currentRecord(for: begin))
    #expect(record.renewerPID == 5001 && record.renewerStartMicros == 7_000 + 5001)
    // A renew keeps the renewer on the record.
    _ = try await lifecycle.run(rig.command(.renew), now: rig.app.now)
    #expect(lifecycle.currentRecord(for: begin)?.renewerPID == 5001)
    // Once the recorded renewer is gone, the next begin starts a replacement.
    rig.world.kill(5001)
    _ = try await lifecycle.run(begin, now: rig.app.now)
    #expect(rig.spawned.count == 2)
    #expect(lifecycle.currentRecord(for: begin)?.renewerPID == 5002)
  }

  @Test func beginWithoutAPidStartsNoRenewer() async throws {
    let rig = RenewerRig(folders: folders)
    let lifecycle = rig.lifecycle(spawning: true)
    _ = try await lifecycle.run(rig.command(.begin), now: rig.app.now)
    #expect(rig.spawned.count == 0)
    #expect(lifecycle.currentRecord(for: rig.command(.begin))?.renewerPID == nil)
  }

  @Test func theLeaseLapsesWithinOneTTLAfterTheAgentIsKilled() async throws {
    let rig = RenewerRig(folders: folders)
    _ = try await rig.lifecycle().run(rig.command(.begin), now: rig.app.now)
    let task = await rig.start()
    for expected in 1...5 { #expect(await rig.tickAndWait(renewals: expected)) }
    #expect(rig.app.holdCount == 1)
    // SIGKILL: no hook runs, so only the exit watch tells the renewer.
    rig.world.kill(rig.agentPID)
    #expect(await task.value == .agentExited)
    rig.app.advance(AgentLifecycle.leaseSeconds - 1)
    #expect(rig.app.holdCount == 1)
    rig.app.advance(2)
    #expect(rig.app.holdCount == 0)
  }

  @Test func pidValidationRejectsBadInput() throws {
    let world = RenewerWorld()
    world.owners = [4242: 501, 777: 0, 888: 502]
    let pids = world.pids
    func parse(_ pid: String) throws -> AgentCommand {
      try AgentCommand.parse(
        ["agent", "begin", "--agent", "claude", "--run", "r1", "--pid", pid], pids: pids)
    }
    #expect(try parse("4242").pid == 4242)
    for bad in [
      "", "abc", "12a", "-5", "+5", " 42", "4.2", "0", "00", "1", "01", "99999999999",
      "4294967296", "777", "888", "31337",
    ] {
      #expect(throws: (any Error).self) { try parse(bad) }
    }
    #expect(throws: (any Error).self) {
      try AgentCommand.parse(
        ["agent", "begin", "--agent", "a", "--run", "r", "--pid", "4242", "--pid", "4242"],
        pids: pids)
    }
    #expect(throws: (any Error).self) {
      try AgentCommand.parse(
        ["agent", "begin", "--agent", "a", "--run", "r", "--pid"], pids: pids)
    }
    for verb in ["renew", "end"] {
      #expect(throws: (any Error).self) {
        try AgentCommand.parse(
          ["agent", verb, "--agent", "a", "--run", "r", "--pid", "4242"], pids: pids)
      }
    }
    // The real process table: this process is ours, pid 1 is launchd's.
    let mine = try AgentCommand.parse(
      ["agent", "begin", "--agent", "a", "--run", "r", "--pid", String(getpid())])
    #expect(mine.pid == getpid())
    #expect(throws: (any Error).self) {
      try AgentCommand.parse(["agent", "begin", "--agent", "a", "--run", "r", "--pid", "1"])
    }
  }

  @Test func theHiddenRenewerCommandParsesAndStaysOutOfHelp() throws {
    let arguments = AgentRenewerCommand.arguments(agent: "claude", run: "r1", pid: 4242)
    #expect(AgentRenewerCommand.matches(arguments))
    let launch = try AgentRenewerCommand.parse(arguments)
    #expect(launch.agent == "claude" && launch.run == "r1" && launch.pid == 4242)
    #expect(throws: (any Error).self) {
      try AgentRenewerCommand.parse(["agent", "_renew", "--agent", "a", "--run", "r", "--pid", "1"])
    }
    #expect(throws: (any Error).self) { try AgentRenewerCommand.parse(["agent", "_renew"]) }
    #expect(!AgentRenewerCommand.matches(["agent", "begin", "--agent", "a", "--run", "r"]))
    #expect(throws: (any Error).self) { try AgentCommand.parse(arguments) }
  }
}
