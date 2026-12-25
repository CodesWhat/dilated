import Foundation
import Testing

@testable import DilatedCore

private final class FakeLauncher: UserScriptLaunching, @unchecked Sendable {
  private let lock = NSLock()
  private let result: UserScriptRun
  private var calls: [[String]] = []

  init(_ result: UserScriptRun) { self.result = result }

  var arguments: [[String]] { lock.withLock { calls } }

  func run(arguments: [String]) async -> UserScriptRun {
    lock.withLock { calls.append(arguments) }
    return result
  }
}

private func finished(_ output: String, status: Int32? = nil) -> UserScriptRun {
  .finished(output: output, failureStatus: status)
}

struct MASChannelUserScriptRunnerTests {
  @Test func onAndOffRunTheMatchingVerb() async throws {
    let launcher = FakeLauncher(finished("ok\n"))
    let runner = UserScriptPowerRunner(launcher: launcher, pid: 4242)
    try await runner.run(.setSleepDisabled(true))
    try await runner.run(.setSleepDisabled(false))
    #expect(launcher.arguments == [["on", "4242"], ["off"]])
  }

  @Test func theDefaultPidIsThisProcess() async throws {
    let launcher = FakeLauncher(finished("ok\n"))
    try await UserScriptPowerRunner(launcher: launcher).run(.setSleepDisabled(true))
    #expect(launcher.arguments == [["on", String(getpid())]])
  }

  @Test func revertedMapsToRevertedWhileUnresponsive() async {
    for run in [finished("reverted\n", status: 4), finished("reverted\n")] {
      do {
        try await UserScriptPowerRunner(launcher: FakeLauncher(run)).run(.setSleepDisabled(true))
        Issue.record("expected a throw for \(run)")
      } catch ClosedLidSessionError.revertedWhileUnresponsive {
      } catch {
        Issue.record("expected revertedWhileUnresponsive for \(run), got \(error)")
      }
    }
  }

  @Test func theScriptBeatRunsTheBeatVerb() async throws {
    let launcher = FakeLauncher(finished("ok\n"))
    ClosedLidScriptBeat(launcher: launcher).send()
    for _ in 0..<100 where launcher.arguments.isEmpty {
      try await Task.sleep(for: .milliseconds(20))
    }
    #expect(launcher.arguments == [["beat"]])
  }

  @Test func okIsSuccess() async throws {
    try await UserScriptPowerRunner(launcher: FakeLauncher(finished("ok")))
      .run(.setSleepDisabled(true))
  }

  @Test func norulePermissionAndMissingScriptAreUnavailable() async {
    for run in [finished("norule\n", status: 3), finished("norule\n"), .missing] {
      do {
        try await UserScriptPowerRunner(launcher: FakeLauncher(run)).run(.setSleepDisabled(true))
        Issue.record("expected a throw for \(run)")
      } catch ClosedLidPowerError.permissionUnavailable {
      } catch {
        Issue.record("expected permissionUnavailable for \(run), got \(error)")
      }
    }
  }

  @Test func timeoutIsCommandTimedOut() async {
    do {
      try await UserScriptPowerRunner(launcher: FakeLauncher(.timedOut))
        .run(.setSleepDisabled(false))
      Issue.record("expected a throw")
    } catch ClosedLidPowerError.commandTimedOut {
    } catch {
      Issue.record("expected commandTimedOut, got \(error)")
    }
  }

  @Test func failureKeepsItsStatusAndDefaultsToOne() async {
    let cases: [(UserScriptRun, Int32)] = [
      (finished("failed\n", status: 5), 5), (finished("failed\n", status: 1), 1),
      (finished("garbage", status: nil), 1), (finished("", status: 2), 2),
      (finished("ok", status: 4), 4),
    ]
    for (run, expected) in cases {
      do {
        try await UserScriptPowerRunner(launcher: FakeLauncher(run)).run(.setSleepDisabled(true))
        Issue.record("expected a throw for \(run)")
      } catch ClosedLidPowerError.commandFailed(let status) {
        #expect(status == expected)
      } catch {
        Issue.record("expected commandFailed for \(run), got \(error)")
      }
    }
  }

  @Test func noagentIsARefusalLikeNorule() async {
    for run in [finished("noagent\n", status: 3), finished("noagent\n")] {
      do {
        try await UserScriptPowerRunner(launcher: FakeLauncher(run)).run(.setSleepDisabled(true))
        Issue.record("expected a throw for \(run)")
      } catch ClosedLidPowerError.permissionUnavailable {
      } catch {
        Issue.record("expected permissionUnavailable for \(run), got \(error)")
      }
    }
  }

  @Test func theFirstWordDecidesNotLaterOutput() async throws {
    try await UserScriptPowerRunner(launcher: FakeLauncher(finished("\n  ok extra words")))
      .run(.setSleepDisabled(true))
  }
}

struct MASChannelScriptStateTests {
  @Test func probeMapsEachOutcomeToAState() async {
    let cases: [(UserScriptRun, ClosedLidScriptState)] = [
      (.missing, .scriptMissing),
      (finished("ok\n"), .ready),
      (finished("norule\n", status: 3), .ruleMissing),
      (finished("noagent\n", status: 3), .agentMissing),
      (finished("failed\n", status: 1), .ruleMissing),
      (finished("ok\n", status: 1), .ruleMissing),
      (finished("", status: nil), .ruleMissing),
      (.timedOut, .ruleMissing),
    ]
    for (run, expected) in cases {
      let launcher = FakeLauncher(run)
      let state = await ClosedLidScriptPermission(launcher: launcher).state()
      #expect(state == expected, "\(run)")
      #expect(launcher.arguments == [["probe"]])
    }
  }
}

struct MASChannelScriptContractTests {
  private static let script = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("packaging/mas/dilated-power")

  private func run(_ arguments: [String]) throws -> (status: Int32, out: String, err: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [Self.script.path] + arguments
    let out = Pipe()
    let err = Pipe()
    process.standardOutput = out
    process.standardError = err
    try process.run()
    #expect(waitForExit(process), "The script did not exit.")
    let outData = out.fileHandleForReading.readDataToEndOfFile()
    let errData = err.fileHandleForReading.readDataToEndOfFile()
    return (
      process.terminationStatus,
      String(decoding: outData, as: UTF8.self),
      String(decoding: errData, as: UTF8.self)
    )
  }

  @Test func badArgumentsPrintUsageAndExit64WithoutTouchingSudo() throws {
    let arguments11 = String(repeating: "1", count: 11)
    for arguments in [
      [], ["bogus"], ["begin-removal", "1"], ["finish-removal", "1"], ["on"], ["on", "extra"],
      ["on", "1", "2"], ["on", ""],
      ["on", "-5"],
      ["on", "12a"], ["on", "0"], ["on", arguments11], ["off", "1"], ["beat", "1"],
      ["check", "1"], ["repair", "1"], ["probe", "1"], [""], ["ON"],
    ] {
      let result = try run(arguments)
      #expect(result.status == 64, "\(arguments)")
      #expect(result.out.isEmpty, "\(arguments)")
      #expect(result.err.hasPrefix("usage"), "\(arguments)")
    }
  }

  @Test func theScriptIsExecutableInTheRepo() throws {
    let attributes = try FileManager.default.attributesOfItem(atPath: Self.script.path)
    let mode = (attributes[.posixPermissions] as? NSNumber)?.uint16Value ?? 0
    #expect(mode & 0o111 != 0)
  }
}

/// Drives the real script against a temp HOME. The script honors `DILATED_POWER_TEST_SUDO` and
/// `DILATED_POWER_TEST_WAKE` only when it runs from inside a repo checkout, so these tests point
/// sudo at a recording fake and real sudo is never reached.
///
/// Serialized because every test here blocks its thread on a child process. Run in parallel, the
/// 55 of them held every cooperative thread for seconds at a time and starved the sleeps in the
/// async suites of the other test targets.
@Suite(.serialized)
struct MASChannelRepairScriptTests {
  private static let repo = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  private static let script = repo.appendingPathComponent("packaging/mas/dilated-power")

  private final class Sandbox {
    let home: URL
    let sudoLog: URL
    let fakeSudo: URL
    let fakeLaunchctl: URL
    let launchctlLog: URL
    /// While this file exists the fake launchctl reports the agent as not loaded.
    let agentDown: URL
    var children: [Process] = []

