import Foundation
import Testing

@testable import DilatedCore

private let offState = ClosedLidReadback(effectiveDisabled: false, storedDisabled: false)

private actor WatchdogPower: ClosedLidPowerControlling {
  private(set) var calls: [Bool] = []
  private var failing: Bool
  private var failuresRemaining: Int
  init(failing: Bool = false, failFirst: Int = 0) {
    self.failing = failing
    failuresRemaining = failFirst
  }
  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    calls.append(disabled)
    if failing { throw ClosedLidPowerError.commandFailed(1) }
    if failuresRemaining > 0 {
      failuresRemaining -= 1
      throw ClosedLidPowerError.commandFailed(1)
    }
    return offState
  }
  func readback() async -> ClosedLidReadback { offState }
  func sleep() async throws {}
}

private final class MarkerBox: @unchecked Sendable {
  private let lock = NSLock()
  private var marker: ClosedLidSessionMarker?
  init(_ marker: ClosedLidSessionMarker?) { self.marker = marker }
  func read() -> ClosedLidSessionMarker? { lock.withLock { marker } }
  func set(_ value: ClosedLidSessionMarker?) { lock.withLock { marker = value } }
}

private func marker(_ generation: UUID, pid: Int32 = 1) -> ClosedLidSessionMarker {
  ClosedLidSessionMarker(
    pid: pid, processStartMicros: 1, generation: generation, enabledAt: Date())
}

private let immediateExit: @Sendable (@escaping @Sendable () -> Void) -> @Sendable () -> Void = {
  handler in
  handler()
  return {}
}

private let neverExits: @Sendable (@escaping @Sendable () -> Void) -> @Sendable () -> Void = { _ in
  {}
}

private let noSleep: @Sendable (Duration) async throws -> Void = { _ in }

struct ClosedLidWatchdogTests {
  @Test func appExitRevertsAndClearsTheMarker() async {
    let generation = UUID()
    let box = MarkerBox(marker(generation))
    let power = WatchdogPower()
    let watchdog = ClosedLidWatchdog(
      generation: generation,
      readMarker: { box.read() }, onExit: immediateExit, power: power,
      clearMarker: { box.set(nil) })
    #expect(await watchdog.run() == .reverted)
    #expect(await power.calls == [false])
    #expect(box.read() == nil)
  }

  @Test func aMarkerThatDisappearsEndsTheWatchdogWithoutReverting() async {
    let generation = UUID()
    let box = MarkerBox(marker(generation))
    let power = WatchdogPower()
    let reads = Counter()
    let watchdog = ClosedLidWatchdog(
      generation: generation,
      pollInterval: .milliseconds(20),
      readMarker: { reads.next() >= 3 ? nil : box.read() },
      onExit: neverExits, power: power,
      clearMarker: {})
    #expect(await watchdog.run() == .markerGone)
    #expect(await power.calls.isEmpty)
  }

  @Test func aNewGenerationIsNotRevertedByTheOldWatchdog() async {
    let box = MarkerBox(marker(UUID()))
    let power = WatchdogPower()
    let watchdog = ClosedLidWatchdog(
      generation: UUID(),
      readMarker: { box.read() }, onExit: immediateExit, power: power,
      clearMarker: { box.set(nil) })
    #expect(await watchdog.run() == .markerGone)
    #expect(await power.calls.isEmpty)
    #expect(box.read() != nil)
  }

  @Test func theMarkerGoingAwayAtTheMomentOfExitDoesNotRevert() async {
    let generation = UUID()
    let box = MarkerBox(marker(generation))
    let power = WatchdogPower()
    let watchdog = ClosedLidWatchdog(
      generation: generation,
      readMarker: { box.read() },
      onExit: { handler in
        box.set(nil)
        handler()
        return {}
      }, power: power,
      clearMarker: {})
    #expect(await watchdog.run() == .markerGone)
    #expect(await power.calls.isEmpty)
  }

