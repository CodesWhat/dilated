import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// These tests block the main thread on purpose, which stalls every other `@MainActor` test running
/// in parallel. `scripts/verify.sh` runs them apart from the parallel suites.
@MainActor struct MainActorBlockingTests {
  private let folders = TestFolders()

  @Test func theLeaseExpiresAndRevertsWhileTheMainActorIsBlocked() async throws {
    let fixture = await LocalFixture()
    let controller = fixture.controller()
    defer { controller.invalidate() }
    try await controller.enable(policy: .init())
    #expect(await fixture.runner.readback().confirmedEnabled)
    fixture.clock.advance(by: ClosedLidGovernor.leaseSeconds + 1)
    // Nothing on the main actor runs here: no heartbeat, no refresh, no await.
    blockMainActor(seconds: 0.4)
    #expect(await fixture.runner.readback().confirmedDisabled)
    try await controller.refresh()
    #expect(!controller.active)
  }

  @Test func aBlockedMainActorNeverStallsAnOwnedRestoreRetry() async throws {
    let runner = FakeSudoRunner()
    await runner.setValue(.init(effectiveDisabled: true, storedDisabled: true))
    await runner.deny()
    // Allowed once the first restore has failed, however long the fixture takes to start.
    Task.detached {
      let deadline = ContinuousClock.now.advanced(by: .seconds(90))
      while await runner.disableAttempts == 0, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
      }
      await runner.allow()
    }
    // A stale marker after a reboot: the first restore fails and its state is pushed to a main
    // actor that never gets to run it.
    let fixture = GuardedFixture(
      folders: folders, runner: runner, tickInterval: .milliseconds(5),
      backoff: RetryBackoff(initial: .milliseconds(5), cap: .milliseconds(20)), staleMarker: true)
    defer { fixture.controller.invalidate() }
    // Keep the main actor blocked until the retry lands off it, rather than for a fixed time that a
    // loaded runner can overrun.
    let restored = MainActorBlockRelease()
    Task.detached {
      let deadline = ContinuousClock.now.advanced(by: .seconds(60))
      while await !runner.readback().confirmedDisabled, ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
      }
      restored.release()
    }
    #expect(blockMainActor(until: restored, timeout: 60))
    #expect(await runner.readback().confirmedDisabled)
    #expect(await runner.calls.count > 1)
  }
}

func blockMainActor(seconds: TimeInterval) { Thread.sleep(forTimeInterval: seconds) }

/// Blocks the calling thread until `release` fires or the timeout passes. Returns whether it fired.
func blockMainActor(until release: MainActorBlockRelease, timeout: TimeInterval) -> Bool {
  release.wait(timeout: timeout)
}

final class MainActorBlockRelease: @unchecked Sendable {
  private let semaphore = DispatchSemaphore(value: 0)
  func release() { semaphore.signal() }
  func wait(timeout: TimeInterval) -> Bool { semaphore.wait(timeout: .now() + timeout) == .success }
}
