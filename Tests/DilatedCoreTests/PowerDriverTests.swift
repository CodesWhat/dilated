import Darwin
import Foundation
import Testing

@testable import DilatedCore

struct PowerDriverTests {
  @Test func unknownOrPartialReadbackNeverConfirmsTheRequestedPowerState() {
    #expect(!ClosedLidReadback().confirmedDisabled)
    #expect(!ClosedLidReadback(effectiveDisabled: true, storedDisabled: false).confirmedEnabled)
    #expect(ClosedLidReadback(effectiveDisabled: false, storedDisabled: false).confirmedDisabled)
    #expect(ClosedLidReadback(effectiveDisabled: true, storedDisabled: true).confirmedEnabled)
  }

  @Test func storedPowerReadbackUsesThePreferencesService() throws {
    let preferences = try PowerPreferencesFixture()
    defer { preferences.remove() }
    try preferences.writeDisk(false)
    preferences.set(true)
    #expect(preferences.read() == true)
    preferences.set(false)
    #expect(preferences.read() == false)
  }

  @Test func missingOrNonBooleanPowerPreferencesStayUnknown() throws {
    let preferences = try PowerPreferencesFixture()
    defer { preferences.remove() }
    #expect(preferences.read() == nil)
    for value: Any in ["true", 1, 0, 2] {
      preferences.set(value)
      #expect(preferences.read() == nil)
    }
  }

  @Test(.timeLimit(.minutes(1)))
  func anOverdueChildIsKilledAndReaped() async throws {
    // Long enough that no stall lets the child finish before its deadline is handled.
    let result = try await BoundedProcess.run(
      executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"], timeout: 0.05)
    defer { if kill(result.processID, 0) == 0 { kill(result.processID, SIGKILL) } }
    #expect(result.timedOut)
    #expect(kill(result.processID, 0) == -1)
    #expect(errno == ESRCH)
  }

  @Test(.timeLimit(.minutes(1)))
  func theChildIsSupervisedOutsideTheCooperativePool() async throws {
    let waits = TaskContexts()
    let result = try await BoundedProcess.run(
      executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"], timeout: 0.3,
      onWait: { waits.record() })
    #expect(result.timedOut)
    // A thread running a Swift task has a current task. A GCD thread has none, so a starved
    // cooperative pool can't hold back the deadline.
    #expect(!waits.insideATask.isEmpty)
    #expect(!waits.insideATask.contains(true))
  }

  @Test(.timeLimit(.minutes(1)))
  func cancellingTheCallerLeavesTheChildRunningToItsDeadline() async throws {
    let child = PIDReport()
    defer { child.cleanUp() }
    let clock = ContinuousClock()
    let started = clock.now
    let run = Task {
      try await BoundedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "echo $$ > \"$0\"; exec /bin/sleep 300", child.file.path], timeout: 3)
    }
    defer { run.cancel() }
    while child.pid == nil, started.duration(to: clock.now) < .seconds(30) {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(child.pid != nil)
    run.cancel()
    await #expect(throws: CancellationError.self) { try await run.value }
    // A child stopped by the cancellation would have ended the run before its deadline.
    #expect(started.duration(to: clock.now) >= .seconds(3))
    #expect(child.isGone)
  }