  @Test func aFailedRevertKeepsTheMarkerUntilItIsCancelled() async {
    let generation = UUID()
    let box = MarkerBox(marker(generation))
    let power = WatchdogPower(failing: true)
    let sleeps = DurationLog()
    let watchdog = ClosedLidWatchdog(
      generation: generation, pollInterval: .seconds(1000),
      readMarker: { box.read() }, onExit: immediateExit, power: power,
      clearMarker: { box.set(nil) },
      sleep: { duration in
        if sleeps.record(duration) >= 3 { throw CancellationError() }
      })
    #expect(await watchdog.run() == .revertFailed)
    #expect(box.read() != nil)
    #expect(await power.calls == [false, false, false])
  }

  @Test func revertBackoffDoublesFromFiveSecondsToAFiveMinuteCap() {
    let schedule = (0..<9).map { ClosedLidWatchdog.revertBackoff(attempt: $0) }
    #expect(
      schedule == [5, 10, 20, 40, 80, 160, 300, 300, 300].map { Duration.seconds($0) })
  }

  @Test func aFailingRevertRetriesWithBackoffUntilItConfirms() async {
    let generation = UUID()
    let box = MarkerBox(marker(generation))
    let power = WatchdogPower(failFirst: 7)
    let sleeps = DurationLog()
    let watchdog = ClosedLidWatchdog(
      generation: generation, pollInterval: .seconds(1000),
      readMarker: { box.read() }, onExit: immediateExit, power: power,
      clearMarker: { box.set(nil) },
      sleep: { duration in
        _ = sleeps.record(duration)
      })
    #expect(await watchdog.run() == .reverted)
    #expect(sleeps.values == [5, 10, 20, 40, 80, 160, 300].map { Duration.seconds($0) })
    #expect(await power.calls.count == 8)
    #expect(box.read() == nil)
  }

  @Test func theRetryStopsOnceTheMarkerIsNoLongerOurs() async {
    let generation = UUID()
    let box = MarkerBox(marker(generation))
    let power = WatchdogPower(failing: true)
    let watchdog = ClosedLidWatchdog(
      generation: generation, pollInterval: .seconds(1000),
      readMarker: { box.read() }, onExit: immediateExit, power: power,
      clearMarker: {},
      sleep: { duration in
        box.set(marker(UUID()))
      })
    #expect(await watchdog.run() == .markerGone)
    #expect(await power.calls == [false])
  }

  @Test func thereIsNoLifetimeCapWhileTheMarkerIsOurs() async {
    let generation = UUID()
    let box = MarkerBox(marker(generation))
    let power = WatchdogPower()
    let reads = Counter()
    // Many polls pass with the marker still ours and nothing happens; the watchdog only ends
    // once the marker goes away.
    let watchdog = ClosedLidWatchdog(
      generation: generation, pollInterval: .milliseconds(5),
      readMarker: { reads.next() >= 40 ? nil : box.read() },
      onExit: neverExits, power: power,
      clearMarker: {})
    #expect(await watchdog.run() == .markerGone)
    #expect(reads.next() > 40)
    #expect(await power.calls.isEmpty)
  }

  @Test func theLockStopsTheWatchdogRevertingANewGeneration() async throws {
    let old = UUID()
    let store = ClosedLidMarkerStore(
      directory: FileManager.default.temporaryDirectory.appendingPathComponent(
        "lid-watchdog-lock-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
    try store.write(marker(old))
    // The app holds the lock while it replaces the marker.
    let appLock = try await store.acquireLock()
    let power = WatchdogPower()
    let watchdog = ClosedLidWatchdog(
      generation: old, pollInterval: .seconds(1000),
      readMarker: { store.read() }, onExit: immediateExit, power: power,
      clearMarker: { store.clear(generation: old) },
      acquireLock: {
        guard let lock = try? await store.acquireLock(timeout: .seconds(120)) else { return nil }
        return { lock.release() }
      })
    let outcome = Task { await watchdog.run() }
    try await Task.sleep(for: .milliseconds(200))
    #expect(await power.calls.isEmpty)
    try store.write(marker(UUID()))
    appLock.release()
    #expect(await outcome.value == .markerGone)
    #expect(await power.calls.isEmpty)
    #expect(store.read() != nil)
  }

  @Test func aZeroStartTimeMarkerIsNeverActedOn() async {
    let generation = UUID()
    let zero = ClosedLidSessionMarker(
      pid: 1, processStartMicros: 0, generation: generation, enabledAt: Date())
    let box = MarkerBox(zero)
    let power = WatchdogPower()
    let watchdog = ClosedLidWatchdog(
      generation: generation, readMarker: { box.read() }, onExit: immediateExit, power: power,
      clearMarker: { box.set(nil) })
    #expect(await watchdog.run() == .markerGone)
    #expect(await power.calls.isEmpty)
    #expect(box.read() != nil)
  }

  @Test(.timeLimit(.minutes(3)))
  func cancellingWhileItWaitsEndsWithoutReverting() async throws {
    let generation = UUID()
    let box = MarkerBox(marker(generation))
    let power = WatchdogPower()
    let ticks = ManualTicks()
    let watchdog = ClosedLidWatchdog(
      generation: generation,
      readMarker: { box.read() }, onExit: neverExits, power: power,
      clearMarker: { box.set(nil) }, ticker: ticks.ticker)
    let outcome = Task { await watchdog.run() }
    defer { outcome.cancel() }
    try await eventually("the watchdog never started waiting") { ticks.armed }
    outcome.cancel()
    #expect(await outcome.value == .markerGone)
    #expect(!ticks.armed)
    #expect(await power.calls.isEmpty)
    #expect(box.read() != nil)
  }

  @Test(.timeLimit(.minutes(1)))
  func killingARealAppProcessRestoresSleep() async throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    // Long enough that no stall lets the child exit before the test kills it.
    child.arguments = ["300"]
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    try child.run()
    defer { if child.isRunning { kill(child.processIdentifier, SIGKILL) } }
    let pid = child.processIdentifier
    let start = try #require(ProcessStartTime.micros(pid: pid))
    let generation = UUID()
    let store = ClosedLidMarkerStore(
      directory: FileManager.default.temporaryDirectory.appendingPathComponent(
        "lid-watchdog-\(UUID().uuidString)"))
    defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
    try store.write(
      ClosedLidSessionMarker(
        pid: pid, processStartMicros: start, generation: generation, enabledAt: Date()))
    let power = WatchdogPower()
    let watchdog = ClosedLidWatchdog(
      generation: generation,
      readMarker: { store.read() },
      onExit: { handler in
        ProcessExit.register(pid: pid, startMicros: start, handler: handler)
      },
      power: power, clearMarker: { store.clear(generation: generation) })
    let outcome = Task { await watchdog.run() }
    defer { outcome.cancel() }
    try await Task.sleep(for: .milliseconds(200))
    #expect(await power.calls.isEmpty)
    kill(pid, SIGKILL)
    #expect(await outcome.value == .reverted)
    #expect(await power.calls == [false])
    #expect(store.read() == nil)
    for _ in 0..<500 where child.isRunning { try await Task.sleep(for: .milliseconds(10)) }
  }

  @Test func registeringAnExitedProcessFiresAtOnce() async throws {
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try child.run()
    let pid = child.processIdentifier
    let start = ProcessStartTime.micros(pid: pid) ?? 0
    for _ in 0..<500 where child.isRunning { try await Task.sleep(for: .milliseconds(10)) }
    let fired = Counter()
    _ = ProcessExit.register(pid: pid, startMicros: start) { _ = fired.next() }
    #expect(fired.next() == 2)
    _ = ProcessExit.register(pid: getpid(), startMicros: 1) { _ = fired.next() }
    #expect(fired.next() == 4)
  }
}

