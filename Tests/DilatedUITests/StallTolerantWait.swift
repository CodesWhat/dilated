import Foundation
import Testing

/// Waits for `condition` on a budget of main actor time, 30 seconds by default, and returns whether
/// it was met. Every test in this process shares the main actor, and others block it for seconds at
/// a time, so a wall-clock deadline can expire during one stall before a finished scan has had a
/// turn. A tick that overshoots the sleep by more than `maxTick` was a stall, so only `maxTick` of
/// it comes off the budget.
@MainActor func stallTolerantWait(
  budget: Duration = .seconds(30), poll: Duration = .milliseconds(10),
  _ condition: @MainActor () throws -> Bool
) async throws -> Bool {
  let clock = ContinuousClock()
  let maxTick = Duration.milliseconds(250)
  var remaining = budget
  while remaining > .zero {
    if try condition() { return true }
    let start = clock.now
    try await Task.sleep(for: poll)
    remaining -= min(start.duration(to: clock.now), maxTick)
  }
  return try condition()
}

@MainActor struct StallTolerantWaitTests {
  @Test func aSingleStallLongerThanTheBudgetStillPasses() async throws {
    var ready = false
    // Queued ahead of the first tick's wake-up, so it blocks the main actor during that sleep.
    DispatchQueue.main.async {
      MainActor.assumeIsolated {
        Thread.sleep(forTimeInterval: 0.3)
        ready = true
      }
    }
    #expect(try await stallTolerantWait(budget: .milliseconds(50)) { ready })
  }

  @Test func aConditionThatNeverHoldsReturnsFalse() async throws {
    #expect(try await !stallTolerantWait(budget: .milliseconds(50)) { false })
  }
}