  @Test(.timeLimit(.minutes(1)))
  func aCallerCancelledBeforeTheLaunchStillRunsTheChild() async throws {
    let child = PIDReport()
    defer { child.cleanUp() }
    let run = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await BoundedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "echo $$ > \"$0\"", child.file.path], timeout: 3)
    }
    await #expect(throws: CancellationError.self) { try await run.value }
    #expect(child.isGone)
  }

  @Test(.timeLimit(.minutes(1)))
  func aChildThatIgnoresTerminationGetsSIGKILL() async throws {
    let child = PIDReport()
    defer { child.cleanUp() }
    let clock = ContinuousClock()
    let started = clock.now
    // The longest deadline allowed, so a slow runner has set the trap before SIGTERM arrives.
    let result = try await BoundedProcess.run(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "trap '' TERM; echo $$ > \"$0\"; exec /bin/sleep 300", child.file.path],
      timeout: 3)
    #expect(result.timedOut)
    #expect(result.status == SIGKILL)
    #expect(started.duration(to: clock.now) >= .seconds(3) + .milliseconds(150))
    #expect(child.isGone)
  }

  @Test(.timeLimit(.minutes(1)))
  func aChildThatExitsByItselfBeforeBeingSignalledKeepsItsStatus() async throws {
    let child = PIDReport()
    defer { child.cleanUp() }
    // The supervising thread is held until the child has exited and its deadline has passed.
    let held = Held()
    let result = try await BoundedProcess.run(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "echo $$ > \"$0\"; sleep 3.5; exit 7", child.file.path], timeout: 3,
      onWait: {
        guard held.first() else { return }
        let limit = ContinuousClock.now.advanced(by: .seconds(30))
        while !child.isGone, ContinuousClock.now < limit { usleep(10_000) }
        // The reap comes just before Foundation marks the process as finished.
        usleep(200_000)
      })
    #expect(result.status == 7)
    #expect(!result.timedOut)
  }

  @Test func aDeadlineOutsideTheAllowedRangeIsRefused() async {
    for timeout in [0, -1, 3.1, .infinity, .nan] {
      do {
        _ = try await BoundedProcess.run(
          executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], timeout: timeout)
        Issue.record("expected \(timeout) to be refused")
      } catch ClosedLidPowerError.invalidDeadline {
      } catch {
        Issue.record("expected invalidDeadline for \(timeout), got \(error)")
      }
    }
  }

  @Test func aLaunchErrorIsThrownAsProcessReportsIt() async {
    let run = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await BoundedProcess.run(
        executable: URL(fileURLWithPath: "/nonexistent/dilated-program"), arguments: [], timeout: 1)
    }
    // Even for a cancelled caller, the launch error wins over `CancellationError`.
    do {
      _ = try await run.value
      Issue.record("expected a throw")
    } catch {
      #expect((error as NSError).domain == NSCocoaErrorDomain)
      #expect((error as NSError).code == NSFileNoSuchFileError)
    }
  }

  @Test func aSettingThatAppliedIsReadOnceMoreAfterALateResume() async throws {
    let clock = SteppedClock()
    let power = LatePower()
    // The one pause resumes two seconds late, and the setting has applied by then.
    let driver = SerialPowerDriver(
      runner: power, readback: { await power.readback() }, now: { clock.now },
      pause: { duration in
        #expect(duration == .milliseconds(50))
        clock.advance(by: .seconds(2))
        await power.apply()
      })
    let state = try await driver.setSleepDisabled(true)
    #expect(state.confirmedEnabled)
    #expect(await power.reads == 2)
  }

  @Test func aSettingThatNeverAppliesMismatchesAfterOneReadPastTheDeadline() async {
    let clock = SteppedClock()
    let power = LatePower()
    let driver = SerialPowerDriver(
      runner: power, readback: { await power.readback() }, now: { clock.now },
      pause: { clock.advance(by: $0) })
    await #expect {
      try await driver.setSleepDisabled(true)
    } throws: {
      guard case ClosedLidPowerError.readbackMismatch = $0 else { return false }
      return true
    }
    // Reads every 50 ms from 0 through the deadline at 1 s.
    #expect(await power.reads == 21)
  }

  @Test func exitStatusAndLaunchErrorsArePreserved() async throws {
    let result = try await BoundedProcess.run(
      executable: URL(fileURLWithPath: "/usr/bin/false"), arguments: [], timeout: 1)
    #expect(result.status == 1)
    #expect(!result.timedOut)
    await #expect(throws: (any Error).self) {
      try await BoundedProcess.run(
        executable: URL(fileURLWithPath: "/nonexistent/dilated-program"), arguments: [], timeout: 1)
    }
  }

  @Test func aPendingEnableCannotOvertakeAFollowingReset() async throws {
    let runner = GatedPowerRunner()
    let driver = SerialPowerDriver(runner: runner, readback: { await runner.readback() })
    let enable = Task { try await driver.setSleepDisabled(true) }
    await runner.waitForEnable()
    let disable = await driver.enqueue(.setSleepDisabled(false))
    await runner.releaseEnable()
    _ = try await enable.value
    _ = try await disable.value
    let state = await driver.readback()
    #expect(state.confirmedDisabled)
    let calls = await runner.calls
    #expect(calls == [.setSleepDisabled(true), .setSleepDisabled(false)])
  }
}