private final class Counter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0
  var count: Int { lock.withLock { value } }
  func next() -> Int {
    lock.withLock {
      value += 1
      return value
    }
  }
}

private final class DurationLog: @unchecked Sendable {
  private let lock = NSLock()
  private var log: [Duration] = []
  var values: [Duration] { lock.withLock { log } }
  func record(_ duration: Duration) -> Int {
    lock.withLock {
      log.append(duration)
      return log.count
    }
  }
}

struct ClosedLidWatchdogCommandTests {
  private let marker = "/tmp/x/closed-lid-session.json"
  private let generation = UUID()

  private func arguments(_ overrides: [String: String?] = [:], extra: [String] = []) -> [String] {
    var values: [String: String?] = [
      "--pid": "123", "--marker": marker, "--generation": generation.uuidString,
    ]
    for (key, value) in overrides { values[key] = value }
    let flat = values.sorted { $0.key < $1.key }.flatMap { key, value in
      value.map { [key, $0] } ?? []
    }
    return [ClosedLidWatchdogCommand.name] + flat + extra
  }

  @Test func parsesTheFullArgumentList() {
    let launch = ClosedLidWatchdogCommand.parse(arguments())
    #expect(
      launch
        == ClosedLidWatchdogLaunch(
          pid: 123, marker: URL(fileURLWithPath: marker), generation: generation))
  }

  @Test func rejectsMalformedArguments() {
    #expect(ClosedLidWatchdogCommand.parse([]) == nil)
    #expect(ClosedLidWatchdogCommand.parse(["status"]) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(["--pid": nil])) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(["--marker": nil])) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(["--generation": nil])) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(["--pid": "0"])) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(["--pid": "-5"])) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(["--pid": "abc"])) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(["--marker": "relative/path"])) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(["--generation": "nope"])) == nil)
    #expect(ClosedLidWatchdogCommand.parse(arguments(extra: ["--dangling"])) == nil)
  }

  @Test func runDoesNothingWithoutAMatchingUsableMarker() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "lid-command-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ClosedLidMarkerStore(directory: directory)
    let launch = ClosedLidWatchdogLaunch(pid: 123, marker: store.file, generation: generation)
    #expect(await ClosedLidWatchdogCommand.run(launch) == 0)
    // A different generation, a different pid and a zero start time all exit without acting.
    for stored in [
      ClosedLidSessionMarker(
        pid: 123, processStartMicros: 5, generation: UUID(),
        enabledAt: Date(timeIntervalSince1970: 1)),
      ClosedLidSessionMarker(
        pid: 999, processStartMicros: 5, generation: generation,
        enabledAt: Date(timeIntervalSince1970: 1)),
      ClosedLidSessionMarker(
        pid: 123, processStartMicros: 0, generation: generation,
        enabledAt: Date(timeIntervalSince1970: 1)),
    ] {
      try store.write(stored)
      #expect(await ClosedLidWatchdogCommand.run(launch) == 0)
      #expect(store.read() == stored)
    }
  }
}

