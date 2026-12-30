import Foundation
import Testing

@testable import DilatedCore

private func makeStore(_ folders: TestFolders) -> ClosedLidMarkerStore {
  ClosedLidMarkerStore(directory: folders.url("lid-heartbeat-"))
}

private func marker(_ generation: UUID, pid: Int32, start: Int64) -> ClosedLidSessionMarker {
  ClosedLidSessionMarker(
    pid: pid, processStartMicros: start, generation: generation, enabledAt: Date())
}

private let safeEnvironment: @Sendable () -> ClosedLidEnvironment = {
  ClosedLidEnvironment(powerSource: .ac, thermal: .nominal, lidClosed: false)
}

private let enableRequest = HelperRequest(
  action: .enable, policy: .init())

/// Records calls and holds a sleep-disabled flag the test can flip from outside.
private actor FakePower: ClosedLidPowerControlling {
  private var disabled = false
  private(set) var calls: [Bool] = []
  func setSleepDisabled(_ value: Bool) async throws -> ClosedLidReadback {
    calls.append(value)
    disabled = value
    return await readback()
  }
  func readback() async -> ClosedLidReadback {
    ClosedLidReadback(effectiveDisabled: disabled, storedDisabled: disabled)
  }
  func sleep() async throws {}
  func revertExternally() { disabled = false }
}

private final class Tally: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  var count: Int { lock.withLock { value } }
  func add() { lock.withLock { value += 1 } }
}

private final class MutableClock: @unchecked Sendable {
  private let lock = NSLock()
  private var current = Date(timeIntervalSince1970: 1_800_000_000)
  var now: Date { lock.withLock { current } }
  func advance(_ seconds: TimeInterval) { lock.withLock { current += seconds } }
}

/// A monotonic clock the test advances by hand.
private final class ManualMonotonic: @unchecked Sendable {
  private let lock = NSLock()
  private var current = Duration.zero
  var now: Duration { lock.withLock { current } }
  func advance(_ duration: Duration) { lock.withLock { current += duration } }
}

/// Stands in for the poll timer: the test fires each poll itself, in lockstep with the clock
/// and the heartbeat, so no real elapsed time decides anything.
private final class ManualTicks: @unchecked Sendable {
  private let lock = NSLock()
  private var handler: (@Sendable () -> Void)?
  var ticker: @Sendable (Duration, @escaping @Sendable () -> Void) -> @Sendable () -> Void {
    { [self] _, handler in
      lock.withLock { self.handler = handler }
      return { [self] in lock.withLock { self.handler = nil } }
    }
  }
  /// Waits (by yielding, not by time) until `run()` has registered its poll.
  func waitUntilArmed() async {
    while lock.withLock({ handler == nil }) { await Task.yield() }
  }
  func fire() { lock.withLock { handler }?() }
}

/// The heartbeat as the watchdog last read it, so a test can wait for one it hasn't seen.
private final class LastRead: @unchecked Sendable {
  private let lock = NSLock()
  private var value: String?
  var text: String? { lock.withLock { value } }
  func record(_ read: String?) -> String? {
    lock.withLock { value = read }
    return read
  }
}

/// The number on a fully written line, or nil for a missing or half written one.
private func beatNumber(_ line: String?) -> Int? {
  guard let line, line.hasSuffix("\n") else { return nil }
  return Int(line.dropLast())
}

private func isStopped(_ pid: Int32) -> Bool {
  var info = proc_bsdinfo()
  let size = Int32(MemoryLayout<proc_bsdinfo>.size)
  return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size && info.pbi_status == SSTOP
}

/// Waits until `condition` holds. The limit only bounds a broken run, so it's far longer than a
/// busy Mac needs.
private func eventually(_ what: Comment, _ condition: () -> Bool) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(90))
  while !condition() {
    try #require(ContinuousClock.now < deadline, what)
    try await Task.sleep(for: .milliseconds(10))
  }
}

