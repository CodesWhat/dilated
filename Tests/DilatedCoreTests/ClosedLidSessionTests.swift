import Foundation
import Testing

@testable import DilatedCore

private let disabledState = ClosedLidReadback(effectiveDisabled: true, storedDisabled: true)
private let enabledState = ClosedLidReadback(effectiveDisabled: false, storedDisabled: false)

/// Records every call and whether the marker existed when it happened.
private actor RecordingPower: ClosedLidPowerControlling {
  private let store: ClosedLidMarkerStore
  private(set) var calls: [String] = []
  private(set) var reads = 0
  private(set) var state: ClosedLidReadback
  private var failing = false

  init(store: ClosedLidMarkerStore, state: ClosedLidReadback = enabledState) {
    self.store = store
    self.state = state
  }

  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    calls.append("\(disabled ? "disable" : "enable") marker=\(store.read() != nil)")
    if failing { throw ClosedLidPowerError.permissionUnavailable }
    state = disabled ? disabledState : enabledState
    return state
  }
  func readback() async -> ClosedLidReadback {
    reads += 1
    return state
  }
  func sleep() async throws {}
  func fail(_ value: Bool) { failing = value }
  func setState(_ value: ClosedLidReadback) { state = value }
}

/// An enable parked in the power command, which holds the lock. A readback taken meanwhile still
/// says sleep is normal, and lets the enable through, as one landing right after it would.
private actor GatedEnablePower: ClosedLidPowerControlling {
  private(set) var state = enabledState
  private(set) var enabling = false
  private var opened = false
  private var gate: CheckedContinuation<Void, Never>?

  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    if disabled {
      enabling = true
      if !opened { await withCheckedContinuation { gate = $0 } }
    }
    state = disabled ? disabledState : enabledState
    return state
  }
  func readback() async -> ClosedLidReadback {
    let seen = state
    open()
    return seen
  }
  func sleep() async throws {}
  func open() {
    opened = true
    gate?.resume()
    gate = nil
  }
}

private final class LaunchLog: @unchecked Sendable {
  private let lock = NSLock()
  private var log: [ClosedLidWatchdogLaunch] = []
  var values: [ClosedLidWatchdogLaunch] { lock.withLock { log } }
  func record(_ launch: ClosedLidWatchdogLaunch) { lock.withLock { log.append(launch) } }
}

private func makeStore(_ folders: TestFolders) -> ClosedLidMarkerStore {
  ClosedLidMarkerStore(directory: folders.url("lid-session-"))
}

private func staleMarker(pid: Int32 = 999_999, start: Int64 = 1_000) -> ClosedLidSessionMarker {
  ClosedLidSessionMarker(
    pid: pid, processStartMicros: start, generation: UUID(),
    enabledAt: Date(timeIntervalSince1970: 1))
}

struct ClosedLidSessionTests {
  private let folders = TestFolders()