/// Stands in for the poll timer: the test fires each poll itself.
private final class ManualTicks: @unchecked Sendable {
  private let lock = NSLock()
  private var handler: (@Sendable () -> Void)?
  var ticker: @Sendable (Duration, @escaping @Sendable () -> Void) -> @Sendable () -> Void {
    { [self] _, handler in
      lock.withLock { self.handler = handler }
      return { [self] in lock.withLock { self.handler = nil } }
    }
  }
  var armed: Bool { lock.withLock { handler != nil } }
  func fire() { lock.withLock { handler }?() }
}

/// A monotonic clock the test advances by hand.
private final class ManualMonotonic: @unchecked Sendable {
  private let lock = NSLock()
  private var current = Duration.zero
  var now: Duration { lock.withLock { current } }
  func advance(_ duration: Duration) { lock.withLock { current += duration } }
}

/// Waits until `condition` holds. The limit only bounds a broken run, so it's far longer than a
/// busy Mac needs.
private func eventually(_ what: Comment, _ condition: () async -> Bool) async throws {
  let deadline = ContinuousClock.now.advanced(by: .seconds(90))
  while !(await condition()) {
    try #require(ContinuousClock.now < deadline, what)
    try await Task.sleep(for: .milliseconds(10))
  }
}

/// A real child process standing in for the app, its marker on disk, and the command running
/// against them with a fake power driver and a hand-driven poll.
private final class CommandRig: Sendable {
  let store: ClosedLidMarkerStore
  let power: WatchdogPower
  let ticks = ManualTicks()
  let clock = ManualMonotonic()
  let retries = Counter()
  /// Whether the marker was on disk at each retry.
  let markerAtRetry = FlagLog()
  let finished = Counter()
  let launch: ClosedLidWatchdogLaunch
  private let child: Process