private func watchdog(
  _ generation: UUID, store: ClosedLidMarkerStore, power: FakePower, pid: Int32, start: Int64,
  timeout: Duration = .milliseconds(300), pollInterval: Duration = .milliseconds(20),
  monotonic: @escaping @Sendable () -> Duration = ClosedLidWatchdog.suspendingNow,
  ticker: @escaping @Sendable (Duration, @escaping @Sendable () -> Void) -> @Sendable () -> Void =
    ClosedLidWatchdog.timerTicker,
  readHeartbeat: (@Sendable () -> String?)? = nil
) -> ClosedLidWatchdog {
  ClosedLidWatchdog(
    generation: generation, pollInterval: pollInterval,
    readMarker: { store.read() },
    onExit: { handler in
      ProcessExit.register(pid: pid, startMicros: start, handler: handler)
    },
    power: power, clearMarker: { store.clear(generation: generation) },
    readHeartbeat: readHeartbeat ?? { store.readHeartbeat() }, heartbeatTimeout: timeout,
    monotonic: monotonic, ticker: ticker)
}

struct ClosedLidHeartbeatTests {
  private let folders = TestFolders()

  @Test func aHeartbeatThatStopsChangingRevertsWithoutKillingTheApp() async throws {
    let store = makeStore(folders)
    let generation = UUID()
    // A live pid with a matching start time: only the stall can trigger the revert.
    let start = try #require(ProcessStartTime.micros(pid: getpid()))
    try store.write(marker(generation, pid: getpid(), start: start))
    store.writeHeartbeat(generation: generation, count: 1, at: Date())
    let power = FakePower()
    let clock = ManualMonotonic()
    let ticks = ManualTicks()
    let dog = watchdog(
      generation, store: store, power: power, pid: getpid(), start: start,
      monotonic: { clock.now }, ticker: ticks.ticker)
    let outcome = Task { await dog.run() }
    await ticks.waitUntilArmed()
    clock.advance(.milliseconds(299))
    ticks.fire()
    clock.advance(.milliseconds(1))
    ticks.fire()
    #expect(await outcome.value == .reverted)
    #expect(await power.calls == [false])
    #expect(store.read() == nil)
  }

  @Test func aHeartbeatThatKeepsChangingNeverReverts() async throws {
    let store = makeStore(folders)
    let generation = UUID()
    let start = try #require(ProcessStartTime.micros(pid: getpid()))
    try store.write(marker(generation, pid: getpid(), start: start))
    store.writeHeartbeat(generation: generation, count: 0, at: Date())
    let power = FakePower()
    let clock = ManualMonotonic()
    let ticks = ManualTicks()
    let dog = watchdog(
      generation, store: store, power: power, pid: getpid(), start: start,
      monotonic: { clock.now }, ticker: ticks.ticker)
    let outcome = Task { await dog.run() }
    await ticks.waitUntilArmed()
    // Three times the timeout, wall-clock field frozen: only the count moves.
    let frozen = Date(timeIntervalSince1970: 1_800_000_000)
    for count in 1...45 {
      store.writeHeartbeat(generation: generation, count: UInt64(count), at: frozen)
      clock.advance(.milliseconds(20))
      ticks.fire()
    }
    #expect(await power.calls.isEmpty)
    store.clear(generation: generation)
    ticks.fire()
    #expect(await outcome.value == .markerGone)
    #expect(await power.calls.isEmpty)
  }

  @Test func aFutureTimestampAloneDoesNotRevert() async throws {
    let store = makeStore(folders)
    let generation = UUID()
    let start = try #require(ProcessStartTime.micros(pid: getpid()))
    try store.write(marker(generation, pid: getpid(), start: start))
    let power = FakePower()
    let clock = ManualMonotonic()
    let ticks = ManualTicks()
    let dog = watchdog(
      generation, store: store, power: power, pid: getpid(), start: start,
      monotonic: { clock.now }, ticker: ticks.ticker)
    let outcome = Task { await dog.run() }
    await ticks.waitUntilArmed()
    for count in 1...30 {
      store.writeHeartbeat(
        generation: generation, count: UInt64(count),
        at: Date(timeIntervalSinceNow: 86_400 * 365))
      clock.advance(.milliseconds(20))
      ticks.fire()
    }
    #expect(await power.calls.isEmpty)
    store.clear(generation: generation)
    ticks.fire()
    #expect(await outcome.value == .markerGone)
  }