  @Test func theMarkerIsWrittenBeforeEnableAndClearedOnlyAfterConfirmedRevert() async throws {
    let store = makeStore(folders)
    let power = RecordingPower(store: store)
    let launches = LaunchLog()
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, launchWatchdog: { launches.record($0) })
    _ = try await guardian.setSleepDisabled(true)
    let marker = try #require(store.read())
    #expect(marker.pid == getpid())
    #expect(marker.processStartMicros == ProcessStartTime.micros(pid: getpid()))
    #expect(await power.calls == ["disable marker=true"])
    _ = try await guardian.setSleepDisabled(false)
    #expect(store.read() == nil)
    #expect(await power.calls.last == "enable marker=true")
  }

  @Test func aRevertThatIsNotConfirmedKeepsTheMarker() async throws {
    let store = makeStore(folders)
    let power = RecordingPower(store: store)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    _ = try await guardian.setSleepDisabled(true)
    await power.fail(true)
    await #expect(throws: (any Error).self) { try await guardian.setSleepDisabled(false) }
    #expect(store.read() != nil)
  }

  @Test func oneWatchdogLaunchesPerGeneration() async throws {
    let store = makeStore(folders)
    let launches = LaunchLog()
    let power = RecordingPower(store: store)
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, launchWatchdog: { launches.record($0) })
    _ = try await guardian.setSleepDisabled(true)
    _ = try await guardian.setSleepDisabled(true)
    #expect(launches.values.count == 1)
    let first = try #require(launches.values.first)
    #expect(first.generation == store.read()?.generation)
    #expect(first.pid == getpid())
    _ = try await guardian.setSleepDisabled(false)
    _ = try await guardian.setSleepDisabled(true)
    #expect(launches.values.count == 2)
    #expect(launches.values[1].generation != first.generation)
  }

  @Test func concurrentEnablesStillLaunchOneWatchdog() async throws {
    let store = makeStore(folders)
    let launches = LaunchLog()
    let power = RecordingPower(store: store)
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, launchWatchdog: { launches.record($0) },
      lockTimeout: .seconds(120))
    try await withThrowingTaskGroup(of: Void.self) { group in
      for _ in 0..<8 { group.addTask { _ = try await guardian.setSleepDisabled(true) } }
      try await group.waitForAll()
    }
    #expect(launches.values.count == 1)
  }

  @Test func aFailedWatchdogLaunchRefusesToEnable() async throws {
    struct Refused: Error {}
    let store = makeStore(folders)
    let power = RecordingPower(store: store)
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, launchWatchdog: { _ in throw Refused() })
    await #expect(throws: Refused.self) { try await guardian.setSleepDisabled(true) }
    #expect(store.read() == nil)
    #expect(await power.calls.isEmpty)
  }

  @Test func aFailedEnableClearsTheMarkerAndTheSession() async throws {
    let store = makeStore(folders)
    let launches = LaunchLog()
    let power = RecordingPower(store: store)
    await power.fail(true)
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, launchWatchdog: { launches.record($0) })
    await #expect(throws: (any Error).self) { try await guardian.setSleepDisabled(true) }
    #expect(store.read() == nil)
    await power.fail(false)
    _ = try await guardian.setSleepDisabled(true)
    // The failed session was dropped, so this is a fresh generation with its own watchdog.
    #expect(launches.values.count == 2)
    #expect(launches.values[1].generation != launches.values[0].generation)
    #expect(store.read()?.generation == launches.values[1].generation)
  }

  @Test func anUnreadableOrZeroStartTimeRefusesToEnable() async throws {
    for start: Int64? in [nil, 0] {
      let store = makeStore(folders)
      let launches = LaunchLog()
      let power = RecordingPower(store: store)
      let guardian = ClosedLidSessionGuard(
        power: power, store: store, startMicros: { _ in start },
        launchWatchdog: { launches.record($0) })
      await #expect(throws: ClosedLidSessionError.self) {
        try await guardian.setSleepDisabled(true)
      }
      #expect(store.read() == nil)
      #expect(launches.values.isEmpty)
      #expect(await power.calls.isEmpty)
    }
  }

  @Test func theGuardWaitsForTheLockBeforeWritingAMarkerOrEnabling() async throws {
    let store = makeStore(folders)
    let power = RecordingPower(store: store)
    let held = try await store.acquireLock()
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, lockTimeout: .seconds(120))
    let enabling = Task { try await guardian.setSleepDisabled(true) }
    try await Task.sleep(for: .milliseconds(200))
    #expect(store.read() == nil)
    #expect(await power.calls.isEmpty)
    held.release()
    _ = try await enabling.value
    #expect(store.read() != nil)
    #expect(await power.calls == ["disable marker=true"])
  }

  @Test func aLockThatNeverFreesTimesOutInsteadOfBlocking() async throws {
    let store = makeStore(folders)
    let held = try await store.acquireLock()
    defer { held.release() }
    await #expect(throws: ClosedLidSessionError.lockTimeout) {
      _ = try await store.acquireLock(timeout: .milliseconds(100))
    }
  }

  @Test func relaunchWithADeadPidRevertsAndClears() async throws {
    let store = makeStore(folders)
    try store.write(staleMarker())
    let power = RecordingPower(store: store, state: disabledState)
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, startMicros: { _ in nil })
    _ = try await guardian.setSleepDisabled(false)
    #expect(await guardian.recovery == .reverted)
    #expect(store.read() == nil)
    #expect(await power.state.confirmedDisabled)
  }

  @Test func aReusedPidWithADifferentStartTimeCountsAsDead() async throws {
    let store = makeStore(folders)
    try store.write(staleMarker(pid: 4242, start: 1_000))
    let power = RecordingPower(store: store, state: disabledState)
    let guardian = ClosedLidSessionGuard(power: power, store: store, startMicros: { _ in 2_000 })
    _ = try await guardian.setSleepDisabled(false)
    #expect(await guardian.recovery == .reverted)
    #expect(store.read() == nil)
  }

  @Test func aLiveProcessWithTheSameStartTimeIsLeftAlone() async throws {
    let store = makeStore(folders)
    try store.write(staleMarker(pid: 4242, start: 1_000))
    let power = RecordingPower(store: store, state: disabledState)
    let guardian = ClosedLidSessionGuard(power: power, store: store, startMicros: { _ in 1_000 })
    let observed = try await guardian.setSleepDisabled(false)
    #expect(observed == disabledState)
    #expect(await guardian.recovery == .activeElsewhere)
    #expect(await power.calls.isEmpty)
    #expect(store.read() != nil)
  }

  @Test func disabledSleepWithNoMarkerIsLeftAlone() async throws {
    let store = makeStore(folders)
    let power = RecordingPower(store: store, state: disabledState)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    let observed = try await guardian.setSleepDisabled(false)
    #expect(observed == disabledState)
    #expect(await guardian.recovery == .foreignSleepDisabled)
    #expect(await power.calls.isEmpty)
    // Once the other tool lets go, the normal path resumes.
    await power.setState(enabledState)
    _ = try await guardian.setSleepDisabled(false)
    #expect(await guardian.recovery == .clean)
  }

  @Test func aCleanMacNeedsNoPowerCommandToRestoreSleep() async throws {
    let store = makeStore(folders)
    let power = RecordingPower(store: store, state: enabledState)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    // A failing runner would throw if the guard ran the command at all.
    await power.fail(true)
    for _ in 0..<5 {
      let observed = try await guardian.setSleepDisabled(false)
      #expect(observed.confirmedDisabled)
    }
    #expect(await power.calls.isEmpty)
    #expect(await guardian.recovery == .clean)
  }

  @Test func anOwnedSessionStillRunsTheRestoreCommand() async throws {
    let store = makeStore(folders)
    let power = RecordingPower(store: store)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    _ = try await guardian.setSleepDisabled(true)
    _ = try await guardian.setSleepDisabled(false)
    #expect(await power.calls == ["disable marker=true", "enable marker=true"])
  }

  @Test func aFailedRelaunchRevertKeepsTheMarkerAndFailsClosed() async throws {
    let store = makeStore(folders)
    let marker = staleMarker()
    try store.write(marker)
    let power = RecordingPower(store: store, state: disabledState)
    await power.fail(true)
    let guardian = ClosedLidSessionGuard(power: power, store: store, startMicros: { _ in nil })
    await #expect(throws: (any Error).self) { try await guardian.setSleepDisabled(false) }
    await #expect(throws: (any Error).self) { try await guardian.setSleepDisabled(true) }
    guard case .failed = await guardian.recovery else {
      Issue.record("expected a failed recovery")
      return
    }
    #expect(store.read() == marker)
    // Permission comes back: the next call reverts and clears.
    await power.fail(false)
    _ = try await guardian.setSleepDisabled(false)
    #expect(await guardian.recovery == .reverted)
    #expect(store.read() == nil)
  }

  @Test func aManualRestoreClearsAFailedRevertOnlyWhenMacOSConfirmsIt() async throws {
    let store = makeStore(folders)
    let marker = staleMarker()
    try store.write(marker)
    let power = RecordingPower(store: store, state: disabledState)
    await power.fail(true)
    let guardian = ClosedLidSessionGuard(power: power, store: store, startMicros: { _ in nil })
    await #expect(throws: (any Error).self) { try await guardian.setSleepDisabled(false) }
    // Sleep is still disabled: nothing changes.
    #expect(await guardian.acknowledgeManualRestore() == false)
    #expect(store.read() == marker)
    // The password-backed restore worked.
    await power.setState(enabledState)
    #expect(await guardian.acknowledgeManualRestore() == true)
    #expect(await guardian.recovery == .reverted)
    #expect(store.read() == nil)
  }

  @Test func aManualRestoreLeavesAnEnableInFlightAlone() async throws {
    let store = makeStore(folders)
    let power = GatedEnablePower()
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, lockTimeout: .milliseconds(200))
    let enabling = Task { try await guardian.setSleepDisabled(true) }
    let deadline = ContinuousClock.now + .seconds(30)
    while await !power.enabling {
      try #require(ContinuousClock.now < deadline)
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await guardian.acknowledgeManualRestore() == false)
    await power.open()
    _ = try await enabling.value
    #expect(store.read() != nil)
    #expect(await guardian.ownsSleep())
    _ = try await guardian.setSleepDisabled(false)
    #expect(await power.state == enabledState)
    #expect(store.read() == nil)
  }

  @Test func aManualRestoreThatCannotTakeTheLockChangesNothing() async throws {
    let store = makeStore(folders)
    let marker = staleMarker()
    try store.write(marker)
    store.writeHeartbeat(generation: marker.generation, count: 1, at: marker.enabledAt)
    let power = RecordingPower(store: store, state: disabledState)
    await power.fail(true)
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, startMicros: { _ in nil }, lockTimeout: .milliseconds(100))
    await #expect(throws: (any Error).self) { try await guardian.setSleepDisabled(false) }
    await power.setState(enabledState)
    let held = try await store.acquireLock()
    defer { held.release() }
    #expect(await guardian.acknowledgeManualRestore() == false)
    #expect(store.read() == marker)
    #expect(store.readHeartbeat() != nil)
    guard case .failed = await guardian.recovery else {
      Issue.record("expected the failed recovery to stay")
      return
    }
  }

  @Test func aStaleMarkerIsRevertedBeforeANewSessionStarts() async throws {
    let store = makeStore(folders)
    try store.write(staleMarker())
    let power = RecordingPower(store: store, state: disabledState)
    let guardian = ClosedLidSessionGuard(
      power: power, store: store, startMicros: { $0 == 999_999 ? nil : 5_000 })
    _ = try await guardian.setSleepDisabled(true)
    let calls = await power.calls
    #expect(calls.count == 2)
    #expect(calls[0].hasPrefix("enable"))
    #expect(calls[1].hasPrefix("disable"))
  }

  @Test func clearIgnoresAMarkerFromAnotherGeneration() throws {
    let store = makeStore(folders)
    let marker = staleMarker()
    try store.write(marker)
    store.clear(generation: UUID())
    #expect(store.read() == marker)
    store.clear(generation: marker.generation)
    #expect(store.read() == nil)
  }

  @Test func watchdogArgumentsRoundTrip() throws {
    let launch = ClosedLidWatchdogLaunch(
      pid: 123, marker: URL(fileURLWithPath: "/tmp/x/closed-lid-session.json"),
      generation: UUID())
    #expect(
      ClosedLidWatchdogCommand.parse(ClosedLidWatchdogCommand.arguments(for: launch)) == launch)
    #expect(ClosedLidWatchdogCommand.parse(["status"]) == nil)
    #expect(ClosedLidWatchdogCommand.parse([ClosedLidWatchdogCommand.name, "--pid", "1"]) == nil)
  }
}

