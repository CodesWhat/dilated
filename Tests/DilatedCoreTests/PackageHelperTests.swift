import Darwin
import Foundation
import Testing

@testable import DilatedCore

struct PackageHelperTests {
  /// Ends the child without `waitUntilExit`, which parks a cooperative thread on a run loop that
  /// can miss the exit and never return. Polls `isRunning` under a deadline, escalating to
  /// SIGKILL, and fails the test instead of hanging when the child will not go.
  private static func stop(_ process: Process) async throws {
    process.terminate()
    let grace = ContinuousClock.now.advanced(by: .seconds(2))
    while process.isRunning && ContinuousClock.now < grace {
      try await Task.sleep(for: .milliseconds(10))
    }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    let reap = ContinuousClock.now.advanced(by: .seconds(5))
    while process.isRunning && ContinuousClock.now < reap {
      try await Task.sleep(for: .milliseconds(10))
    }
    try #require(!process.isRunning, "The child did not exit after SIGKILL.")
  }

  @Test func processCheckRefusesARunningAppEvenWhenWorkspaceCannotSeeIt() async throws {
    let executable = URL(
      fileURLWithPath: "/tmp/Dilated [check]-\(UUID().uuidString).app/Contents/MacOS/DilatedApp")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c", "exec -a \"$1\" /bin/sleep 120", "package-check-test", executable.path,
    ]
    try process.run()
    defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    let pattern = "^" + NSRegularExpression.escapedPattern(for: executable.path) + "($|[[:space:]])"
    var ready = false
    while ContinuousClock.now < deadline {
      let found = try await BoundedProcess.run(
        executable: URL(fileURLWithPath: "/usr/bin/pgrep"),
        arguments: ["-f", pattern], timeout: 0.5)
      if !found.timedOut, found.status == 0 {
        ready = true
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(ready, "The child did not adopt the expected app identity.")
    await #expect(throws: (any Error).self) {
      try await PackageHelperCheck.verifyAppAbsent(executable: executable)
    }
    try await Self.stop(process)
    try await PackageHelperCheck.verifyAppAbsent(executable: executable)
  }

  @Test func onlyConfirmedAbsentServiceAndProcessAllowReplacement() throws {
    let missing = "Could not find service \"com.codeswhat.dilated.helper\" in domain for system"
    try PackageHelperCheck.validate(
      jobStatus: 113, jobError: missing, processStatus: 1, timedOut: false)
    for status: Int32 in [0, 1, 5, 112] {
      #expect(throws: (any Error).self) {
        try PackageHelperCheck.validate(
          jobStatus: status, jobError: missing, processStatus: 1, timedOut: false)
      }
    }
    for processStatus: Int32 in [0, 2, 3] {
      #expect(throws: (any Error).self) {
        try PackageHelperCheck.validate(
          jobStatus: 113, jobError: missing, processStatus: processStatus, timedOut: false)
      }
    }
    #expect(throws: (any Error).self) {
      try PackageHelperCheck.validate(
        jobStatus: 113, jobError: "unknown domain", processStatus: 1, timedOut: false)
    }
    #expect(throws: (any Error).self) {
      try PackageHelperCheck.validate(
        jobStatus: 113, jobError: missing, processStatus: 1, timedOut: true)
    }
  }

  @Test func onlyACleanCouldNotFindAnswerCountsAsAnAbsentJob() {
    let missing = "Could not find service \"com.codeswhat.dilated.helper\" in domain for system"
    #expect(PackageHelperCheck.jobState(status: 0, timedOut: false, detail: "") == .loaded)
    #expect(PackageHelperCheck.jobState(status: 0, timedOut: false, detail: missing) == .loaded)
    #expect(PackageHelperCheck.jobState(status: 113, timedOut: false, detail: missing) == .absent)
    #expect(PackageHelperCheck.jobState(status: 113, timedOut: false, detail: "") == .unknown)
    #expect(
      PackageHelperCheck.jobState(status: 113, timedOut: false, detail: "Operation not permitted")
        == .unknown)
    #expect(PackageHelperCheck.jobState(status: 1, timedOut: false, detail: missing) == .unknown)
    #expect(PackageHelperCheck.jobState(status: 113, timedOut: true, detail: missing) == .unknown)
    #expect(PackageHelperCheck.jobState(status: 0, timedOut: true, detail: "") == .unknown)
  }

  @Test func theRefusalTellsTheUserToRepeatPreparation() {
    do {
      try PackageHelperCheck.validate(
        jobStatus: 0, jobError: "", processStatus: 0, timedOut: false)
      Issue.record("expected a refusal")
    } catch {
      #expect(error.localizedDescription.contains("still registered or running"))
      #expect(error.localizedDescription.contains("Repeat package preparation"))
    }
  }

  @Test func aRunningAppRefusalNamesTheQuitStep() async throws {
    let executable = URL(
      fileURLWithPath: "/tmp/Dilated [msg]-\(UUID().uuidString).app/Contents/MacOS/DilatedApp")
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [
      "-c", "exec -a \"$1\" /bin/sleep 120", "package-check-test", executable.path,
    ]
    try process.run()
    defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    let pattern = "^" + NSRegularExpression.escapedPattern(for: executable.path) + "($|[[:space:]])"
    var ready = false
    while ContinuousClock.now < deadline {
      let found = try await BoundedProcess.run(
        executable: URL(fileURLWithPath: "/usr/bin/pgrep"), arguments: ["-f", pattern],
        timeout: 0.5)
      if !found.timedOut, found.status == 0 {
        ready = true
        break
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    try #require(ready, "The child did not adopt the expected app identity.")
    do {
      try await PackageHelperCheck.verifyAppAbsent(executable: executable)
      Issue.record("expected a refusal")
    } catch {
      #expect(error.localizedDescription.contains("Quit it before replacing the app."))
    }
    try await Self.stop(process)
  }

  @Test func anAppPathNoProcessUsesIsAbsentEvenWithRegexCharactersInIt() async throws {
    let executable = URL(
      fileURLWithPath:
        "/tmp/Dilated (a+b)* [x]-\(UUID().uuidString).app/Contents/MacOS/DilatedApp")
    try await PackageHelperCheck.verifyAppAbsent(executable: executable)
  }

  @Test func theLiveHelperProbeAgreesWithTheStrictCheck() async {
    // Read-only launchctl and pgrep. Whatever this machine has, a loaded job must be refused.
    let state = await PackageHelperCheck.helperJobState()
    if state == .loaded {
      await #expect(throws: (any Error).self) { try await PackageHelperCheck.verifyHelperAbsent() }
    }
    #expect([.loaded, .absent, .unknown].contains(state))
  }
}