  @Test func theGuardBeatsWhileActiveAndStopsAfterTheSessionEnds() async throws {
    let store = makeStore(folders)
    let clock = MutableClock()
    let guardian = ClosedLidSessionGuard(
      power: FakePower(), store: store, now: { clock.now }, heartbeatInterval: 10)
    await guardian.beat()
    #expect(store.readHeartbeat() == nil)
    _ = try await guardian.setSleepDisabled(true)
    let first = try #require(store.readHeartbeat())
    clock.advance(5)
    await guardian.beat()
    #expect(store.readHeartbeat() == first)
    clock.advance(6)
    await guardian.beat()
    let second = try #require(store.readHeartbeat())
    #expect(second != first)
    _ = try await guardian.setSleepDisabled(false)
    #expect(store.readHeartbeat() == nil)
    clock.advance(60)
    await guardian.beat()
    #expect(store.readHeartbeat() == nil)
  }

  @Test func theServiceBeatsOnItsTickOnlyWhileTheLeaseIsActive() async throws {
    let beats = Tally()
    let service = ClosedLidService(
      power: FakePower(), environment: safeEnvironment, clock: { 0 }, buildIdentity: "test",
      heartbeat: { beats.add() })
    await service.start()
    await service.tick()
    #expect(beats.count == 0)
    let owner = UUID()
    let reply = await service.handle(enableRequest, owner: owner)
    #expect(reply.ok)
    await service.tick()
    await service.tick()
    #expect(beats.count >= 2)
    let disable = HelperRequest(
      action: .disable,
      leaseID: reply.state?.leaseID)
    _ = await service.handle(disable, owner: owner)
    let before = beats.count
    await service.tick()
    await service.tick()
    #expect(beats.count == before)
  }

  @Test func resumingAfterAHangRevertEndsTheSessionWithoutReEnabling() async throws {
    let store = makeStore(folders)
    let power = FakePower()
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    let service = ClosedLidService(
      power: guardian, environment: safeEnvironment, clock: { 0 }, buildIdentity: "test",
      heartbeat: { await guardian.beat() })
    await service.start()
    let owner = UUID()
    let reply = await service.handle(enableRequest, owner: owner)
    #expect(reply.ok)
    let generation = try #require(store.read()?.generation)
    #expect(store.readHeartbeat() != nil)
    // The watchdog reverted while the app was hung.
    await power.revertExternally()
    store.clear(generation: generation)
    store.clearHeartbeat()
    await service.tick()
    #expect(store.read() == nil)
    #expect(await power.readback().confirmedDisabled)
    #expect(await power.calls.filter { $0 }.count == 1)
    let status = await service.handle(
      HelperRequest(action: .status),
      owner: owner)
    #expect(status.state?.enabled == false)
    #expect(status.state?.stopReason == .leaseExpired)
    #expect(status.state?.phase == .off)
  }

  @Test func aRealStoppedAppProcessIsRevertedByItsStalledHeartbeat() async throws {
    let store = makeStore(folders)
    let generation = UUID()
    try FileManager.default.createDirectory(
      at: store.file.deletingLastPathComponent(), withIntermediateDirectories: true)
    // A stand-in app: a shell loop that keeps rewriting the heartbeat file.
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sh")
    child.arguments = [
      // Renamed into place, so a read never lands on a truncated, empty file.
      "-c",
      "i=0; while true; do i=$((i+1)); echo $i > \"$1.next\"; mv -f \"$1.next\" \"$1\"; sleep 0.05; done",
      "sh", store.heartbeatFile.path,
    ]
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    try child.run()
    let pid = child.processIdentifier
    defer {
      kill(pid, SIGCONT)
      if child.isRunning { child.terminate() }
    }
    let start = try #require(ProcessStartTime.micros(pid: pid))
    try store.write(marker(generation, pid: pid, start: start))
    let power = FakePower()
    let clock = ManualMonotonic()
    let ticks = ManualTicks()
    let seen = LastRead()
    // The timeout runs on the manual clock, so a child starved of CPU can't look stalled.
    let dog = watchdog(
      generation, store: store, power: power, pid: pid, start: start,
      timeout: .seconds(5), monotonic: { clock.now }, ticker: ticks.ticker,
      readHeartbeat: { seen.record(store.readHeartbeat()) })
    let finished = Tally()
    let outcome = Task {
      let result = await dog.run()
      finished.add()
      return result
    }
    defer { outcome.cancel() }
    await ticks.waitUntilArmed()
    // Twelve seconds in all, well past the timeout: only the new beats keep it alive.
    for _ in 1...4 {
      try await eventually("the child never wrote a new heartbeat") {
        guard let beat = beatNumber(store.readHeartbeat()) else { return false }
        return beat != beatNumber(seen.text)
      }
      clock.advance(.seconds(3))
      ticks.fire()
    }
    // A poll only queues its verdict, so give a wrong one real time to be acted on. A busy Mac
    // can't fail this: it checks that nothing happened.
    try await Task.sleep(for: .milliseconds(500))
    #expect(finished.count == 0)
    #expect(await power.calls.isEmpty)
    #expect(store.read() != nil)
    kill(pid, SIGSTOP)
    try await eventually("the child never stopped") { isStopped(pid) }
    // Takes in whatever the child wrote before it stopped.
    ticks.fire()
    clock.advance(.seconds(6))
    ticks.fire()
    try await eventually("the watchdog never reverted") { finished.count == 1 }
    #expect(await outcome.value == .reverted)
    #expect(await power.calls == [false])
    #expect(store.read() == nil)
    #expect(child.isRunning)
    kill(pid, SIGCONT)
    kill(pid, SIGKILL)
    for _ in 0..<500 where child.isRunning { try await Task.sleep(for: .milliseconds(10)) }
  }
}

