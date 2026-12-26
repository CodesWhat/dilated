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
    let sleeper = PIDReport()
    defer { sleeper.cleanUp() }
    let result = await SupervisedProcess.run(
      executable: URL(fileURLWithPath: "/bin/sh"),
      arguments: [
        "-c", "echo 'execution error: User canceled. (-128)'; sleep 300 & echo $! > \"$0\"",
        sleeper.file.path,
      ],
      environment: environment, capture: .combined, timeout: 300,
      readerGate: { stopRequested in
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !stopRequested(), ContinuousClock.now < deadline { usleep(5_000) }
      })
    #expect(result?.status == 0)
    #expect(result?.timedOut == false)
    #expect(
      result.map { String(decoding: $0.output, as: UTF8.self) }
        == "execution error: User canceled. (-128)\n")
    #expect(sleeper.pid != nil)
  }

  @Test(.timeLimit(.minutes(1)))
  func aDescendantHoldingThePipeStillDoesNotStallTheReturn() async {
    let clock = ContinuousClock()
    var result: SupervisedProcessResult?
    let sleeper = PIDReport()
    defer { sleeper.cleanUp() }
    let elapsed = await clock.measure {
      result = await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: ["-c", "echo hi; sleep 300 & echo $! > \"$0\"", sleeper.file.path],
        environment: environment, capture: .combined, timeout: 300)
    }
    #expect(result.map { String(decoding: $0.output, as: UTF8.self) } == "hi\n")
    // The sleep holds the pipe for 300 s, so returning sooner means the read was stopped.
    #expect(elapsed < .seconds(300))
    #expect(sleeper.pid != nil)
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
    var result: SupervisedProcessResult?
    let elapsed = await ContinuousClock().measure {
      result = await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["1"],
        environment: environment, capture: .discard, timeout: 30, readerGate: nil,
        onWait: { waits.add() })
    }
    #expect(result?.status == 0 && result?.timedOut == false)
    // A pass per 100 ms at most, however long a busy Mac makes the child's second last. A 10 ms
    // poll makes about 90 passes over it.
    #expect(waits.count <= Int(elapsed / .milliseconds(100)) + 2)
  }

  @Test(.timeLimit(.minutes(1)))
  func aChildPastItsDeadlineGetsTermination() async {
    var result: SupervisedProcessResult?
    let elapsed = await ContinuousClock().measure {
      result = await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"],
        environment: environment, capture: .discard, timeout: 0.3)
    }
    #expect(result?.timedOut == true && result?.status == SIGTERM)
    #expect(elapsed >= .milliseconds(300) && elapsed < .seconds(300))
  }

  @Test(.timeLimit(.minutes(1)))
  func aChildThatIgnoresTerminationIsKilledAfterTheGrace() async {
    var result: SupervisedProcessResult?
    let stubborn = PIDReport()
    defer { stubborn.cleanUp() }
    let elapsed = await ContinuousClock().measure {
      result = await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sh"),
        arguments: [
          "-c", "trap '' TERM; echo $$ > \"$0\"; echo ready; exec /bin/sleep 300",
          stubborn.file.path,
        ],
        environment: environment, capture: .combined, timeout: 5)
    }
    #expect(stubborn.isGone)
    #expect(result?.timedOut == true && result?.status == SIGKILL)
    #expect(result.map { String(decoding: $0.output, as: UTF8.self) } == "ready\n")
    #expect(elapsed >= .seconds(5) + SupervisedProcess.terminationGrace)
    #expect(elapsed < .seconds(300))
  }

  @Test(.timeLimit(.minutes(1)))
  func cancellingStopsTheChildWithoutCallingItATimeout() async throws {
    let environment = environment
    let waits = Waits()
    let run = Task {
      await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"],
        environment: environment, capture: .discard, timeout: 300, readerGate: nil,
        onWait: { waits.add() })
    }
    // The first wait means the child is running, so the cancel has something to stop.
    let launched = ContinuousClock.now.advanced(by: .seconds(30))
    while waits.count == 0, ContinuousClock.now < launched {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(waits.count > 0)
    var result: SupervisedProcessResult?
    let elapsed = await ContinuousClock().measure {
      run.cancel()
      result = await run.value
    }
    #expect(result?.status == SIGTERM && result?.timedOut == false)
    #expect(elapsed < .seconds(300))
  }
}