struct ClosedLidLoginRecoveryTests {
  private let folders = TestFolders()

  @Test func restoresSleepAndClearsStaleMarkerAndHeartbeat() async throws {
    let store = makeStore(folders)
    defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
    let marker = try writeSession(to: store)
    let power = RecordingPower(store: store, state: disabledState)

    // Simulate a PID that was reused after the old process exited.
    let recovery = await ClosedLidSessionGuard.recoverAtLogin(
      power: power, store: store, startMicros: { _ in marker.processStartMicros + 1 })

    #expect(recovery == .reverted)
    #expect(await power.calls == ["enable marker=true"])
    #expect(await power.state.confirmedDisabled)
    #expect(store.read() == nil)
    #expect(store.readHeartbeat() == nil)
  }

  @Test func leavesLiveOwnerAndHeartbeatUntouched() async throws {
    let store = makeStore(folders)
    defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
    let pid = ProcessInfo.processInfo.processIdentifier
    let startMicros = try #require(ProcessStartTime.micros(pid: pid))
    let marker = ClosedLidSessionMarker(
      pid: pid, processStartMicros: startMicros, generation: UUID(),
      enabledAt: Date(timeIntervalSince1970: 1_700_000_000))
    try store.write(marker)
    store.writeHeartbeat(generation: marker.generation, count: 1, at: marker.enabledAt)
    let heartbeat = try #require(store.readHeartbeat())
    let power = RecordingPower(store: store, state: disabledState)

    let recovery = await ClosedLidSessionGuard.recoverAtLogin(power: power, store: store)

    #expect(recovery == .activeElsewhere)
    #expect(await power.calls.isEmpty)
    #expect(store.read() == marker)
    #expect(store.readHeartbeat() == heartbeat)
  }