    init() throws {
      let manager = FileManager.default
      home = manager.temporaryDirectory.appendingPathComponent("dilated-power-\(UUID().uuidString)")
      try manager.createDirectory(at: home, withIntermediateDirectories: true)
      sudoLog = home.appendingPathComponent("sudo.log")
      fakeSudo = home.appendingPathComponent("fake-sudo")
      try """
      #!/bin/bash
      echo "$@" >> "\(sudoLog.path)"
      exit 0
      """.write(to: fakeSudo, atomically: true, encoding: .utf8)
      try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeSudo.path)
      launchctlLog = home.appendingPathComponent("launchctl.log")
      agentDown = home.appendingPathComponent("agent-down")
      fakeLaunchctl = home.appendingPathComponent("fake-launchctl")
      try """
      #!/bin/bash
      [ "$1" != warm-up ] || exit 0
      echo "$@" >> "\(launchctlLog.path)"
      [ ! -e "\(agentDown.path)" ]
      """.write(to: fakeLaunchctl, atomically: true, encoding: .utf8)
      try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: fakeLaunchctl.path)
      // The script gives launchctl about a second. macOS checks a new executable on its first run,
      // which on a loaded machine can use that up, so pay for it here.
      let warmUp = try Process.run(fakeLaunchctl, arguments: ["warm-up"])
      #expect(waitForExit(warmUp), "The fake launchctl did not exit.")
    }

    /// Replaces the fake sudo with one that logs every call, then fails the calls whose arguments
    /// contain `pattern` with `message` and `status`. Other calls succeed.
    func failSudo(
      matching pattern: String, message: String = "sudo: a password is required",
      status: Int32 = 1
    ) throws {
      try """
      #!/bin/bash
      echo "$@" >> "\(sudoLog.path)"
      case "$*" in *"\(pattern)"*) echo "\(message)"; exit \(status) ;; esac
      exit 0
      """.write(to: fakeSudo, atomically: true, encoding: .utf8)
    }

    func setAgentLoaded(_ loaded: Bool) {
      if loaded {
        try? FileManager.default.removeItem(at: agentDown)
      } else {
        FileManager.default.createFile(atPath: agentDown.path, contents: Data())
      }
    }

    var launchctlCalls: [String] {
      ((try? String(contentsOf: launchctlLog, encoding: .utf8)) ?? "")
        .split(separator: "\n").map(String.init)
    }

    deinit {
      for child in children where child.isRunning {
        child.terminate()
        waitForExit(child)
      }
      try? FileManager.default.removeItem(at: home)
    }

    var sessionDirectory: URL {
      home.appendingPathComponent("Library/Application Support/dilated-power")
    }
    var sessionFile: URL { sessionDirectory.appendingPathComponent("session") }
    var sudoCalls: [String] {
      ((try? String(contentsOf: sudoLog, encoding: .utf8)) ?? "")
        .split(separator: "\n").map(String.init)
    }

    func spawnSleeper() throws -> Process {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sleep")
      process.arguments = ["600"]
      try process.run()
      children.append(process)
      return process
    }

    func kill(_ process: Process) {
      process.terminate()
      #expect(waitForExit(process), "The child did not exit after terminate.")
    }

    var clockLog: URL { home.appendingPathComponent("clock-probe.log") }

    /// A clock for the lock wait that appends a line per reading and always answers 100, so the
    /// wall-clock cap never trips however slow the machine is and the reading adds no process
    /// beyond the script itself. The lock loop reads it once on entry and once per failed attempt,
    /// so a second line means the verb is parked behind a held lock.
    func probeClock() throws -> String {
      let clock = home.appendingPathComponent("probe-clock")
      try """
      #!/bin/bash
      echo tick >> "\(clockLog.path)"
      echo 100
      """.write(to: clock, atomically: true, encoding: .utf8)
      try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clock.path)
      return clock.path
    }

    /// Blocks until the verb started with `probeClock` is waiting on the lock, or fails the test.
    func tickCount() -> Int {
      ((try? String(contentsOf: clockLog, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    /// `since` is the tick count taken before the verb started, so setup readings don't count.
    func waitUntilQueued(_ process: Process, since baseline: Int = 0, timeout: TimeInterval = 15)
      throws
    {
      let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
      while ContinuousClock.now < deadline {
        if tickCount() - baseline >= 2 { return }
        try #require(process.isRunning, "The verb exited before it queued on the lock.")
        Thread.sleep(forTimeInterval: 0.005)
      }
      Issue.record("The verb never queued on the lock.")
    }

    func run(
      script: URL = MASChannelRepairScriptTests.script, _ arguments: [String],
      wake: Int? = nil, useFakeSudo: Bool = true, environment extra: [String: String] = [:],
      timeout: TimeInterval = 15
    ) throws -> (status: Int32, out: String, err: String) {
      var environment = ["HOME": home.path, "PATH": "/usr/bin:/bin"]
      if useFakeSudo { environment["DILATED_POWER_TEST_SUDO"] = fakeSudo.path }
      environment["DILATED_POWER_TEST_LAUNCHCTL"] = fakeLaunchctl.path
      if let wake { environment["DILATED_POWER_TEST_WAKE"] = String(wake) }
      environment.merge(extra) { _, new in new }
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/bash")
      process.arguments = [script.path] + arguments
      process.environment = environment
      let out = Pipe()
      let err = Pipe()
      process.standardOutput = out
      process.standardError = err
      try process.run()
      #expect(waitForExit(process, timeout: timeout), "The script did not exit.")
      let outData = out.fileHandleForReading.readDataToEndOfFile()
      let errData = err.fileHandleForReading.readDataToEndOfFile()
      return (
        process.terminationStatus,
        String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
        String(decoding: errData, as: UTF8.self)
      )
    }

    func age(_ seconds: TimeInterval) throws {
      try FileManager.default.setAttributes(
        [.modificationDate: Date().addingTimeInterval(-seconds)], ofItemAtPath: sessionFile.path)
    }
  }

  private static func permissions(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? 0
  }

  private static var now: Int { Int(Date().timeIntervalSince1970) }

  @Test func checkWithNoSessionIsNoneAndChangesNothing() throws {
    let box = try Sandbox()
    let result = try box.run(["check"])
    #expect(result.status == 0)
    #expect(result.out == "none")
    #expect(!FileManager.default.fileExists(atPath: box.sessionDirectory.path))
    #expect(box.sudoCalls.isEmpty)
  }

  @Test func onWritesAPrivateSessionAndEnablesSleep() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let result = try box.run(["on", String(child.processIdentifier)])
    #expect(result.out == "ok")
    #expect(result.status == 0)
    #expect(box.sudoCalls == ["/usr/bin/pmset -a disablesleep 1"])
    #expect(try Self.permissions(box.sessionDirectory) == 0o700)
    #expect(try Self.permissions(box.sessionFile) == 0o600)
    let record = try String(contentsOf: box.sessionFile, encoding: .utf8)
    #expect(record.hasPrefix("\(child.processIdentifier) "))
    #expect(try box.run(["check"]).out == "live")
  }

  @Test func onAndProbeRequireTheRepairAgentToBeLoaded() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    box.setAgentLoaded(false)
    let probe = try box.run(["probe"])
    #expect(probe.out == "noagent")
    #expect(probe.status == 3)
    let on = try box.run(["on", String(child.processIdentifier)])
    #expect(on.out == "noagent")
    #expect(on.status == 3)
    // Refused before any session or sudo call.
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))

    box.setAgentLoaded(true)
    let probeEnvironment = ["DILATED_POWER_TEST_SLEEPDISABLED": "0"]
    #expect(try box.run(["probe"], environment: probeEnvironment).out == "ok")
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    let expected = "print gui/\(getuid())/com.codeswhat.dilated.closed-lid-repair"
    #expect(box.launchctlCalls.allSatisfy { $0 == expected })
    #expect(!box.launchctlCalls.isEmpty)
  }

  @Test func probeListsBothDirectionsThenReSetsTheCurrentValue() throws {
    for current in ["0", "1"] {
      let box = try Sandbox()
      let result = try box.run(
        ["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": current])
      #expect(result.out == "ok")
      #expect(
        box.sudoCalls == [
          "-l /usr/bin/pmset -a disablesleep 0", "-l /usr/bin/pmset -a disablesleep 1",
          "-k /usr/bin/pmset -a disablesleep \(current)",
        ])
    }
  }

  @Test func probeReadsAPasswordRequiredRuleAsNoRule() throws {
    let box = try Sandbox()
    // Listing succeeds here. Only actually running the command fails.
    try """
    #!/bin/bash
    echo "$@" >> "\(box.sudoLog.path)"
    case "$*" in *" -l "* | "-l "*) exit 0 ;; esac
    echo "sudo: a password is required"
    exit 1
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
    let result = try box.run(["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": "0"])
    #expect(result.out == "norule")
    #expect(result.status == 3)
    #expect(
      box.sudoCalls == [
        "-l /usr/bin/pmset -a disablesleep 0", "-l /usr/bin/pmset -a disablesleep 1",
        "-k /usr/bin/pmset -a disablesleep 0",
      ])
  }

  @Test func probeRefusesWhenListingEitherDirectionFailsAndNeverRunsTheNoOp() throws {
    for direction in ["0", "1"] {
      let box = try Sandbox()
      try box.failSudo(matching: "-l /usr/bin/pmset -a disablesleep \(direction)", status: 1)
      let result = try box.run(["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": "0"])
      #expect(result.out == "norule")
      #expect(result.status == 3)
      #expect(!box.sudoCalls.contains { $0.hasPrefix("-k ") })
      #expect(box.sudoCalls.first == "-l /usr/bin/pmset -a disablesleep 0")
    }
  }

  @Test func probeReportsAnUnexpectedSudoFailureAsFailed() throws {
    let box = try Sandbox()
    try box.failSudo(matching: "-k ", message: "sudo: boom", status: 2)
    let result = try box.run(["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": "1"])
    #expect(result.out == "failed")
    #expect(result.status == 2)
  }

  @Test func aRefusedOnRemovesTheSessionAndLeavesNoTombstone() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try box.failSudo(matching: "disablesleep 1")
    let result = try box.run(["on", String(child.processIdentifier)])
    #expect(result.out == "norule")
    #expect(result.status == 3)
    #expect(box.sudoCalls == ["/usr/bin/pmset -a disablesleep 1"])
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(try box.run(["check"]).out == "none")
  }

  @Test func aRepeatOnWhosePmsetFailsKeepsTheEarlierSession() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let pid = String(child.processIdentifier)
    #expect(try box.run(["on", pid]).out == "ok")
    try box.failSudo(matching: "disablesleep 1")
    let repeated = try box.run(["on", pid])
    #expect(repeated.out == "norule")
    #expect(repeated.status == 3)
    // The first enable still holds, so its record stays for check and repair.
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(try box.run(["check"]).out == "live")
    box.kill(child)
    #expect(try box.run(["repair"]).out == "reverted")
    let off = box.sudoCalls.filter { $0.hasSuffix("disablesleep 0") }
    #expect(off == ["/usr/bin/pmset -a disablesleep 0"])
  }

  @Test func anOnThatFailsForAnotherReasonAlsoCleansUpAndSaysFailed() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try box.failSudo(matching: "disablesleep 1", message: "pmset: error", status: 5)
    let result = try box.run(["on", String(child.processIdentifier)])
    #expect(result.out == "failed")
    #expect(result.status == 5)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func probeWithARuleForOnlyOneDirectionWritesNothing() throws {
    for denied in ["0", "1"] {
      let box = try Sandbox()
      try """
      #!/bin/bash
      echo "$@" >> "\(box.sudoLog.path)"
      case "$*" in "-l /usr/bin/pmset -a disablesleep \(denied)") exit 1 ;; esac
      exit 0
      """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
      let result = try box.run(
        ["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": "0"])
      #expect(result.out == "norule")
      #expect(result.status == 3)
      #expect(box.sudoCalls.allSatisfy { $0.hasPrefix("-l ") })
    }
  }

  @Test func probeWithAnUnreadableSleepStateFailsWithoutRunningTheNoOp() throws {
    let box = try Sandbox()
    let result = try box.run(["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": ""])
    #expect(result.out == "failed")
    #expect(result.status == 1)
    #expect(box.sudoCalls.allSatisfy { $0.hasPrefix("-l ") })
  }

  @Test func probeWithDifferentEffectiveAndStoredValuesFailsWithoutRunningTheNoOp() throws {
    for (effective, stored) in [("0", "1"), ("1", "0"), ("0", "")] {
      let box = try Sandbox()
      let result = try box.run(
        ["probe"],
        environment: [
          "DILATED_POWER_TEST_SLEEPDISABLED": effective,
          "DILATED_POWER_TEST_STORED_SLEEPDISABLED": stored,
        ])
      #expect(result.out == "failed")
      #expect(result.status == 1)
      #expect(box.sudoCalls.allSatisfy { $0.hasPrefix("-l ") })
    }
  }

  @Test func probeWithAMatchingStoredValueRunsTheNoOp() throws {
    let box = try Sandbox()
    let result = try box.run(
      ["probe"],
      environment: [
        "DILATED_POWER_TEST_SLEEPDISABLED": "1", "DILATED_POWER_TEST_STORED_SLEEPDISABLED": "1",
      ])
    #expect(result.out == "ok")
    #expect(
      box.sudoCalls == [
        "-l /usr/bin/pmset -a disablesleep 0", "-l /usr/bin/pmset -a disablesleep 1",
        "-k /usr/bin/pmset -a disablesleep 1",
      ])
  }

  @Test func probeWhileTheLockIsBusyWritesNothing() throws {
    let box = try Sandbox()
    let lock = box.sessionDirectory.appendingPathComponent("lock.d")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    let result = try box.run(
      ["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": "0"])
    #expect(result.out == "busy")
    #expect(result.status == 1)
    #expect(box.sudoCalls.isEmpty)
    // The busy holder's lock is left alone.
    #expect(FileManager.default.fileExists(atPath: lock.path))
  }

  private static func marker(_ box: Sandbox) -> URL {
    box.sessionDirectory.appendingPathComponent("removal")
  }

  @Test func beginRemovalWritesTheMarkerRestoresSleepAndClearsTheSession() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    let result = try box.run(["begin-removal"])
    #expect(result.out == "ok")
    #expect(result.status == 0)
    #expect(
      box.sudoCalls == ["/usr/bin/pmset -a disablesleep 1", "/usr/bin/pmset -a disablesleep 0"])
    #expect(FileManager.default.fileExists(atPath: Self.marker(box).path))
    // The session stays until finish-removal, so a retry is still ours.
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(try box.run(["finish-removal"]).out == "ok")
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(try box.run(["check"]).out == "none")
    // The marker persists across runs, and off and repair still work.
    let refused = try box.run(["on", String(child.processIdentifier)])
    #expect(refused.out == "noagent")
    #expect(refused.status == 3)
    #expect(try box.run(["probe"]).out == "noagent")
    #expect(try box.run(["off"]).out == "ok")
    #expect(try box.run(["repair"]).out == "")
    #expect(FileManager.default.fileExists(atPath: Self.marker(box).path))
  }

  @Test func beginRemovalWithoutARuleStillBlocksEnables() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    try """
    #!/bin/bash
    echo "sudo: a password is required"
    exit 1
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
    let result = try box.run(["begin-removal"])
    #expect(result.out == "norule")
    #expect(FileManager.default.fileExists(atPath: Self.marker(box).path))
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "noagent")
  }

  @Test func beginRemovalLeavesAForeignDisableAloneWhenNoSessionIsOurs() throws {
    let box = try Sandbox()
    let result = try box.run(["begin-removal"])
    #expect(result.out == "none")
    #expect(result.status == 0)
    #expect(box.sudoCalls.isEmpty)
    #expect(FileManager.default.fileExists(atPath: Self.marker(box).path))
  }

  @Test func aStaleTombstoneWithNoSessionIsNotOurs() throws {
    let box = try Sandbox()
    let tombstone = box.sessionDirectory.appendingPathComponent("tombstone")
    try FileManager.default.createDirectory(
      at: box.sessionDirectory, withIntermediateDirectories: true)
    try "reverted 7\n".write(to: tombstone, atomically: true, encoding: .utf8)
    // Another app disabled sleep after the old repair: nothing here may touch it.
    let result = try box.run(["begin-removal"])
    #expect(result.out == "none")
    #expect(box.sudoCalls.isEmpty)
    #expect(FileManager.default.fileExists(atPath: tombstone.path))
  }

  @Test func aRetryAfterBeginRemovalStillAnswersOkUntilFinishRemoval() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    #expect(try box.run(["begin-removal"]).out == "ok")
    // The companion's readback failed and it retries: the session is still there.
    #expect(try box.run(["begin-removal"]).out == "ok")
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(try box.run(["finish-removal"]).out == "ok")
    #expect(try box.run(["begin-removal"]).out == "none")
    #expect(
      box.sudoCalls == [
        "/usr/bin/pmset -a disablesleep 1", "/usr/bin/pmset -a disablesleep 0",
        "/usr/bin/pmset -a disablesleep 0",
      ])
  }

  @Test func anOnQueuedDuringRemovalIsRefusedAfterRemovalFinishesAndNeverEnables() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    // Remove holds the lock; `on` starts (no marker yet, agent loaded) and queues behind it.
    let lock = box.sessionDirectory.appendingPathComponent("lock.d")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    let on = Process()
    on.executableURL = URL(fileURLWithPath: "/bin/bash")
    on.arguments = [Self.script.path, "on", String(child.processIdentifier)]
    on.environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin",
      "DILATED_POWER_TEST_SUDO": box.fakeSudo.path,
      "DILATED_POWER_TEST_LAUNCHCTL": box.fakeLaunchctl.path,
      "DILATED_POWER_TEST_CLOCK": try box.probeClock(),
    ]
    let out = Pipe()
    on.standardOutput = out
    try on.run()
    try box.waitUntilQueued(on)
    #expect(on.isRunning)
    // Remove finishes: agent booted out, lock released. The marker is still on disk.
    try "removing\n".write(to: Self.marker(box), atomically: true, encoding: .utf8)
    box.setAgentLoaded(false)
    try FileManager.default.removeItem(at: lock)
    #expect(waitForExit(on), "The script did not exit.")
    let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "noagent")
    #expect(on.terminationStatus == 3)
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func anOnQueuedBehindALockRechecksTheAgentUnderTheLock() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let lock = box.sessionDirectory.appendingPathComponent("lock.d")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    let on = Process()
    on.executableURL = URL(fileURLWithPath: "/bin/bash")
    on.arguments = [Self.script.path, "on", String(child.processIdentifier)]
    on.environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin",
      "DILATED_POWER_TEST_SUDO": box.fakeSudo.path,
      "DILATED_POWER_TEST_LAUNCHCTL": box.fakeLaunchctl.path,
      "DILATED_POWER_TEST_CLOCK": try box.probeClock(),
    ]
    let out = Pipe()
    on.standardOutput = out
    try on.run()
    try box.waitUntilQueued(on)
    // The agent went away with no marker (a hand-deleted one): the agent check still refuses.
    box.setAgentLoaded(false)
    try FileManager.default.removeItem(at: lock)
    #expect(waitForExit(on), "The script did not exit.")
    let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "noagent")
    #expect(box.sudoCalls.isEmpty)
  }

  @Test func aFailedMarkerWritePrintsFailed() throws {
    let box = try Sandbox()
    try FileManager.default.createDirectory(
      at: box.sessionDirectory, withIntermediateDirectories: true)
    let marker = Self.marker(box)
    try "removing\n".write(to: marker, atomically: true, encoding: .utf8)
    // mv can't replace an immutable file, so write_atomic fails under set -e.
    try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: marker.path)
    defer {
      try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: marker.path)
    }
    let result = try box.run(["begin-removal"])
    #expect(result.out == "failed")
    #expect(result.status == 1)
    #expect(box.sudoCalls.isEmpty)
  }

  @Test func aSlowLaunchctlKeepsOnInsideTheAppTimeout() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try """
    #!/bin/bash
    exec /bin/sleep 30
    """.write(to: box.fakeLaunchctl, atomically: true, encoding: .utf8)
    let started = Date()
    // The lock is free, so the scripted clock only keeps a loaded runner from tripping the lock's
    // wall-clock cap (covered by its own tests) before the launchctl check this test is about.
    let result = try box.run(
      ["on", String(child.processIdentifier)],
      environment: ["DILATED_POWER_TEST_CLOCK": try box.probeClock()])
    // The launchctl hangs for 30 seconds. The script cuts it off after about a second of its own
    // ticks, which is under the app's 3 second timeout on an idle machine. Every tick is a
    // spawned process, so a loaded runner stretches that; 10 seconds still separates "cut off"
    // from "waited out the hang" by a wide margin without a flaky wall-clock edge.
    #expect(Date().timeIntervalSince(started) < 10)
    #expect(result.out == "noagent")
    #expect(result.status == 3)
    #expect(box.sudoCalls.isEmpty)
  }

  /// The app-timeout contract is about the script's own decision: it gives up on a held lock after
  /// a fixed number of 0.1s tries (about 1s of sleeping, plus the 1s launchctl allowance), under the
  /// app's 3 second timeout. A wall-clock bound around the whole spawn measures the machine's load
  /// instead, so this counts the script's lock-clock readings (one on entry, one per failed attempt)
  /// and keeps only a generous wall bound as a hang guard.
  @Test func aHeldLockMakesOnAnswerBusyInsideTheAppTimeout() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try FileManager.default.createDirectory(
      at: box.sessionDirectory.appendingPathComponent("lock.d"),
      withIntermediateDirectories: true)
    let started = Date()
    let result = try box.run(
      ["on", String(child.processIdentifier)],
      environment: ["DILATED_POWER_TEST_CLOCK": try box.probeClock()])
    #expect(Date().timeIntervalSince(started) < 30)
    let readings =
      ((try? String(contentsOf: box.clockLog, encoding: .utf8)) ?? "")
      .split(separator: "\n").count
    // 10 tries of 0.1s, then the failed attempt that gives up: 1 entry reading + 11 loop readings.
    #expect(readings == 12)
    #expect(result.out == "busy")
    #expect(result.status == 1)
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  /// A scripted clock for the lock's wall-clock cap: the first reading is 100, every later one is
  /// `later`, so the cap passes (or not) at a fixed point instead of depending on machine load.
  private static func scriptedClock(_ box: Sandbox, later: Int) throws -> String {
    let counter = box.home.appendingPathComponent("clock-count")
    let clock = box.home.appendingPathComponent("fake-clock")
    try """
    #!/bin/bash
    n=$(cat "\(counter.path)" 2>/dev/null || echo 0)
    echo $((n + 1)) > "\(counter.path)"
    if [ "$n" -eq 0 ]; then echo 100; else echo \(later); fi
    """.write(to: clock, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: clock.path)
    return clock.path
  }

  @Test func aLockAcquiredAfterTheWallClockCapAnswersBusyAndReleasesIt() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let clock = try Self.scriptedClock(box, later: 103)
    let result = try box.run(
      ["on", String(child.processIdentifier)], environment: ["DILATED_POWER_TEST_CLOCK": clock])
    #expect(result.out == "busy")
    #expect(result.status == 1)
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(
      !FileManager.default.fileExists(
        atPath: box.sessionDirectory.appendingPathComponent("lock.d").path))
    // Nothing is left to block the next verb.
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
  }

  @Test func aHolderThatLostItsLockDoesNotReleaseTheNewHoldersLock() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let lock = box.sessionDirectory.appendingPathComponent("lock.d")
    // While `on` holds the lock inside sudo, lock.d is replaced by someone else's.
    try """
    #!/bin/bash
    echo "$@" >> "\(box.sudoLog.path)"
    rm -rf "\(lock.path)"
    mkdir "\(lock.path)"
    echo other-holder > "\(lock.path)/owner"
    exit 0
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    #expect(FileManager.default.fileExists(atPath: lock.path))
    let owner = try String(contentsOf: lock.appendingPathComponent("owner"), encoding: .utf8)
    #expect(owner.trimmingCharacters(in: .whitespacesAndNewlines) == "other-holder")
  }

  @Test func aLockAcquiredInsideTheWallClockCapStillEnables() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let clock = try Self.scriptedClock(box, later: 101)
    let result = try box.run(
      ["on", String(child.processIdentifier)], environment: ["DILATED_POWER_TEST_CLOCK": clock])
    #expect(result.out == "ok")
    #expect(box.sudoCalls == ["/usr/bin/pmset -a disablesleep 1"])
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func theSessionIdentityDoesNotDependOnTheTimeZone() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let pid = String(child.processIdentifier)
    #expect(try box.run(["on", pid], environment: ["TZ": "America/New_York"]).out == "ok")
    #expect(try box.run(["check"], environment: ["TZ": "Asia/Tokyo"]).out == "live")
  }

  // MARK: Lock interleavings

  /// A hook for the script's step seams. `block.<step>` in the directory pauses a process at that
  /// step until `go.<step>` appears, and `hit.<step>` says it got there.
  private static func hookScript(_ box: Sandbox) throws -> (script: String, directory: URL) {
    let directory = box.home.appendingPathComponent("hook")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let script = box.home.appendingPathComponent("step-hook")
    try """
    #!/bin/bash
    d="\(directory.path)"
    : > "$d/hit.$1"
    if [ -e "$d/block.$1" ]; then
      for _ in $(seq 400); do [ -e "$d/go.$1" ] && break; sleep 0.05; done
    fi
    exit 0
    """.write(to: script, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
    return (script.path, directory)
  }

  private struct Running {
    let process: Process
    let out: Pipe
    func finish() -> String {
      #expect(waitForExit(process, timeout: 30), "The script did not exit.")
      return String(
        decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self
      ).trimmingCharacters(in: .whitespacesAndNewlines)
    }
  }

  private static func start(
    _ box: Sandbox, _ arguments: [String], script: URL = MASChannelRepairScriptTests.script,
    environment extra: [String: String] = [:]
  ) throws -> Running {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [script.path] + arguments
    var environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin",
      "DILATED_POWER_TEST_SUDO": box.fakeSudo.path,
      "DILATED_POWER_TEST_LAUNCHCTL": box.fakeLaunchctl.path,
    ]
    environment.merge(extra) { _, new in new }
    process.environment = environment
    let out = Pipe()
    process.standardOutput = out
    try process.run()
    return Running(process: process, out: out)
  }

  private static func waitFor(_ url: URL, _ what: String) throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while !FileManager.default.fileExists(atPath: url.path), ContinuousClock.now < deadline {
      Thread.sleep(forTimeInterval: 0.005)
    }
    try #require(FileManager.default.fileExists(atPath: url.path), "Never reached: \(what)")
  }

  private static func release(_ directory: URL, _ step: String) {
    FileManager.default.createFile(
      atPath: directory.appendingPathComponent("go.\(step)").path, contents: Data())
  }

  private static func owner(of lock: URL) -> String? {
    (try? String(contentsOf: lock.appendingPathComponent("owner"), encoding: .utf8))?
      .trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func lockDirectory(_ box: Sandbox) -> URL {
    box.sessionDirectory.appendingPathComponent("lock.d")
  }

  private static func plantLegacyLock(
    _ box: Sandbox, owner: String?, age: TimeInterval
  ) throws -> URL {
    let lock = lockDirectory(box)
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    if let owner {
      try "\(owner)\n".write(
        to: lock.appendingPathComponent("owner"), atomically: true, encoding: .utf8)
    }
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: lock.path)
    return lock
  }

  /// A fake sudo that logs `start <n>` and `end <n>` around a pause, so overlapping holders show up
  /// as two starts in a row.
  private static func slowSudo(_ box: Sandbox, log: URL, pause: String) throws {
    try """
    #!/bin/bash
    echo "$@" >> "\(box.sudoLog.path)"
    echo "start $$" >> "\(log.path)"
    sleep \(pause)
    echo "end $$" >> "\(log.path)"
    exit 0
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
  }

  @Test func concurrentTakersNeverHoldTheLockTogether() throws {
    let box = try Sandbox()
    let log = box.home.appendingPathComponent("critical.log")
    try Self.slowSudo(box, log: log, pause: "0.1")
    // Every `off` runs pmset under the lock. Their waits are long enough to queue four of them.
    let runs = try (0..<4).map { _ in try Self.start(box, ["off"]) }
    for run in runs { #expect(run.finish() == "ok") }
    let lines = ((try? String(contentsOf: log, encoding: .utf8)) ?? "")
      .split(separator: "\n").map { String($0.split(separator: " ")[0]) }
    #expect(lines.count == 8)
    #expect(lines == Array(repeating: ["start", "end"], count: 4).flatMap { $0 })
    #expect(!FileManager.default.fileExists(atPath: Self.lockDirectory(box).path))
  }

  @Test func aTakerParkedBetweenTheFlockAndTheLockDirectoryStillExcludesOthers() throws {
    let box = try Sandbox()
    let hook = try Self.hookScript(box)
    FileManager.default.createFile(
      atPath: hook.directory.appendingPathComponent("block.flock-held").path, contents: Data())
    let holder = try Self.start(box, ["off"], environment: ["DILATED_POWER_TEST_HOOK": hook.script])
    try Self.waitFor(hook.directory.appendingPathComponent("hit.flock-held"), "holder")
    // The holder owns the flock but hasn't made lock.d yet: the other verb still can't get in.
    #expect(!FileManager.default.fileExists(atPath: Self.lockDirectory(box).path))
    let child = try box.spawnSleeper()
    let blocked = try box.run(["on", String(child.processIdentifier)])
    #expect(blocked.out == "busy")
    #expect(blocked.status == 1)
    #expect(box.sudoCalls.isEmpty)
    Self.release(hook.directory, "flock-held")
    #expect(holder.finish() == "ok")
    #expect(box.sudoCalls == ["/usr/bin/pmset -a disablesleep 0"])
    #expect(!FileManager.default.fileExists(atPath: Self.lockDirectory(box).path))
  }

  @Test func theLockFileIsPrivateAndKeptBetweenRuns() throws {
    let box = try Sandbox()
    #expect(try box.run(["off"]).out == "ok")
    let lock = box.sessionDirectory.appendingPathComponent("lock")
    #expect(try Self.permissions(lock) == 0o600)
    let before = try FileManager.default.attributesOfItem(atPath: lock.path)[.systemFileNumber]
    #expect(try box.run(["off"]).out == "ok")
    let after = try FileManager.default.attributesOfItem(atPath: lock.path)[.systemFileNumber]
    #expect((before as? NSNumber) == (after as? NSNumber))
  }

  /// A verb parked at the gate holds the lock the way `begin-removal` does: it has taken it and
  /// waits for `go`.
  private static func startGated(_ box: Sandbox) throws -> (run: Running, gate: URL) {
    let gate = box.home.appendingPathComponent("gate")
    try FileManager.default.createDirectory(at: gate, withIntermediateDirectories: true)
    let run = try start(box, ["begin-removal"], environment: ["DILATED_POWER_TEST_GATE": gate.path])
    // Registered before the wait, so a wait that throws can't leave the holder running.
    box.children.append(run.process)
    try waitFor(gate.appendingPathComponent("locked"), "begin-removal taking the lock")
    return (run, gate)
  }

  @Test func aHeldLockMakesOnAndProbeAnswerBusy() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let hook = try Self.hookScript(box)
    FileManager.default.createFile(
      atPath: hook.directory.appendingPathComponent("block.lock-held").path, contents: Data())
    let holder = try Self.start(box, ["off"], environment: ["DILATED_POWER_TEST_HOOK": hook.script])
    try Self.waitFor(hook.directory.appendingPathComponent("hit.lock-held"), "holder")
    let on = try box.run(["on", String(child.processIdentifier)])
    #expect(on.out == "busy")
    #expect(on.status == 1)
    let probe = try box.run(["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": "0"])
    #expect(probe.out == "busy")
    #expect(probe.status == 1)
    #expect(box.sudoCalls.isEmpty)
    // The holder's lock is untouched by the verbs that gave up.
    #expect(Self.owner(of: Self.lockDirectory(box))?.hasPrefix("lockf ") == true)
    Self.release(hook.directory, "lock-held")
    #expect(holder.finish() == "ok")
    #expect(!FileManager.default.fileExists(atPath: Self.lockDirectory(box).path))
  }

  @Test func aKilledHoldersLockIsTakeableAtOnce() throws {
    let box = try Sandbox()
    let held = try Self.startGated(box)
    kill(held.run.process.processIdentifier, SIGKILL)
    #expect(waitForExit(held.run.process), "The holder did not die.")
    // Nothing cleaned up after it: its lock.d is still there, tagged as a holder's here.
    #expect(Self.owner(of: Self.lockDirectory(box))?.hasPrefix("lockf ") == true)
    let started = ContinuousClock.now
    #expect(try box.run(["finish-removal"]).out == "ok")
    // No wait on a staleness window: the next verb got in on its first or second try.
    #expect(ContinuousClock.now - started < .seconds(10))
    #expect(!FileManager.default.fileExists(atPath: Self.lockDirectory(box).path))
  }

  @Test func aKilledHolderKeepsTheLockUntilItsPmsetFinishes() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let marker = box.home.appendingPathComponent("in-sudo")
    let sudoPid = box.home.appendingPathComponent("sudo-pid")
    let sudoGo = box.home.appendingPathComponent("sudo-go")
    // A pmset that is still running when its shell dies, held until the test lets it finish.
    try """
    #!/bin/bash
    echo $$ > "\(sudoPid.path)"
    : > "\(marker.path)"
    for _ in $(seq 400); do [ -e "\(sudoGo.path)" ] && break; sleep 0.05; done
    exit 0
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
    let holder = try Self.start(box, ["on", String(child.processIdentifier)])
    try Self.waitFor(marker, "on inside sudo")
    defer { FileManager.default.createFile(atPath: sudoGo.path, contents: Data()) }
    kill(holder.process.processIdentifier, SIGKILL)
    #expect(waitForExit(holder.process), "The holder did not die.")
    let orphan = Int32(
      (try String(contentsOf: sudoPid, encoding: .utf8))
        .trimmingCharacters(in: .whitespacesAndNewlines))
    let pending = try #require(orphan)
    // The enable can still land, so a restore must not get in ahead of it.
    let blocked = try box.run(["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": "0"])
    #expect(blocked.out == "busy")
    #expect(box.sudoCalls.isEmpty)
    // Once pmset is done the lock is free at once, with no staleness window to wait out.
    FileManager.default.createFile(atPath: sudoGo.path, contents: Data())
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while kill(pending, 0) == 0 && ContinuousClock.now < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    #expect(try box.run(["finish-removal"]).out == "ok")
  }

  @Test func aHolderKilledBetweenMkdirAndTheOwnerRecordLeavesALockTheNextTakerAdopts() throws {
    let box = try Sandbox()
    let hook = try Self.hookScript(box)
    FileManager.default.createFile(
      atPath: hook.directory.appendingPathComponent("block.dir-made").path, contents: Data())
    let holder = try Self.start(box, ["off"], environment: ["DILATED_POWER_TEST_HOOK": hook.script])
    try Self.waitFor(hook.directory.appendingPathComponent("hit.dir-made"), "holder")
    defer { Self.release(hook.directory, "dir-made") }
    kill(holder.process.processIdentifier, SIGKILL)
    #expect(waitForExit(holder.process), "The holder did not die.")
    let lock = Self.lockDirectory(box)
    // A fresh lock.d with no owner record, which alone is what a live legacy holder looks like.
    #expect(FileManager.default.fileExists(atPath: lock.path))
    #expect(Self.owner(of: lock) == nil)
    #expect(
      FileManager.default.fileExists(
        atPath: box.sessionDirectory.appendingPathComponent("lock.claim").path))
    let started = ContinuousClock.now
    #expect(try box.run(["off"]).out == "ok")
    #expect(ContinuousClock.now - started < .seconds(10))
    #expect(!FileManager.default.fileExists(atPath: lock.path))
    #expect(
      !FileManager.default.fileExists(
        atPath: box.sessionDirectory.appendingPathComponent("lock.claim").path))
  }

  @Test func aLegacyHolderWithoutAnOwnerRecordStaysBusyAndLeavesNoBreadcrumb() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let lock = try Self.plantLegacyLock(box, owner: nil, age: 1)
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "busy")
    #expect(FileManager.default.fileExists(atPath: lock.path))
    #expect(
      !FileManager.default.fileExists(
        atPath: box.sessionDirectory.appendingPathComponent("lock.claim").path))
  }

  @Test func adoptingALegacyLockThatVanishedLeavesNoStrayFile() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let hook = try Self.hookScript(box)
    FileManager.default.createFile(
      atPath: hook.directory.appendingPathComponent("block.adopting").path, contents: Data())
    let lock = try Self.plantLegacyLock(box, owner: "crashed-holder", age: 300)
    let taker = try Self.start(
      box, ["on", String(child.processIdentifier)],
      environment: ["DILATED_POWER_TEST_HOOK": hook.script])
    try Self.waitFor(hook.directory.appendingPathComponent("hit.adopting"), "taker")
    // The legacy script finished and removed its stale lock after the taker approved it.
    try FileManager.default.removeItem(at: lock)
    Self.release(hook.directory, "adopting")
    #expect(taker.finish() == "ok")
    var isDirectory: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: lock.path, isDirectory: &isDirectory)
    #expect(!exists, "lock.d was left behind (as a directory: \(isDirectory.boolValue)).")
  }

  @Test func aTerminatedHolderRemovesItsLockDirectory() throws {
    let box = try Sandbox()
    let held = try Self.startGated(box)
    held.run.process.terminate()
    #expect(waitForExit(held.run.process), "The holder did not exit.")
    #expect(held.run.process.terminationStatus == 143)
    #expect(!FileManager.default.fileExists(atPath: Self.lockDirectory(box).path))
  }

  @Test func aHolderThatLostItsLockDirectoryDoesNotTouchTheNewOnesAndFreesTheFlock() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let lock = Self.lockDirectory(box)
    // While `on` is inside sudo, a legacy script that judged lock.d stale replaces it.
    try """
    #!/bin/bash
    echo "$@" >> "\(box.sudoLog.path)"
    rm -rf "\(lock.path)"
    mkdir "\(lock.path)"
    echo legacy-holder > "\(lock.path)/owner"
    exit 0
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    #expect(Self.owner(of: lock) == "legacy-holder")
    // The flock went with the process, so the only thing in the way now is the legacy lock.d.
    try FileManager.default.setAttributes(
      [.modificationDate: Date(timeIntervalSinceNow: -300)], ofItemAtPath: lock.path)
    #expect(try box.run(["finish-removal"]).out == "ok")
  }

  // MARK: Legacy lock.d

  @Test func aFreshLegacyLockIsBusyAndLeftAlone() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    for owner in [nil, "1234.5.6"] {
      let lock = try Self.plantLegacyLock(box, owner: owner, age: 5)
      #expect(try box.run(["on", String(child.processIdentifier)]).out == "busy")
      #expect(FileManager.default.fileExists(atPath: lock.path))
      #expect(Self.owner(of: lock) == owner)
      try FileManager.default.removeItem(at: lock)
    }
    #expect(box.sudoCalls.isEmpty)
  }

  @Test func aStaleLegacyLockIsAdoptedInPlaceWithoutNesting() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    for owner in [nil, "crashed-holder"] {
      let lock = try Self.plantLegacyLock(box, owner: owner, age: 300)
      // A directory inside it would be what a rename onto lock.d leaves behind.
      #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
      #expect(!FileManager.default.fileExists(atPath: lock.path))
      let leftovers = try FileManager.default.contentsOfDirectory(
        atPath: box.sessionDirectory.path)
      #expect(!leftovers.contains { $0.hasPrefix("lock.stale") })
      try FileManager.default.removeItem(at: box.sessionFile)
    }
  }

  @Test func aStaleLegacyLockReplacedAfterItWasJudgedIsLeftAlone() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let hook = try Self.hookScript(box)
    FileManager.default.createFile(
      atPath: hook.directory.appendingPathComponent("block.stale-seen").path, contents: Data())
    let lock = try Self.plantLegacyLock(box, owner: "crashed-holder", age: 300)
    let taker = try Self.start(
      box, ["on", String(child.processIdentifier)],
      environment: ["DILATED_POWER_TEST_HOOK": hook.script])
    try Self.waitFor(hook.directory.appendingPathComponent("hit.stale-seen"), "taker")
    // A legacy holder replaced the crashed lock after the taker looked.
    try FileManager.default.removeItem(at: lock)
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    try "fresh-holder\n".write(
      to: lock.appendingPathComponent("owner"), atomically: true, encoding: .utf8)
    Self.release(hook.directory, "stale-seen")
    #expect(taker.finish() == "busy")
    #expect(Self.owner(of: lock) == "fresh-holder")
    let nested = try FileManager.default.contentsOfDirectory(atPath: lock.path)
    #expect(nested == ["owner"])
    #expect(box.sudoCalls.isEmpty)
  }

  @Test func aLeftoverFromACrashedHolderHereIsAdoptedWithoutWaiting() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    // Fresh, so the 60s rule would call it live. The flock says its holder is gone.
    let lock = try Self.plantLegacyLock(box, owner: "lockf 99999.1.2", age: 0)
    let started = ContinuousClock.now
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    #expect(ContinuousClock.now - started < .seconds(10))
    #expect(!FileManager.default.fileExists(atPath: lock.path))
  }

  @Test func aHolderHereKeepsALegacyScriptOutOfItsLock() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let legacy = try Self.installLegacyScript(box)
    let held = try Self.startGated(box)
    // Build 18's mkdir fails while lock.d exists, so it retries and then refuses.
    let result = try box.run(script: legacy, ["on", String(child.processIdentifier)], timeout: 40)
    #expect(result.out == "failed")
    #expect(box.sudoCalls.isEmpty)
    FileManager.default.createFile(
      atPath: held.gate.appendingPathComponent("go").path, contents: Data())
    #expect(held.run.finish() == "none")
  }

  @Test func aLegacyHolderKeepsTheScriptHereOutOfItsLock() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let legacy = try Self.installLegacyScript(box)
    let inSudo = box.home.appendingPathComponent("legacy-in-sudo")
    let sudoGo = box.home.appendingPathComponent("legacy-sudo-go")
    // The legacy holder stays inside sudo until the probe has answered, and the gate opens on the
    // way out of a failed test too.
    try """
    #!/bin/bash
    echo "$@" >> "\(box.sudoLog.path)"
    : > "\(inSudo.path)"
    for _ in $(seq 400); do [ -e "\(sudoGo.path)" ] && break; sleep 0.05; done
    exit 0
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
    defer { FileManager.default.createFile(atPath: sudoGo.path, contents: Data()) }
    let holder = try Self.start(box, ["on", String(child.processIdentifier)], script: legacy)
    try Self.waitFor(inSudo, "the legacy holder inside sudo")
    let blocked = try box.run(["probe"], environment: ["DILATED_POWER_TEST_SLEEPDISABLED": "0"])
    #expect(blocked.out == "busy")
    FileManager.default.createFile(atPath: sudoGo.path, contents: Data())
    #expect(box.sudoCalls.count == 1)
    #expect(holder.finish() == "ok")
    // Its lock.d is gone once it finishes, and the next verb here takes the lock.
    #expect(try box.run(["finish-removal"]).out == "ok")
  }

  // MARK: Session identity

  /// The `session.utc.<inode>-<birth>` files beside the session.
  private static func sidecars(_ box: Sandbox) -> [URL] {
    ((try? FileManager.default.contentsOfDirectory(atPath: box.sessionDirectory.path)) ?? [])
      .filter { $0.hasPrefix("session.utc.") }.sorted()
      .map { box.sessionDirectory.appendingPathComponent($0) }
  }

  @Test func newSessionsAreWrittenInTheLegacyFormatWithAUTCSidecarAndReadLive() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    let record = try String(contentsOf: box.sessionFile, encoding: .utf8)
    let local = try Self.lstart(of: child, zone: nil)
    // Exactly what build 18 and 1.1.0 wrote: one line, `<pid> <lstart in local time>`.
    #expect(record == "\(child.processIdentifier) \(local)\n")
    let sidecar = try #require(Self.sidecars(box).first)
    #expect(Self.sidecars(box).count == 1)
    #expect(
      try String(contentsOf: sidecar, encoding: .utf8)
        == "\(record)v2 \(try Self.lstart(of: child, zone: "UTC"))\n")
    #expect(try Self.permissions(sidecar) == 0o600)
    let inode = try #require(
      try FileManager.default.attributesOfItem(atPath: box.sessionFile.path)[.systemFileNumber]
        as? NSNumber)
    #expect(sidecar.lastPathComponent.hasPrefix("session.utc.\(inode)-"))
    #expect(try box.run(["check"], environment: ["TZ": "Pacific/Auckland"]).out == "live")
  }

  @Test func aSessionIsJudgedOnItsUTCStartNotTheLocalOne() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    // Another zone's spelling of the local line no longer matches, but the UTC start does.
    #expect(try box.run(["check"], environment: ["TZ": "Pacific/Auckland"]).out == "live")
    // A wrong UTC start under a session line that still matches locally reads dead.
    let record = try String(contentsOf: box.sessionFile, encoding: .utf8)
    try (record + "v2 Thu Jan  1 00:00:00 1970\n").write(
      to: try #require(Self.sidecars(box).first), atomically: true, encoding: .utf8)
    #expect(try box.run(["check"]).out == "dead")
  }

  @Test(arguments: ["build-18", "1.1.0"])
  func aSidecarOutlivedByAnOlderOffAndOnIsNotTrusted(name: String) throws {
    let fixture = name == "build-18" ? Self.legacyFixture : Self.olderFixture110
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let older = try Self.installOlderScript(box, fixture: fixture, name: name)
    let zone = ["TZ": "Pacific/Auckland"]
    #expect(try box.run(["on", String(child.processIdentifier)], environment: zone).out == "ok")
    // The sidecar's UTC start stands in for a different process that held this pid before.
    let record = try String(contentsOf: box.sessionFile, encoding: .utf8)
    let stale = try #require(Self.sidecars(box).first)
    try (record + "v2 Thu Jan  1 00:00:00 1970\n").write(
      to: stale, atomically: true, encoding: .utf8)
    // An older `off` removes the session and leaves the sidecar; an older `on` for the reused pid
    // writes the same text again, as a new file.
    #expect(try box.run(script: older, ["off"], environment: zone).out == "ok")
    #expect(
      try box.run(script: older, ["on", String(child.processIdentifier)], environment: zone)
        .out == "ok")
    // Build 18 spells the start in local time, so its text is identical to the new record; 1.1.0
    // spells it in UTC, so the text differs but the sidecar still must not be consulted.
    let rewritten = try String(contentsOf: box.sessionFile, encoding: .utf8)
    if name == "build-18" {
      #expect(rewritten == record)
    } else {
      #expect(
        rewritten == "\(child.processIdentifier) \(try Self.lstart(of: child, zone: "UTC"))\n")
    }
    #expect(FileManager.default.fileExists(atPath: stale.path))
    #expect(try box.run(["check"], environment: zone).out == "live")
    #expect(try box.run(["repair"], environment: zone).out == "")
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func theSidecarGoesWithTheSession() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    #expect(Self.sidecars(box).count == 1)
    #expect(try box.run(["off"]).out == "ok")
    #expect(Self.sidecars(box).isEmpty)
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    box.kill(child)
    #expect(try box.run(["repair"]).out == "reverted")
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(Self.sidecars(box).isEmpty)
  }

  @Test func aRepeatOnLeavesOneSidecarForTheNewSession() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    let first = Self.sidecars(box)
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    #expect(Self.sidecars(box).count == 1)
    #expect(Self.sidecars(box) != first)
    #expect(try box.run(["check"], environment: ["TZ": "Pacific/Auckland"]).out == "live")
  }

  @Test func aRepeatOnKeepsTheOldPairReadableUntilItCommits() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let zone = ["TZ": "Pacific/Auckland"]
    #expect(try box.run(["on", String(child.processIdentifier)], environment: zone).out == "ok")
    let before = Self.sidecars(box)
    let hook = try Self.hookScript(box)
    FileManager.default.createFile(
      atPath: hook.directory.appendingPathComponent("block.sidecar-staged").path, contents: Data())
    let repeatOn = try Self.start(
      box, ["on", String(child.processIdentifier)],
      environment: zone.merging(["DILATED_POWER_TEST_HOOK": hook.script]) { $1 })
    try Self.waitFor(hook.directory.appendingPathComponent("hit.sidecar-staged"), "repeat on")
    // Interrupted after the new sidecar landed and before the session was replaced: the old
    // session still has its own sidecar, in any zone.
    #expect(Self.sidecars(box).count == 2)
    #expect(Self.sidecars(box).contains(before[0]))
    #expect(try box.run(["check"], environment: ["TZ": "Asia/Tokyo"]).out == "live")
    Self.release(hook.directory, "sidecar-staged")
    #expect(repeatOn.finish() == "ok")
    #expect(Self.sidecars(box).count == 1)
    #expect(!Self.sidecars(box).contains(before[0]))
    #expect(try box.run(["check"], environment: ["TZ": "Asia/Tokyo"]).out == "live")
  }

  @Test func anEnableThatCannotStageItsUTCPinFailsBeforePmsetAndKeepsTheOldPair() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let zone = ["TZ": "Pacific/Auckland"]
    #expect(try box.run(["on", String(child.processIdentifier)], environment: zone).out == "ok")
    let session = try String(contentsOf: box.sessionFile, encoding: .utf8)
    let sidecars = Self.sidecars(box)
    let calls = box.sudoCalls
    // Once the lock is held, the session directory stops accepting new files.
    let hook = box.home.appendingPathComponent("lock-then-readonly")
    try """
    #!/bin/bash
    [ "$1" = lock-held ] && chmod 500 "\(box.sessionDirectory.path)"
    exit 0
    """.write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    let failed = try box.run(
      ["on", String(child.processIdentifier)],
      environment: zone.merging(["DILATED_POWER_TEST_HOOK": hook.path]) { $1 })
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: box.sessionDirectory.path)
    #expect(failed.out == "failed")
    #expect(box.sudoCalls == calls)
    #expect(try String(contentsOf: box.sessionFile, encoding: .utf8) == session)
    #expect(Self.sidecars(box) == sidecars)
    #expect(try box.run(["check"], environment: ["TZ": "Asia/Tokyo"]).out == "live")
  }

  // MARK: Obsolete sidecars, the check race, the two-sample pairing

  /// A sidecar-named entry `rm -f` can't delete: a directory with something in it.
  private static func plantUndeletableSidecar(_ box: Sandbox) throws {
    let stuck = box.sessionDirectory.appendingPathComponent("session.utc.1-1")
    try FileManager.default.createDirectory(at: stuck, withIntermediateDirectories: true)
    try Data("x".utf8).write(to: stuck.appendingPathComponent("keep"))
  }

  @Test func anUndeletableObsoleteSidecarDoesNotAbortFinishRemoval() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    try Self.plantUndeletableSidecar(box)
    let finished = try box.run(["finish-removal"])
    #expect(finished.out == "ok")
    #expect(finished.status == 0)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(Self.sidecars(box).map(\.lastPathComponent) == ["session.utc.1-1"])
  }

  @Test func anUndeletableObsoleteSidecarDoesNotAbortOff() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    try Self.plantUndeletableSidecar(box)
    #expect(try box.run(["off"]).out == "ok")
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func anUndeletableObsoleteSidecarDoesNotAbortRepairBeforeTheTombstone() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    box.kill(child)
    try Self.plantUndeletableSidecar(box)
    #expect(try box.run(["repair"]).out == "reverted")
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    let tombstone = box.sessionDirectory.appendingPathComponent("tombstone")
    #expect(
      try String(contentsOf: tombstone, encoding: .utf8)
        == "reverted \(child.processIdentifier)\n")
  }

  @Test func anEnableThatCannotDropTheOldSidecarStillFailsBeforePmset() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try FileManager.default.createDirectory(
      at: box.sessionDirectory, withIntermediateDirectories: true)
    try Self.plantUndeletableSidecar(box)
    let failed = try box.run(["on", String(child.processIdentifier)])
    #expect(failed.out == "failed")
    #expect(failed.status == 1)
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func aRepeatOnThatCannotDropAnObsoleteSidecarKeepsTheEarlierSessionRecoverable() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let zone = ["TZ": "Pacific/Auckland"]
    #expect(try box.run(["on", String(child.processIdentifier)], environment: zone).out == "ok")
    let session = try String(contentsOf: box.sessionFile, encoding: .utf8)
    let sidecars = Self.sidecars(box)
    let calls = box.sudoCalls
    try Self.plantUndeletableSidecar(box)
    let failed = try box.run(["on", String(child.processIdentifier)], environment: zone)
    #expect(failed.out == "failed")
    #expect(failed.status == 1)
    // Sleep is still disabled by the first enable, so its record has to survive for repair and off.
    #expect(box.sudoCalls == calls)
    #expect(try String(contentsOf: box.sessionFile, encoding: .utf8) == session)
    #expect(Self.sidecars(box).map(\.lastPathComponent).contains(sidecars[0].lastPathComponent))
    #expect(try box.run(["check"], environment: ["TZ": "Asia/Tokyo"]).out == "live")
    box.kill(child)
    #expect(try box.run(["repair"]).out == "reverted")
    #expect(box.sudoCalls == calls + ["/usr/bin/pmset -a disablesleep 0"])
  }

  @Test func aCheckThatReadsANewRecordWhileARepeatOnLandsRetriesInsteadOfJudgingItDead() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let writer = ["TZ": "Pacific/Auckland"]
    #expect(try box.run(["on", String(child.processIdentifier)], environment: writer).out == "ok")
    let hook = try Self.hookScript(box)
    FileManager.default.createFile(
      atPath: hook.directory.appendingPathComponent("block.identity-read").path, contents: Data())
    // The check has the old session's identity and is parked before it reads the record.
    let checking = try Self.start(
      box, ["check"],
      environment: ["TZ": "Asia/Tokyo", "DILATED_POWER_TEST_HOOK": hook.script])
    try Self.waitFor(hook.directory.appendingPathComponent("hit.identity-read"), "check")
    let before = Self.sidecars(box)
    // A repeat `on` replaces the session (same text) and drops the old sidecar under it.
    #expect(try box.run(["on", String(child.processIdentifier)], environment: writer).out == "ok")
    #expect(Self.sidecars(box) != before)
    Self.release(hook.directory, "identity-read")
    #expect(checking.finish() == "live")
  }

  /// A process whose parent has exited, so launchd reaps it the moment it dies and a kill is final.
  private static func spawnOrphan() throws -> Int32 {
    let shell = Process()
    shell.executableURL = URL(fileURLWithPath: "/bin/bash")
    shell.arguments = ["-c", "/bin/sleep 600 >/dev/null 2>&1 & echo $!"]
    let out = Pipe()
    shell.standardOutput = out
    try shell.run()
    let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(waitForExit(shell), "The spawning shell did not exit.")
    return try #require(Int32(text))
  }

  @Test func anEnableWhosePidChangesBetweenTheTwoLocalSamplesFailsBeforePmset() throws {
    let box = try Sandbox()
    let pid = try Self.spawnOrphan()
    defer { kill(pid, SIGKILL) }
    // The pid goes away right after the UTC start is read, so the second local sample can't match
    // the first: the pair would belong to two different processes.
    let hook = box.home.appendingPathComponent("kill-between-samples")
    try """
    #!/bin/bash
    if [ "$1" = pid-sampled ]; then
      kill -9 \(pid)
      for _ in $(seq 100); do kill -0 \(pid) 2>/dev/null || break; sleep 0.05; done
    fi
    exit 0
    """.write(to: hook, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)
    let result = try box.run(
      ["on", String(pid)], environment: ["DILATED_POWER_TEST_HOOK": hook.path])
    #expect(result.out == "failed")
    #expect(result.status == 1)
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(Self.sidecars(box).isEmpty)
  }

  // MARK: An older repair reads a record this script wrote

  private static let olderFixture110 = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/dilated-power-1.1.0")

  /// A copy of a shipped script in a checkout-shaped tree, so its sudo hook works.
  private static func installOlderScript(_ box: Sandbox, fixture: URL, name: String) throws -> URL {
    let manager = FileManager.default
    let directory = box.home.appendingPathComponent("\(name)/packaging/mas")
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data().write(to: directory.appendingPathComponent("../../Package.swift"))
    let script = directory.appendingPathComponent("dilated-power")
    try manager.copyItem(at: fixture, to: script)
    return script
  }

  @Test(arguments: ["build-18", "1.1.0"])
  func anOlderRepairKeepsASessionTheNewOnWrote(name: String) throws {
    let fixture = name == "build-18" ? Self.legacyFixture : Self.olderFixture110
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let older = try Self.installOlderScript(box, fixture: fixture, name: name)
    // One zone for the writer and the old reader, as on a real Mac: the old repair reads local time.
    let zone = ["TZ": "Pacific/Auckland"]
    #expect(try box.run(["on", String(child.processIdentifier)], environment: zone).out == "ok")
    let calls = box.sudoCalls
    // The install overlap: the old agent's repair fires while the new session is live.
    for verb in ["check", "repair"] {
      let result = try box.run(script: older, [verb], environment: zone)
      #expect(result.out == (verb == "check" ? "live" : ""), "\(name) \(verb)")
    }
    #expect(box.sudoCalls == calls, "\(name) repair must not call pmset")
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(
      !FileManager.default.fileExists(
        atPath: box.sessionDirectory.appendingPathComponent("tombstone").path))
    // And it still reverts once the process is really gone.
    box.kill(child)
    #expect(try box.run(script: older, ["repair"], environment: zone).out == "reverted")
    #expect(box.sudoCalls.last == "/usr/bin/pmset -a disablesleep 0")
  }

  private static func lstart(of process: Process, zone: String?) throws -> String {
    let line = Process()
    line.executableURL = URL(fileURLWithPath: "/bin/ps")
    line.arguments = ["-o", "lstart=", "-p", String(process.processIdentifier)]
    var environment = ["LC_ALL": "C"]
    if let zone { environment["TZ"] = zone }
    line.environment = environment
    let pipe = Pipe()
    line.standardOutput = pipe
    try line.run()
    let value = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(waitForExit(line), "ps did not exit.")
    return value
  }

  @Test func aTaggedRecordNeverMatchesInLocalTime() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try FileManager.default.createDirectory(
      at: box.sessionDirectory, withIntermediateDirectories: true)
    let zone = "Pacific/Auckland"
    let lstart = try Self.lstart(of: child, zone: zone)
    try "\(child.processIdentifier) v2 \(lstart)\n".write(
      to: box.sessionFile, atomically: true, encoding: .utf8)
    #expect(try box.run(["check"], environment: ["TZ": zone]).out == "dead")
  }

  @Test func anUntaggedRecordStillReadsInUTCOrLocalTime() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try FileManager.default.createDirectory(
      at: box.sessionDirectory, withIntermediateDirectories: true)
    let zone = "Pacific/Auckland"
    for stored in [try Self.lstart(of: child, zone: "UTC"), try Self.lstart(of: child, zone: zone)]
    {
      try "\(child.processIdentifier) \(stored)\n".write(
        to: box.sessionFile, atomically: true, encoding: .utf8)
      #expect(try box.run(["check"], environment: ["TZ": zone]).out == "live")
    }
    try "\(child.processIdentifier) v2 \(try Self.lstart(of: child, zone: "UTC"))\n".write(
      to: box.sessionFile, atomically: true, encoding: .utf8)
    #expect(try box.run(["check"], environment: ["TZ": zone]).out == "live")
  }

  // MARK: Legacy drain by file identity

  /// A copy of the script outside a checkout, so the hooks are off and the drain matches by file.
  private static func installedCopy(_ box: Sandbox) throws -> URL {
    let directory = box.home.appendingPathComponent("Application Scripts/bundle")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let installed = directory.appendingPathComponent("dilated-power")
    try FileManager.default.copyItem(at: script, to: installed)
    return installed
  }

  private static func spawnStandIn(_ box: Sandbox, spelling: URL) throws {
    let stuck = Process()
    stuck.executableURL = URL(fileURLWithPath: "/bin/bash")
    stuck.arguments = ["-c", "while :; do /bin/sleep 1; done", spelling.path, "on", "1234"]
    try stuck.run()
    box.children.append(stuck)
  }

  private static func symlink(_ box: Sandbox, to installed: URL, named name: String) throws -> URL {
    let linkDirectory = box.home.appendingPathComponent("link dir")
    try FileManager.default.createDirectory(at: linkDirectory, withIntermediateDirectories: true)
    let link = linkDirectory.appendingPathComponent(name)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: installed)
    return link
  }

  @Test func theDrainMatchesALegacyShellLaunchedThroughASymlink() throws {
    let box = try Sandbox()
    let installed = try Self.installedCopy(box)
    try Self.spawnStandIn(
      box, spelling: try Self.symlink(box, to: installed, named: "dilated-power"))
    Thread.sleep(forTimeInterval: 0.3)
    #expect(try box.run(script: installed, ["begin-removal"], timeout: 40).out == "failed")
  }

  @Test func theDrainMatchesALegacyShellLaunchedThroughARenamedSymlink() throws {
    let box = try Sandbox()
    let installed = try Self.installedCopy(box)
    try Self.spawnStandIn(box, spelling: try Self.symlink(box, to: installed, named: "power-link"))
    Thread.sleep(forTimeInterval: 0.3)
    #expect(try box.run(script: installed, ["begin-removal"], timeout: 40).out == "failed")
  }

  @Test func theDrainIgnoresAShellRunningADifferentFileWithTheSameName() throws {
    let box = try Sandbox()
    let installed = try Self.installedCopy(box)
    let other = box.home.appendingPathComponent("elsewhere")
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    let lookalike = other.appendingPathComponent("dilated-power")
    try Data("#!/bin/bash\n".utf8).write(to: lookalike)
    try Self.spawnStandIn(box, spelling: lookalike)
    Thread.sleep(forTimeInterval: 0.3)
    #expect(try box.run(script: installed, ["begin-removal"], timeout: 40).out == "none")
  }

  private static func latch(_ box: Sandbox) -> URL {
    box.sessionDirectory.appendingPathComponent("restore-pending")
  }

  @Test func theRestoreLatchSurvivesOffSoARetryStillOwesTheReadback() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    #expect(try box.run(["begin-removal"]).out == "ok")
    #expect(FileManager.default.fileExists(atPath: Self.latch(box).path))
    // The companion's readback failed; before it retries, `off` restores and deletes the session.
    #expect(try box.run(["off"]).out == "ok")
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(FileManager.default.fileExists(atPath: Self.latch(box).path))
    // The retry is still ours (so the readback runs) and doesn't touch pmset again.
    let sudoBefore = box.sudoCalls.count
    #expect(try box.run(["begin-removal"]).out == "ok")
    #expect(box.sudoCalls.count == sudoBefore)
    #expect(try box.run(["begin-removal"]).out == "ok")
    #expect(try box.run(["finish-removal"]).out == "ok")
    #expect(!FileManager.default.fileExists(atPath: Self.latch(box).path))
    #expect(try box.run(["begin-removal"]).out == "none")
    #expect(FileManager.default.fileExists(atPath: Self.marker(box).path))
  }

  @Test func theRestoreLatchSurvivesRepairDeletingTheSession() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    #expect(try box.run(["begin-removal"]).out == "ok")
    box.kill(child)
    #expect(try box.run(["repair"]).out == "reverted")
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(FileManager.default.fileExists(atPath: Self.latch(box).path))
    #expect(try box.run(["begin-removal"]).out == "ok")
    #expect(try box.run(["finish-removal"]).out == "ok")
    #expect(try box.run(["begin-removal"]).out == "none")
  }

  @Test func aPlainMarkerOrTombstoneNeverImpliesOwnership() throws {
    let box = try Sandbox()
    #expect(try box.run(["begin-removal"]).out == "none")
    // The marker is on disk now; a second removal still isn't ours.
    #expect(try box.run(["begin-removal"]).out == "none")
    let tombstone = box.sessionDirectory.appendingPathComponent("tombstone")
    try "reverted 7\n".write(to: tombstone, atomically: true, encoding: .utf8)
    #expect(try box.run(["begin-removal"]).out == "none")
    #expect(!FileManager.default.fileExists(atPath: Self.latch(box).path))
    #expect(box.sudoCalls.isEmpty)
  }

  @Test func anOnThatTookTheLockFirstIsFollowedByRemoval() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    // A slow pmset keeps `on` inside the lock while begin-removal queues behind it.
    try """
    #!/bin/bash
    echo "$@" >> "\(box.sudoLog.path)"
    [ "$4" = 1 ] && sleep 1
    exit 0
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
    let on = Process()
    on.executableURL = URL(fileURLWithPath: "/bin/bash")
    on.arguments = [Self.script.path, "on", String(child.processIdentifier)]
    on.environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin",
      "DILATED_POWER_TEST_SUDO": box.fakeSudo.path,
      "DILATED_POWER_TEST_LAUNCHCTL": box.fakeLaunchctl.path,
      "DILATED_POWER_TEST_CLOCK": try box.probeClock(),
    ]
    on.standardOutput = Pipe()
    try on.run()
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while box.sudoCalls.isEmpty && ContinuousClock.now < deadline {
      Thread.sleep(forTimeInterval: 0.01)
    }
    try #require(!box.sudoCalls.isEmpty, "on never reached pmset.")
    let removal = try box.run(["begin-removal"])
    #expect(waitForExit(on), "The script did not exit.")
    #expect(removal.out == "ok")
    // on ran to the end first, then removal reverted it; the session goes with finish-removal.
    #expect(
      box.sudoCalls == ["/usr/bin/pmset -a disablesleep 1", "/usr/bin/pmset -a disablesleep 0"])
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(try box.run(["finish-removal"]).out == "ok")
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(FileManager.default.fileExists(atPath: Self.marker(box).path))
  }

  @Test func anOnThatWaitsOnTheLockSeesTheMarkerBeginRemovalLeft() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    // Removal holds the lock; `on` arrives, passes its first marker check and queues.
    let lock = box.sessionDirectory.appendingPathComponent("lock.d")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    let on = Process()
    on.executableURL = URL(fileURLWithPath: "/bin/bash")
    on.arguments = [Self.script.path, "on", String(child.processIdentifier)]
    on.environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin",
      "DILATED_POWER_TEST_SUDO": box.fakeSudo.path,
      "DILATED_POWER_TEST_LAUNCHCTL": box.fakeLaunchctl.path,
      "DILATED_POWER_TEST_CLOCK": try box.probeClock(),
    ]
    let out = Pipe()
    on.standardOutput = out
    try on.run()
    try box.waitUntilQueued(on)
    #expect(on.isRunning)
    // The marker lands while `on` is queued, past its first check, so only the re-check sees it.
    try "removing\n".write(to: Self.marker(box), atomically: true, encoding: .utf8)
    try FileManager.default.removeItem(at: lock)
    #expect(waitForExit(on), "The script did not exit.")
    let output = String(
      decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "noagent")
    #expect(on.terminationStatus == 3)
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func removalFollowedByOnRefusesTheEnable() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["begin-removal"]).out == "none")
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "noagent")
    #expect(box.sudoCalls.isEmpty)
    // Clearing the marker (what install does) lets the enable through again.
    try FileManager.default.removeItem(at: Self.marker(box))
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
  }

  /// The `on` of the script build 18 shipped (Tests/Fixtures/dilated-power-build-18), copied to a
  /// checkout-shaped tree so its sudo hook works. It never reads the removal marker.
  private static let legacyFixture = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/dilated-power-build-18")

  private static func installLegacyScript(_ box: Sandbox) throws -> URL {
    let manager = FileManager.default
    let root = box.home.appendingPathComponent("legacy")
    let directory = root.appendingPathComponent("packaging/mas")
    try manager.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data().write(to: root.appendingPathComponent("Package.swift"))
    let script = directory.appendingPathComponent("dilated-power")
    try manager.copyItem(at: legacyFixture, to: script)
    return script
  }

  @Test func removalDrainsALegacyOnQueuedOnTheLockSoItCannotEnableAfterTheRestore() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let legacy = try Self.installLegacyScript(box)
    let gate = box.home.appendingPathComponent("gate")
    try FileManager.default.createDirectory(at: gate, withIntermediateDirectories: true)
    // begin-removal takes the lock first and, once the legacy `on` is queued behind it, drains.
    let removal = Process()
    removal.executableURL = URL(fileURLWithPath: "/bin/bash")
    removal.arguments = [MASChannelRepairScriptTests.script.path, "begin-removal"]
    removal.environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin",
      "DILATED_POWER_TEST_SUDO": box.fakeSudo.path,
      "DILATED_POWER_TEST_LAUNCHCTL": box.fakeLaunchctl.path,
      "DILATED_POWER_TEST_ON_MATCH": legacy.path + " on ",
      "DILATED_POWER_TEST_GATE": gate.path,
    ]
    let removalOut = Pipe()
    removal.standardOutput = removalOut
    try removal.run()
    let deadline = ContinuousClock.now.advanced(by: .seconds(15))
    while !FileManager.default.fileExists(atPath: gate.appendingPathComponent("locked").path),
      ContinuousClock.now < deadline
    {
      Thread.sleep(forTimeInterval: 0.01)
    }
    try #require(
      FileManager.default.fileExists(atPath: gate.appendingPathComponent("locked").path),
      "begin-removal never took the lock.")
    let on = Process()
    on.executableURL = URL(fileURLWithPath: "/bin/bash")
    on.arguments = [legacy.path, "on", String(child.processIdentifier)]
    on.environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin", "DILATED_POWER_TEST_SUDO": box.fakeSudo.path,
    ]
    let onOut = Pipe()
    on.standardOutput = onOut
    try on.run()
    FileManager.default.createFile(atPath: gate.appendingPathComponent("go").path, contents: Data())
    #expect(waitForExit(removal), "begin-removal did not exit.")
    #expect(waitForExit(on), "The legacy on did not exit.")
    let removalOutput = String(
      decoding: removalOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    let onOutput = String(decoding: onOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    // The legacy shell ran out of lock retries while removal held it, and never reached pmset.
    #expect(removalOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "none")
    #expect(onOutput.trimmingCharacters(in: .whitespacesAndNewlines) == "failed")
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func withoutTheDrainALegacyOnTakesTheLockAfterBeginRemoval() throws {
    // Documents the bug the drain closes: the old text ignores the marker, so once begin-removal
    // exits, an `on` that queued behind it enables sleep.
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let legacy = try Self.installLegacyScript(box)
    let lock = box.sessionDirectory.appendingPathComponent("lock.d")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: true)
    let on = Process()
    on.executableURL = URL(fileURLWithPath: "/bin/bash")
    on.arguments = [legacy.path, "on", String(child.processIdentifier)]
    on.environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin", "DILATED_POWER_TEST_SUDO": box.fakeSudo.path,
    ]
    let onOut = Pipe()
    on.standardOutput = onOut
    try on.run()
    Thread.sleep(forTimeInterval: 0.3)
    try FileManager.default.removeItem(at: lock)
    #expect(waitForExit(on), "The legacy on did not exit.")
    let output = String(decoding: onOut.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "ok")
    #expect(box.sudoCalls == ["/usr/bin/pmset -a disablesleep 1"])
  }

  @Test func theDrainFailsClosedWhenALegacyOnOutlastsIt() throws {
    let box = try Sandbox()
    // A process that matches the drain pattern and never exits.
    let holder = box.home.appendingPathComponent("fake-on")
    // It outlasts the drain, but not the test: it stops once the test process that started it is
    // gone (its parent changes, even while a killed parent is still a zombie), and after 300
    // seconds either way, so an interrupted run can't leave it looping.
    try """
    #!/bin/bash
    owner=$3
    for _ in $(seq 1 300); do
      [ "$(/bin/ps -o ppid= -p $$)" -eq "$owner" ] 2>/dev/null || exit 0
      /bin/sleep 1
    done

    """.write(to: holder, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: holder.path)
    let stuck = Process()
    stuck.executableURL = URL(fileURLWithPath: "/bin/bash")
    stuck.arguments = [
      holder.path, "on", "1234", String(ProcessInfo.processInfo.processIdentifier),
    ]
    try stuck.run()
    box.children.append(stuck)
    let result = try box.run(
      ["begin-removal"], environment: ["DILATED_POWER_TEST_ON_MATCH": holder.path + " on "],
      timeout: 40)
    #expect(result.out == "failed")
    #expect(result.status == 1)
    #expect(box.sudoCalls.isEmpty)
  }

  @Test func offAndRepairStillWorkWithoutTheAgent() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    #expect(try box.run(["on", String(child.processIdentifier)]).out == "ok")
    box.setAgentLoaded(false)
    #expect(try box.run(["check"]).out == "live")
    #expect(try box.run(["off"]).out == "ok")
    #expect(box.sudoCalls.last == "/usr/bin/pmset -a disablesleep 0")
  }

  @Test func onForAMissingPidFailsWithoutEnabling() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let pid = child.processIdentifier
    box.kill(child)
    let result = try box.run(["on", String(pid)])
    #expect(result.out == "failed")
    #expect(result.status == 1)
    #expect(box.sudoCalls.isEmpty)
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func beatTouchesTheSessionAndIsNoneWithout() throws {
    let box = try Sandbox()
    #expect(try box.run(["beat"]).out == "none")
    let child = try box.spawnSleeper()
    _ = try box.run(["on", String(child.processIdentifier)])
    try box.age(300)
    #expect(try box.run(["beat"]).out == "ok")
    let modified =
      try FileManager.default.attributesOfItem(atPath: box.sessionFile.path)[
        .modificationDate] as? Date
    #expect(Date().timeIntervalSince(try #require(modified)) < 30)
  }

  @Test func beatNeverRecreatesASessionAndWaitsForTheLock() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    // The beat below only waits when there is a session to touch, so `on` has to have made one.
    #expect(
      try box.run(
        ["on", String(child.processIdentifier)],
        environment: ["DILATED_POWER_TEST_CLOCK": try box.probeClock()]
      ).out == "ok")
    // Hold the lock the way repair does, then start a beat against the live session.
    let lock = box.sessionDirectory.appendingPathComponent("lock.d")
    try FileManager.default.createDirectory(at: lock, withIntermediateDirectories: false)
    let beat = Process()
    beat.executableURL = URL(fileURLWithPath: "/bin/bash")
    beat.arguments = [Self.script.path, "beat"]
    beat.environment = [
      "HOME": box.home.path, "PATH": "/usr/bin:/bin",
      "DILATED_POWER_TEST_CLOCK": try box.probeClock(),
    ]
    let out = Pipe()
    beat.standardOutput = out
    let baseline = box.tickCount()
    try beat.run()
    try box.waitUntilQueued(beat, since: baseline)
    #expect(beat.isRunning, "beat must wait while repair holds the lock")
    // repair removes the session before it lets go of the lock.
    try FileManager.default.removeItem(at: box.sessionFile)
    try FileManager.default.removeItem(at: lock)
    #expect(waitForExit(beat), "The script did not exit.")
    let output = String(
      decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self
    ).trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(output == "none")
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func aLiveSessionStaysLiveAcrossLocales() throws {
    for (writer, reader) in [
      ("de_DE.UTF-8", "C"), ("C", "de_DE.UTF-8"), ("ja_JP.UTF-8", "fr_FR.UTF-8"),
    ] {
      let box = try Sandbox()
      let child = try box.spawnSleeper()
      let on = try box.run(
        ["on", String(child.processIdentifier)],
        environment: ["LC_ALL": writer, "LANG": writer])
      #expect(on.out == "ok")
      let check = try box.run(
        ["check"], environment: ["LC_ALL": reader, "LANG": reader])
      #expect(check.out == "live", "written under \(writer), read under \(reader)")
      let repair = try box.run(
        ["repair"], environment: ["LC_ALL": reader, "LANG": reader])
      #expect(repair.out == "")
      #expect(box.sudoCalls.filter { $0.contains("disablesleep 0") }.isEmpty)
    }
  }

  @Test func checkReadsDeadWhenThePidIsGone() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    _ = try box.run(["on", String(child.processIdentifier)])
    box.kill(child)
    let calls = box.sudoCalls
    #expect(try box.run(["check"]).out == "dead")
    #expect(box.sudoCalls == calls)
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func checkReadsLiveForASessionRecordedInLocalTimeByAnOlderScript() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try FileManager.default.createDirectory(
      at: box.sessionDirectory, withIntermediateDirectories: true)
    let zone = "Pacific/Auckland"
    let line = Process()
    line.executableURL = URL(fileURLWithPath: "/bin/ps")
    line.arguments = ["-o", "lstart=", "-p", String(child.processIdentifier)]
    line.environment = ["LC_ALL": "C", "TZ": zone]
    let pipe = Pipe()
    line.standardOutput = pipe
    try line.run()
    let lstart = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(waitForExit(line), "ps did not exit.")
    try "\(child.processIdentifier) \(lstart)\n".write(
      to: box.sessionFile, atomically: true, encoding: .utf8)
    #expect(try box.run(["check"], environment: ["TZ": zone]).out == "live")
  }

  @Test func checkReadsDeadWhenThePidIsReusedWithAnotherStartTime() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    try FileManager.default.createDirectory(
      at: box.sessionDirectory, withIntermediateDirectories: true)
    try "\(child.processIdentifier) Thu Jan  1 00:00:00 1970\n".write(
      to: box.sessionFile, atomically: true, encoding: .utf8)
    #expect(try box.run(["check"]).out == "dead")
  }

  @Test func checkReadsStaleOnlyWhenTheHeartbeatAndTheWakeAreBothOld() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    _ = try box.run(["on", String(child.processIdentifier)])
    try box.age(300)
    #expect(try box.run(["check"], wake: Self.now - 600).out == "stale")
    // The Mac just woke: an old heartbeat is the sleep, not a hung app.
    #expect(try box.run(["check"], wake: Self.now - 10).out == "live")
    try box.age(30)
    #expect(try box.run(["check"], wake: Self.now - 600).out == "live")
  }

  @Test func repairLeavesALiveSessionAlone() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    _ = try box.run(["on", String(child.processIdentifier)])
    let result = try box.run(["repair"], wake: Self.now - 600)
    #expect(result.status == 0)
    #expect(result.out.isEmpty)
    #expect(box.sudoCalls == ["/usr/bin/pmset -a disablesleep 1"])
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func repairWithNoSessionExitsQuietlyWithoutSudo() throws {
    let box = try Sandbox()
    let result = try box.run(["repair"])
    #expect(result.status == 0)
    #expect(result.out.isEmpty)
    #expect(box.sudoCalls.isEmpty)
  }

  @Test func repairRevertsADeadSessionAndLeavesATombstone() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    let pid = child.processIdentifier
    _ = try box.run(["on", String(pid)])
    box.kill(child)
    let result = try box.run(["repair"])
    #expect(result.status == 0)
    #expect(
      box.sudoCalls == ["/usr/bin/pmset -a disablesleep 1", "/usr/bin/pmset -a disablesleep 0"])
    #expect(!FileManager.default.fileExists(atPath: box.sessionFile.path))
    #expect(try box.run(["check"]).out == "reverted")
    // A second tick has nothing to do.
    #expect(try box.run(["repair"]).out.isEmpty)
    #expect(box.sudoCalls.count == 2)
    // The same pid asking again hears it was reverted, once, and sleep stays enabled.
    let again = try box.run(["on", String(pid)])
    #expect(again.out == "reverted")
    #expect(again.status == 4)
    #expect(box.sudoCalls.count == 2)
    #expect(try box.run(["check"]).out == "none")
  }

  @Test func repairRevertsAStaleSession() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    _ = try box.run(["on", String(child.processIdentifier)])
    try box.age(300)
    _ = try box.run(["repair"], wake: Self.now - 600)
    #expect(box.sudoCalls.last == "/usr/bin/pmset -a disablesleep 0")
    #expect(try box.run(["check"]).out == "reverted")
  }

  @Test func aFailedRevertKeepsTheSessionForTheNextTick() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    _ = try box.run(["on", String(child.processIdentifier)])
    box.kill(child)
    try """
    #!/bin/bash
    echo "sudo: a password is required"
    exit 1
    """.write(to: box.fakeSudo, atomically: true, encoding: .utf8)
    let result = try box.run(["repair"])
    #expect(result.out == "norule")
    #expect(FileManager.default.fileExists(atPath: box.sessionFile.path))
  }

  @Test func offRevertsAndClearsTheSession() throws {
    let box = try Sandbox()
    let child = try box.spawnSleeper()
    _ = try box.run(["on", String(child.processIdentifier)])
    #expect(try box.run(["off"]).out == "ok")
    #expect(box.sudoCalls.last == "/usr/bin/pmset -a disablesleep 0")
    #expect(try box.run(["check"]).out == "none")
  }

  @Test func theTestHooksAreIgnoredByACopyOutsideTheRepo() throws {
    let box = try Sandbox()
    let installed = box.home.appendingPathComponent("Application Scripts/dilated-power")
    try FileManager.default.createDirectory(
      at: installed.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: Self.script, to: installed)
    let child = try box.spawnSleeper()
    // Put the session there by hand, so no verb that reaches sudo has to run.
    try FileManager.default.createDirectory(
      at: box.sessionDirectory, withIntermediateDirectories: true)
    let start = try box.run(["check"]).out
    #expect(start == "none")
    let line = Process()
    line.executableURL = URL(fileURLWithPath: "/bin/ps")
    line.arguments = ["-o", "lstart=", "-p", String(child.processIdentifier)]
    line.environment = ["LC_ALL": "C", "TZ": "UTC"]
    let pipe = Pipe()
    line.standardOutput = pipe
    try line.run()
    let lstart = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
      .trimmingCharacters(in: .whitespacesAndNewlines)
    #expect(waitForExit(line), "The script did not exit.")
    try "\(child.processIdentifier) \(lstart)\n".write(
      to: box.sessionFile, atomically: true, encoding: .utf8)
    try box.age(300)
    // Only the real wake time can answer here. When the Mac woke under two minutes ago, skip.
    var raw = [UInt8](repeating: 0, count: 64)
    var size = raw.count
    guard sysctlbyname("kern.waketime", &raw, &size, nil, 0) == 0, size >= 8 else { return }
    let seconds = raw.withUnsafeBytes { $0.load(as: Int.self) }
    guard Self.now - seconds > 150 else { return }
    // The hook says the Mac woke ten seconds ago. A repo copy would believe it and say `live`.
    let result = try box.run(script: installed, ["check"], wake: Self.now - 10)
    #expect(result.out == "stale")
    #expect(box.sudoCalls.isEmpty)
  }
}

