import Foundation
import Testing

@testable import DilatedUI

/// `cat` reading a pipe: it runs until the test closes its input, so no test has to signal it.
private final class ShortLivedChild {
  private let process = Process()
  private let input = Pipe()
  var pid: pid_t { process.processIdentifier }
  var isRunning: Bool { process.isRunning }

  init() throws {
    process.executableURL = URL(fileURLWithPath: "/bin/cat")
    process.standardInput = input
    process.standardOutput = FileHandle.nullDevice
    try process.run()
  }

  func quit() { try? input.fileHandleForWriting.close() }

  deinit {
    quit()
    waitForExit(process)
  }
}

@MainActor private final class Reports {
  var pids: [pid_t] = []
}

/// The real source, over processes these tests start. `cat` is no app, as far from
/// `didTerminateApplicationNotification` as an app that hid its Dock icon before quitting.
@MainActor struct AppRunWatchTests {
  @Test func theLiveSourceReportsAProcessExitOnce() async throws {
    let child = try ShortLivedChild()
    let reports = Reports()
    let cancel = RunningAppSource.live.observeTermination(child.pid) { reports.pids.append($0) }
    defer { cancel() }
    child.quit()
    #expect(try await stallTolerantWait(budget: .seconds(10)) { !reports.pids.isEmpty })
    #expect(reports.pids == [child.pid])
  }

  @Test func theLiveSourceReportsNothingOnceCancelled() async throws {
    let cancelled = try ShortLivedChild()
    let watched = try ShortLivedChild()
    let reports = Reports()
    let cancel = RunningAppSource.live.observeTermination(cancelled.pid) { reports.pids.append($0) }
    cancel()
    let other = RunningAppSource.live.observeTermination(watched.pid) { reports.pids.append($0) }
    defer { other() }
    cancelled.quit()
    #expect(try await stallTolerantWait(budget: .seconds(10)) { !cancelled.isRunning })
    // The second child quits after the first, so its report means the first one's had its turn.
    watched.quit()
    #expect(
      try await stallTolerantWait(budget: .seconds(10)) { reports.pids.contains(watched.pid) })
    #expect(reports.pids == [watched.pid])
  }
}