  @Test func skipsPowerDriverWhenThereIsNoMarker() async {
    let store = makeStore(folders)
    defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
    let power = RecordingPower(store: store, state: disabledState)

    let recovery = await ClosedLidSessionGuard.recoverAtLogin(
      power: power, store: store, startMicros: { _ in nil })

    #expect(recovery == .clean)
    #expect(await power.calls.isEmpty)
    #expect(await power.reads == 0)
    #expect(await power.state == disabledState)
  }

  @Test func keepsStaleMarkerAndHeartbeatAfterFailedRestore() async throws {
    let store = makeStore(folders)
    defer { try? FileManager.default.removeItem(at: store.file.deletingLastPathComponent()) }
    let marker = try writeSession(to: store)
    let heartbeat = try #require(store.readHeartbeat())
    let power = RecordingPower(store: store, state: disabledState)
    await power.fail(true)

    let recovery = await ClosedLidSessionGuard.recoverAtLogin(
      power: power, store: store, startMicros: { _ in nil })

    guard case .failed = recovery else {
      Issue.record("Expected failed login recovery, got \(recovery)")
      return
    }
    #expect(await power.calls == ["enable marker=true"])
    #expect(store.read() == marker)
    #expect(store.readHeartbeat() == heartbeat)
  }

  private func writeSession(to store: ClosedLidMarkerStore) throws -> ClosedLidSessionMarker {
    let marker = staleMarker()
    try store.write(marker)
    store.writeHeartbeat(generation: marker.generation, count: 1, at: marker.enabledAt)
    _ = try #require(store.readHeartbeat())
    return marker
  }
}