private actor LateOnHardware {
  private(set) var disabled = false
  func set(_ value: Bool) { disabled = value }
  func readback() -> ClosedLidReadback {
    ClosedLidReadback(effectiveDisabled: disabled, storedDisabled: disabled)
  }
}

/// `on` times out on the app's side, then the script finishes pmset 1 anyway.
private final class LateOnLauncher: UserScriptLaunching, @unchecked Sendable {
  let hardware: LateOnHardware
  private let lock = NSLock()
  private var calls: [[String]] = []

  init(hardware: LateOnHardware) { self.hardware = hardware }

  var arguments: [[String]] { lock.withLock { calls } }

  func run(arguments: [String]) async -> UserScriptRun {
    lock.withLock { calls.append(arguments) }
    if arguments.first == "on" {
      await hardware.set(true)
      return .timedOut
    }
    await hardware.set(false)
    return finished("ok\n")
  }
}

struct MASChannelLateOnTests {
  @Test func aLateOnAfterTheAppTimeoutIsRevertedByTheApp() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "lid-mas-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = ClosedLidMarkerStore(directory: directory)
    let hardware = LateOnHardware()
    let launcher = LateOnLauncher(hardware: hardware)
    let driver = SerialPowerDriver(
      runner: UserScriptPowerRunner(launcher: launcher, pid: 4242),
      readback: { await hardware.readback() })
    let guardian = ClosedLidSessionGuard(power: driver, store: store)
    let service = ClosedLidService(
      power: guardian,
      environment: { .init(powerSource: .ac, thermal: .nominal, lidClosed: false) },
      clock: { 0 }, buildIdentity: "test")
    await service.start()
    let reply = await service.handle(.init(action: .enable, policy: .init()), owner: UUID())
    #expect(reply.ok == false)
    #expect(launcher.arguments.contains(["off"]))
    #expect(await hardware.disabled == false)
    #expect(store.read() == nil)
    #expect(await guardian.recovery != .foreignSleepDisabled)
  }
}

struct MASChannelLiveLauncherTests {
  @Test func aMissingScriptReadsAsMissingWithoutRunningAnything() async {
    // The test host has no dilated-power in its Application Scripts folder.
    let result = await LiveUserScriptLauncher().run(arguments: ["probe"])
    #expect(result == .missing)
  }

  @Test func theLauncherNamesTheScriptTheCompanionInstalls() {
    #expect(LiveUserScriptLauncher.scriptName == "dilated-power")
    #expect(LiveUserScriptLauncher.timeout == .seconds(3))
  }

  @Test func onlyAFinishedRunHasAFirstWord() {
    #expect(UserScriptRun.missing.firstWord == nil)
    #expect(UserScriptRun.timedOut.firstWord == nil)
    #expect(finished("").firstWord == nil)
    #expect(finished("  \n").firstWord == nil)
    #expect(finished("\n ok later words\n").firstWord == "ok")
  }

  @Test func theLivePermissionAndRunnerDefaultsFailClosedWithoutAScript() async {
    #expect(await ClosedLidScriptPermission().state() == .scriptMissing)
    await #expect(throws: ClosedLidPowerError.self) {
      try await UserScriptPowerRunner().run(.setSleepDisabled(false))
    }
  }
}