/// pmset applies `disablesleep=1`, then the caller sees an error. The revert can be made to fail.
private actor AppliedThenFailingPower: ClosedLidPowerControlling {
  private var disabled = false
  private var revertWorks: Bool
  private(set) var calls: [Bool] = []

  init(revertWorks: Bool) { self.revertWorks = revertWorks }

  func setSleepDisabled(_ value: Bool) async throws -> ClosedLidReadback {
    calls.append(value)
    if value {
      disabled = true
      throw ClosedLidPowerError.readbackMismatch
    }
    guard revertWorks else { throw ClosedLidPowerError.commandTimedOut }
    disabled = false
    return await readback()
  }
  func readback() async -> ClosedLidReadback {
    ClosedLidReadback(effectiveDisabled: disabled, storedDisabled: disabled)
  }
  func sleep() async throws {}
  func setRevertWorks(_ value: Bool) { revertWorks = value }
}

struct ClosedLidFailedEnableServiceTests {
  private let folders = TestFolders()

  @Test func anEnableThatAppliedThenFailedRestoresSleepAndClearsTheMarker() async throws {
    let store = makeStore(folders)
    let power = AppliedThenFailingPower(revertWorks: true)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    let service = ClosedLidService(
      power: guardian, environment: safeEnvironment, clock: { 0 }, buildIdentity: "test")
    await service.start()
    let reply = await service.handle(enableRequest, owner: UUID())
    #expect(reply.ok == false)
    #expect(await power.calls.contains(false))
    #expect(await power.readback().confirmedDisabled)
    #expect(store.read() == nil)
    #expect(await guardian.recovery != .foreignSleepDisabled)
  }

  @Test func aFailedRevertKeepsOwnershipUntilALaterResetRestoresSleep() async throws {
    let store = makeStore(folders)
    let power = AppliedThenFailingPower(revertWorks: true)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    let service = ClosedLidService(
      power: guardian, environment: safeEnvironment, clock: { 0 }, buildIdentity: "test")
    await service.start()
    await power.setRevertWorks(false)
    let reply = await service.handle(enableRequest, owner: UUID())
    #expect(reply.ok == false)
    #expect(await power.readback().confirmedEnabled)
    #expect(store.read() != nil)
    await service.tick()
    #expect(store.read() != nil)
    #expect(await guardian.recovery != .foreignSleepDisabled)

    await power.setRevertWorks(true)
    await service.tick()
    #expect(await power.readback().confirmedDisabled)
    #expect(store.read() == nil)
    #expect(await guardian.recovery != .foreignSleepDisabled)
  }
}

@Suite struct PrivateFileModeTests {
  private let folders = TestFolders()

  private func mode(_ url: URL) throws -> Int {
    (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int) ?? 0
  }

  @Test func markerAndHeartbeatAreOwnerOnly() throws {
    let store = makeStore(folders)
    defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
    let generation = UUID()
    try store.write(marker(generation, pid: 1, start: 1))
    store.writeHeartbeat(generation: generation, count: 1, at: Date())
    #expect(try mode(store.file) == 0o600)
    #expect(try mode(store.heartbeatFile) == 0o600)
    #expect(try mode(store.file.deletingLastPathComponent()) == 0o700)
    #expect(store.read()?.generation == generation)
    #expect(store.readHeartbeat()?.hasPrefix(generation.uuidString) == true)
  }
}