private final class TaskContexts: @unchecked Sendable {
  private let lock = NSLock()
  private var seen: [Bool] = []
  var insideATask: [Bool] { lock.withLock { seen } }
  func record() {
    let inside = withUnsafeCurrentTask { $0 != nil }
    lock.withLock { seen.append(inside) }
  }
}

private final class Held: @unchecked Sendable {
  private let lock = NSLock()
  private var taken = false
  func first() -> Bool {
    lock.withLock {
      defer { taken = true }
      return !taken
    }
  }
}

private final class SteppedClock: @unchecked Sendable {
  private let lock = NSLock()
  private var instant = ContinuousClock.now
  var now: ContinuousClock.Instant { lock.withLock { instant } }
  func advance(by duration: Duration) { lock.withLock { instant = instant.advanced(by: duration) } }
}

private actor LatePower: PowerCommandRunning {
  private(set) var reads = 0
  private var applied = false
  func run(_ command: PowerCommand) async throws {}
  func apply() { applied = true }
  func readback() -> ClosedLidReadback {
    reads += 1
    return ClosedLidReadback(effectiveDisabled: applied, storedDisabled: applied)
  }
}

private actor GatedPowerRunner: PowerCommandRunning {
  var calls: [PowerCommand] = []
  private var enabled = false
  private var enableStarted = false
  private var startedWaiter: CheckedContinuation<Void, Never>?
  private var release: CheckedContinuation<Void, Never>?

  func run(_ command: PowerCommand) async throws {
    calls.append(command)
    if command == .setSleepDisabled(true) {
      enableStarted = true
      startedWaiter?.resume()
      startedWaiter = nil
      await withCheckedContinuation { release = $0 }
      enabled = true
    } else if command == .setSleepDisabled(false) {
      enabled = false
    }
  }
  func waitForEnable() async {
    if !enableStarted { await withCheckedContinuation { startedWaiter = $0 } }
  }
  func releaseEnable() {
    release?.resume()
    release = nil
  }
  func readback() -> ClosedLidReadback {
    ClosedLidReadback(effectiveDisabled: enabled, storedDisabled: enabled)
  }
}

private struct PowerPreferencesFixture {
  let directory: URL
  init() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "dilated-power-readback-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
  }
  var domain: CFString { directory.appendingPathComponent("preferences").path as CFString }
  var file: URL { directory.appendingPathComponent("preferences.plist") }
  func writeDisk(_ value: Bool) throws {
    try PropertyListSerialization.data(
      fromPropertyList: ["SystemPowerSettings": ["SleepDisabled": value]],
      format: .binary, options: 0
    ).write(to: file)
  }
  func set(_ value: Any) {
    CFPreferencesSetValue(
      "SystemPowerSettings" as CFString, ["SleepDisabled": value] as CFDictionary,
      domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    #expect(CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost))
  }
  func read() -> Bool? {
    NativeClosedLidPower.storedSleepDisabled(
      domain: domain, user: kCFPreferencesCurrentUser, host: kCFPreferencesAnyHost)
  }
  func remove() {
    CFPreferencesSetValue(
      "SystemPowerSettings" as CFString, nil,
      domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    _ = CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    try? FileManager.default.removeItem(at: directory)
  }
}
