import Foundation
import Testing

@testable import DilatedCore

struct SupervisedProcessTests {
  private let environment = ["PATH": "/usr/bin:/bin"]

  @Test(.timeLimit(.minutes(1)))
  func outputWrittenBeforeExitIsKeptWhenADescendantHoldsThePipeAndTheReaderIsLate() async {
    // The reader is held back until the drain is told to stop, so the line is still buffered in the
    // pipe when that happens. The backgrounded sleep keeps the write end open, so no end of file
    // ever ends the read on its own.
    let result = await SupervisedProcess.run(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: ["-c", "echo 'execution error: User canceled. (-128)'; sleep 3 &"],
      environment: environment, capture: .combined, timeout: 5,
      readerGate: { stopRequested in
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !stopRequested(), ContinuousClock.now < deadline { usleep(5_000) }
      })
    #expect(result?.status == 0)
    #expect(result?.timedOut == false)
    #expect(
      result.map { String(decoding: $0.output, as: UTF8.self) }
        == "execution error: User canceled. (-128)\n")
  }

  @Test(.timeLimit(.minutes(1)))
  func aDescendantHoldingThePipeStillDoesNotStallTheReturn() async {
    let clock = ContinuousClock()
    var result: SupervisedProcessResult?
    let elapsed = await clock.measure {
      result = await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo hi; sleep 3 &"],
        environment: environment, capture: .combined, timeout: 5)
    }
    #expect(result.map { String(decoding: $0.output, as: UTF8.self) } == "hi\n")
    #expect(elapsed < .seconds(2))
  }

  private final class Waits: @unchecked Sendable {
    private let lock = NSLock()
    private var total = 0
    var count: Int { lock.withLock { total } }
    func add() { lock.withLock { total += 1 } }
  }

  @Test(.timeLimit(.minutes(1)))
  func aRunningChildIsNotPolledEveryFewMilliseconds() async {
    let waits = Waits()
    let result = await SupervisedProcess.run(
      executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["1"],
      environment: environment, capture: .discard, timeout: 30, readerGate: nil,
      onWait: { waits.add() })
    #expect(result?.status == 0 && result?.timedOut == false)
    // A 10 ms poll makes about 90 passes over a one second child.
    #expect(waits.count <= 12)
  }

  @Test(.timeLimit(.minutes(1)))
  func aChildPastItsDeadlineGetsTermination() async {
    var result: SupervisedProcessResult?
    let elapsed = await ContinuousClock().measure {
      result = await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["20"],
        environment: environment, capture: .discard, timeout: 0.3)
    }
    #expect(result?.timedOut == true && result?.status == SIGTERM)
    #expect(elapsed >= .milliseconds(300) && elapsed < .seconds(10))
  }

  @Test(.timeLimit(.minutes(1)))
  func aChildThatIgnoresTerminationIsKilledAfterTheGrace() async {
    var result: SupervisedProcessResult?
    let elapsed = await ContinuousClock().measure {
      result = await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "trap '' TERM; echo ready; exec /bin/sleep 20"],
        environment: environment, capture: .combined, timeout: 1)
    }
    #expect(result?.timedOut == true && result?.status == SIGKILL)
    #expect(result.map { String(decoding: $0.output, as: UTF8.self) } == "ready\n")
    #expect(elapsed >= .seconds(1) + SupervisedProcess.terminationGrace)
    #expect(elapsed < .seconds(10))
  }

  @Test(.timeLimit(.minutes(1)))
  func cancellingStopsTheChildWithoutCallingItATimeout() async throws {
    let environment = environment
    let run = Task {
      await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["20"],
        environment: environment, capture: .discard, timeout: 30)
    }
    try await Task.sleep(for: .milliseconds(300))
    var result: SupervisedProcessResult?
    let elapsed = await ContinuousClock().measure {
      run.cancel()
      result = await run.value
    }
    #expect(result?.status == SIGTERM && result?.timedOut == false)
    #expect(elapsed < .seconds(10))
  }
}