  init(power: WatchdogPower = WatchdogPower()) throws {
    self.power = power
    let child = Process()
    child.executableURL = URL(fileURLWithPath: "/bin/sleep")
    // Long enough that no stall lets the child exit before the test kills it.
    child.arguments = ["300"]
    child.standardOutput = FileHandle.nullDevice
    child.standardError = FileHandle.nullDevice
    try child.run()
    self.child = child
    let pid = child.processIdentifier
    store = ClosedLidMarkerStore(
      directory: FileManager.default.temporaryDirectory.appendingPathComponent(
        "lid-command-\(UUID().uuidString)"))
    let generation = UUID()
    launch = ClosedLidWatchdogLaunch(pid: pid, marker: store.file, generation: generation)
    let start = try #require(ProcessStartTime.micros(pid: pid))
    try store.write(
      ClosedLidSessionMarker(
        pid: pid, processStartMicros: start, generation: generation, enabledAt: Date()))
  }

  deinit {
    if child.isRunning { kill(child.processIdentifier, SIGKILL) }
    try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent())
  }

  var childIsRunning: Bool { child.isRunning }
  func killChild() { kill(launch.pid, SIGKILL) }

  func start() -> Task<Int32, Never> {
    Task {
      let status = await ClosedLidWatchdogCommand.run(
        launch, power: power,
        sleep: { _ in
          self.markerAtRetry.record(self.store.read() != nil)
          _ = self.retries.next()
          try await Task.sleep(for: .milliseconds(10))
        },
        monotonic: { self.clock.now }, ticker: ticks.ticker)
      _ = finished.next()
      return status
    }
  }

  func waitUntilArmed() async throws {
    try await eventually("the command never started waiting") { ticks.armed }
  }

  /// The command's exit status, failing instead of hanging if it never returns.
  func status(of task: Task<Int32, Never>) async throws -> Int32 {
    try await eventually("the command never returned") { finished.count > 0 }
    return await task.value
  }
}

private final class FlagLog: @unchecked Sendable {
  private let lock = NSLock()
  private var log: [Bool] = []
  var values: [Bool] { lock.withLock { log } }
  func record(_ flag: Bool) { lock.withLock { log.append(flag) } }
}

struct ClosedLidWatchdogCommandProcessTests {
  @Test(.timeLimit(.minutes(5)))
  func killingTheAppRestoresSleepOnce() async throws {
    let rig = try CommandRig()
    let task = rig.start()
    defer { task.cancel() }
    try await rig.waitUntilArmed()
    // A busy Mac can't fail this: it checks that nothing happened.
    try await Task.sleep(for: .milliseconds(200))
    #expect(await rig.power.calls.isEmpty)
    rig.killChild()
    #expect(try await rig.status(of: task) == 0)
    #expect(await rig.power.calls == [false])
    #expect(rig.store.read() == nil)
  }