/// pmset applies `disablesleep=1`, then the caller sees an error.
private actor AppliedThenFailingPower: ClosedLidPowerControlling {
  private(set) var calls: [Bool] = []
  private(set) var state = enabledState
  private let revertWorks: Bool

  init(revertWorks: Bool) { self.revertWorks = revertWorks }

  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    calls.append(disabled)
    if disabled {
      state = disabledState
      throw ClosedLidPowerError.readbackMismatch
    }
    guard revertWorks else { throw ClosedLidPowerError.commandTimedOut }
    state = enabledState
    return state
  }
  func readback() async -> ClosedLidReadback { state }
  func sleep() async throws {}
}

struct ClosedLidFailedEnableTests {
  private let folders = TestFolders()

  @Test func anEnableThatTookEffectButWasNotConfirmedIsStillReverted() async throws {
    let store = makeStore(folders)
    let power = AppliedThenFailingPower(revertWorks: true)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    await #expect(throws: (any Error).self) {
      try await guardian.setSleepDisabled(true)
    }
    #expect(await power.calls == [true, false])
    #expect(await power.state.confirmedDisabled)
    #expect(store.read() == nil)
  }

  @Test func aFailedRevertAfterAFailedEnableKeepsTheMarker() async throws {
    let store = makeStore(folders)
    let power = AppliedThenFailingPower(revertWorks: false)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    await #expect(throws: (any Error).self) {
      try await guardian.setSleepDisabled(true)
    }
    #expect(store.read() != nil)
    // The retained session makes a later disable take the owned path, not the foreign one.
    await #expect(throws: (any Error).self) { try await guardian.setSleepDisabled(false) }
    #expect(await power.calls == [true, false, false])
    #expect(await guardian.recovery != .foreignSleepDisabled)
  }

  @Test func aForeignDisableWithNoMarkerIsStillLeftAlone() async throws {
    let store = makeStore(folders)
    let power = RecordingPower(store: store, state: disabledState)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    let observed = try await guardian.setSleepDisabled(false)
    #expect(observed.confirmedEnabled)
    #expect(await guardian.recovery == .foreignSleepDisabled)
    #expect(await power.calls.isEmpty)
  }
}
