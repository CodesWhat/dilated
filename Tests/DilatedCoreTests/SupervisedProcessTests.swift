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
}