  @Test(.timeLimit(.minutes(5)))
  func aRestoreThatFailsFirstIsRetriedWithTheMarkerKept() async throws {
    let rig = try CommandRig(power: WatchdogPower(failFirst: 1))
    let task = rig.start()
    defer { task.cancel() }
    try await rig.waitUntilArmed()
    rig.killChild()
    #expect(try await rig.status(of: task) == 0)
    #expect(rig.markerAtRetry.values == [true])
    #expect(await rig.power.calls == [false, false])
    #expect(rig.store.read() == nil)
  }

  @Test(.timeLimit(.minutes(5)))
  func cancellingAFailingRestoreExitsOneAndKeepsTheMarker() async throws {
    let rig = try CommandRig(power: WatchdogPower(failing: true))
    let task = rig.start()
    defer { task.cancel() }
    try await rig.waitUntilArmed()
    rig.killChild()
    try await eventually("the restore was never retried") { rig.retries.count >= 2 }
    task.cancel()
    #expect(try await rig.status(of: task) == 1)
    #expect(await rig.power.calls.first == false)
    #expect(rig.store.read() != nil)
  }

  @Test(.timeLimit(.minutes(5)))
  func aStalledHeartbeatRestoresSleepWhileTheAppLives() async throws {
    let rig = try CommandRig()
    rig.store.writeHeartbeat(generation: rig.launch.generation, count: 1, at: Date())
    let task = rig.start()
    defer { task.cancel() }
    try await rig.waitUntilArmed()
    rig.clock.advance(ClosedLidWatchdog.heartbeatTimeout - .seconds(1))
    rig.ticks.fire()
    // A poll only queues its verdict, so give a wrong one time to be acted on.
    try await Task.sleep(for: .milliseconds(200))
    #expect(await rig.power.calls.isEmpty)
    rig.clock.advance(.seconds(1))
    rig.ticks.fire()
    #expect(try await rig.status(of: task) == 0)
    #expect(rig.childIsRunning)
    #expect(await rig.power.calls == [false])
    #expect(rig.store.read() == nil)
  }

  @Test(.timeLimit(.minutes(5)))
  func aHeartbeatThatKeepsChangingNeverRestoresSleep() async throws {
    let rig = try CommandRig()
    rig.store.writeHeartbeat(generation: rig.launch.generation, count: 0, at: Date())
    let task = rig.start()
    defer { task.cancel() }
    try await rig.waitUntilArmed()
    // Well past the timeout in all: only the new beats keep it waiting.
    for count in UInt64(1)...4 {
      rig.store.writeHeartbeat(generation: rig.launch.generation, count: count, at: Date())
      rig.clock.advance(ClosedLidWatchdog.heartbeatTimeout - .seconds(1))
      rig.ticks.fire()
    }
    // A poll only queues its verdict, so give a wrong one time to be acted on.
    try await Task.sleep(for: .milliseconds(200))
    #expect(rig.finished.count == 0)
    #expect(await rig.power.calls.isEmpty)
    #expect(rig.store.read() != nil)
  }

  /// Takes a few seconds: the command's own lock attempt has to time out.
  @Test(.timeLimit(.minutes(5)))
  func nothingIsRestoredWhileAnotherHolderHasTheLock() async throws {
    let rig = try CommandRig()
    let held = try await rig.store.acquireLock()
    let task = rig.start()
    defer { task.cancel() }
    try await rig.waitUntilArmed()
    rig.killChild()
    try await eventually("the command never gave up on the lock") {
      let calls = await rig.power.calls
      return rig.retries.count > 0 || !calls.isEmpty
    }
    #expect(await rig.power.calls.isEmpty)
    #expect(rig.store.read() != nil)
    held.release()
    #expect(try await rig.status(of: task) == 0)
    #expect(await rig.power.calls == [false])
    #expect(rig.store.read() == nil)
  }
}
