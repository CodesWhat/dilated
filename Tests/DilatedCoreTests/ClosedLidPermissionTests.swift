import Foundation
import Testing

@testable import DilatedCore

struct ClosedLidPermissionTests {
  private static let good = ClosedLidFileInfo(
    isRegularFile: true, owner: 0, group: 0, mode: 0o440)

  private func permission(
    info: ClosedLidFileInfo? = good, content: Data? = nil,
    probe: Bool = true, admin: Bool = true,
    runner: any PrivilegedScriptRunning = RecordingRunner(outcome: .succeeded)
  ) -> ClosedLidPermission {
    ClosedLidPermission(
      seams: .init(
        stat: { _ in info }, readFile: { _ in content }, probe: { probe }, isAdmin: { admin }),
      runner: runner)
  }

  @Test func theRuleContentIsFixed() {
    #expect(
      String(decoding: ClosedLidPermission.ruleContent, as: UTF8.self)
        == """
        Cmnd_Alias DILATED_PMSET = /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1
        %admin ALL=(root) NOPASSWD: DILATED_PMSET

        """)
    #expect(ClosedLidPermission.rulePath == "/private/etc/sudoers.d/dilated")
  }

  @Test func detectsEveryState() async {
    #expect(await permission(info: nil, probe: false).state() == .notInstalled)
    #expect(await permission(info: nil).state() == .allowedByOtherRule)
    #expect(ClosedLidPermissionState.allowedByOtherRule.isUsable)
    #expect(ClosedLidPermissionState.ready.isUsable)
    #expect(!ClosedLidPermissionState.notInstalled.isUsable)
    #expect(!ClosedLidPermissionState.blocked.isUsable)
    #expect(await permission(content: Data("x\n".utf8)).state() == .needsRepair)
    #expect(await permission(content: nil).state() == .ready)
    var info = Self.good
    info.owner = 501
    #expect(await permission(info: info).state() == .needsRepair)
    info = Self.good
    info.group = 20
    #expect(await permission(info: info).state() == .needsRepair)
    info = Self.good
    info.mode = 0o444
    #expect(await permission(info: info).state() == .needsRepair)
    info = Self.good
    info.mode = 0o644
    #expect(await permission(info: info).state() == .needsRepair)
    info = Self.good
    info.size = ClosedLidPermission.ruleContent.count + 1
    #expect(await permission(info: info).state() == .needsRepair)
    info = Self.good
    info.isRegularFile = false
    #expect(await permission(info: info).state() == .needsRepair)
    #expect(await permission(probe: false).state() == .blocked)
    #expect(await permission().state() == .ready)
    #expect(await permission(admin: false).state() == .notAdmin)
    #expect(await permission(info: nil, admin: false).state() == .notAdmin)
    #expect(ClosedLidPermissionState.allowedByOtherRule.word == "allowedByOtherRule")
  }

  @Test func installAndRemoveScriptsAreConstantAndCheckSudoers() {
    let install = ClosedLidPermission.installScript
    #expect(install.contains("/usr/bin/mktemp /private/var/root/"))
    #expect(install.contains("/usr/bin/printf"))
    #expect(install.contains("/usr/sbin/visudo -cf \"$tmp\""))
    #expect(install.contains("/usr/bin/install -o root -g wheel -m 0440"))
    #expect(install.contains("/bin/mv -f \"$stage\" /private/etc/sudoers.d/dilated"))
    #expect(
      install.contains(
        "/usr/sbin/visudo -cf /private/etc/sudoers.d/dilated || { /bin/rm -f /private/etc/sudoers.d/dilated; exit 1; }"
      ))
    #expect(install.contains("DILATED_PMSET"))
    let remove = ClosedLidPermission.removeScript
    #expect(remove.contains("/bin/rm -f /private/etc/sudoers.d/dilated"))
    #expect(remove.hasSuffix("test ! -e /private/etc/sudoers.d/dilated"))
    #expect(!remove.contains("visudo"))
    let source = ClosedLidPermission.appleScriptSource(for: remove)
    #expect(source.hasPrefix("do shell script \""))
    #expect(source.hasSuffix("\" with administrator privileges"))
    let quoted = ClosedLidPermission.appleScriptSource(for: install)
    #expect(quoted.contains("\\\"$tmp\\\""))
    #expect(quoted.contains("\\\\n"))
  }

  @Test func scriptsNeverGateOnTheGlobalSudoersCheck() {
    // Another app's bad sudoers file (Amphetamine's 0644) makes a global `visudo -c` exit 1.
    // Every visudo call must name a single file with -f.
    for script in [ClosedLidPermission.installScript, ClosedLidPermission.removeScript] {
      for part in script.components(separatedBy: "; ") where part.contains("visudo") {
        #expect(part.contains("visudo -cf "))
      }
      #expect(!script.contains("visudo -c ||"))
      #expect(!script.hasSuffix("visudo -c"))
    }
  }

  @Test func ourInstallStaysReadyWhenAnotherSudoersFileIsBad() async {
    // The fake world has our file good and another file bad; detection and scripts only see ours.
    let runner = RecordingRunner(outcome: .succeeded)
    let outcome = await permission(runner: runner).install()
    #expect(outcome == .completed(.ready))
    let script = ClosedLidPermission.installScript
    #expect(!script.contains("amphetamine"))
    #expect(!script.contains("sudoers.d/*"))
  }

  @Test func installRunsTheFixedScriptThenRedetects() async {
    let runner = RecordingRunner(outcome: .succeeded)
    let outcome = await permission(runner: runner).install()
    #expect(outcome == .completed(.ready))
    #expect(
      await runner.scripts
        == [ClosedLidPermission.appleScriptSource(for: ClosedLidPermission.installScript)])
  }

  @Test func installReportsTheResultingStateEvenWhenItIsStillBlocked() async {
    let outcome = await permission(probe: false).install()
    #expect(outcome == .completed(.blocked))
  }

  @Test func removeRunsTheFixedScriptThenRedetects() async {
    let runner = RecordingRunner(outcome: .succeeded)
    let outcome = await permission(info: nil, probe: false, runner: runner).remove()
    #expect(outcome == .completed(.notInstalled))
    #expect(
      await runner.scripts
        == [ClosedLidPermission.appleScriptSource(for: ClosedLidPermission.removeScript)])
  }

  @Test func cancellingTheAdminPromptIsNotAnError() async {
    let runner = RecordingRunner(outcome: .cancelled)
    #expect(await permission(runner: runner).install() == .cancelled)
    #expect(await permission(runner: runner).remove() == .cancelled)
    #expect(
      ClosedLidPermission.outcome(
        status: 1, stderr: "execution error: User canceled. (-128)") == .cancelled)
    #expect(ClosedLidPermission.outcome(status: 1, stderr: "boom\n") == .failed("boom"))
    #expect(
      ClosedLidPermission.outcome(status: 1, stderr: "")
        == .failed("The administrator command failed."))
    #expect(ClosedLidPermission.outcome(status: 0, stderr: "") == .succeeded)
    #expect(
      ClosedLidPermission.outcome(status: 15, stderr: "", timedOut: true)
        == .failed("The administrator prompt timed out."))
  }

  @Test func theProbeReSetsTheCurrentValueWithoutPromptingOrCachedCredentials() {
    #expect(
      ClosedLidPermission.probeArguments(current: true)
        == ["-n", "-k", "/usr/bin/pmset", "-a", "disablesleep", "1"])
    #expect(
      ClosedLidPermission.probeArguments(current: false)
        == ["-n", "-k", "/usr/bin/pmset", "-a", "disablesleep", "0"])
  }

  /// A stand-in for sudo. Listing succeeds for the directions in `listed`, but running the command
  /// only succeeds when the rule is NOPASSWD.
  private final class FakeSudo: @unchecked Sendable {
    private let lock = NSLock()
    private var recorded: [[String]] = []
    let runStatus: Int32
    let timedOut: Bool
    let listed: Set<String>

    init(runStatus: Int32, timedOut: Bool = false, listed: Set<String> = ["0", "1"]) {
      self.runStatus = runStatus
      self.timedOut = timedOut
      self.listed = listed
    }

    var executes: [[String]] { calls.filter { !$0.contains("-l") } }

    var calls: [[String]] { lock.withLock { recorded } }

    func run(_ arguments: [String]) async -> ProcessOutcome? {
      lock.withLock { recorded.append(arguments) }
      let listing = arguments.contains("-l")
      let status = listing ? (listed.contains(arguments.last ?? "") ? 0 : 1) : runStatus
      return ProcessOutcome(status: status, timedOut: timedOut, processID: 1)
    }
  }

  private static func readback(_ value: Bool) -> ClosedLidReadback {
    ClosedLidReadback(effectiveDisabled: value, storedDisabled: value)
  }

  @Test func aPasswordRequiredRuleReadsAsNotAllowed() async {
    let sudo = FakeSudo(runStatus: 1)
    let allowed = await ClosedLidPermission.probe(
      readCurrent: { Self.readback(false) }, run: sudo.run)
    #expect(!allowed)
    #expect(sudo.executes.count == 1)
  }

  @Test func theListingChecksCoverBothDirectionsWithoutPrompting() {
    #expect(
      ClosedLidPermission.listingArguments(disabled: false)
        == ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "0"])
    #expect(
      ClosedLidPermission.listingArguments(disabled: true)
        == ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "1"])
  }

  @Test func aRuleListingOnlyOneDirectionReadsAsNotAllowedAndNeverExecutes() async {
    for listed in [Set(["1"]), Set(["0"]), Set<String>()] {
      let sudo = FakeSudo(runStatus: 0, listed: listed)
      let allowed = await ClosedLidPermission.probe(
        readCurrent: { Self.readback(false) }, run: sudo.run)
      #expect(!allowed, "\(listed)")
      #expect(sudo.executes.isEmpty, "\(listed)")
    }
  }

  @Test func aPasswordlessRuleReadsAsAllowedAndUsesTheCurrentValue() async {
    for current in [false, true] {
      let sudo = FakeSudo(runStatus: 0)
      let allowed = await ClosedLidPermission.probe(
        readCurrent: { Self.readback(current) }, run: sudo.run)
      #expect(allowed)
      #expect(
        sudo.calls == [
          ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "0"],
          ["-n", "-l", "/usr/bin/pmset", "-a", "disablesleep", "1"],
          ["-n", "-k", "/usr/bin/pmset", "-a", "disablesleep", current ? "1" : "0"],
        ])
      #expect(sudo.executes.allSatisfy { $0.contains("-n") && $0.contains("-k") })
    }
  }

  @Test func anUnreadableOrDisagreeingValueReadsAsNotAllowedWithoutRunningSudo() async {
    let unreadable = [
      ClosedLidReadback(),
      ClosedLidReadback(effectiveDisabled: nil, storedDisabled: true),
      ClosedLidReadback(effectiveDisabled: false, storedDisabled: nil),
      ClosedLidReadback(effectiveDisabled: true, storedDisabled: false),
      ClosedLidReadback(effectiveDisabled: false, storedDisabled: true),
    ]
    for readback in unreadable {
      let sudo = FakeSudo(runStatus: 0)
      let allowed = await ClosedLidPermission.probe(readCurrent: { readback }, run: sudo.run)
      #expect(!allowed, "\(readback)")
      #expect(sudo.executes.isEmpty, "\(readback)")
    }
  }

  @Test func aTimedOutOrUnlaunchableProbeReadsAsNotAllowed() async {
    let slow = FakeSudo(runStatus: 0, timedOut: true)
    #expect(!(await ClosedLidPermission.probe(readCurrent: { Self.readback(true) }, run: slow.run)))
    #expect(
      !(await ClosedLidPermission.probe(readCurrent: { Self.readback(true) }, run: { _ in nil })))
  }

  @Test(.timeLimit(.minutes(1)))
  func theOsascriptRunnerMapsExitStatusAndStderr() async {
    let sh = URL(fileURLWithPath: "/bin/sh")
    func run(_ command: String, timeout: TimeInterval = 300) async -> PrivilegedScriptOutcome {
      await OsascriptAdminRunner.execute(
        executable: sh, arguments: ["-c", command], timeout: timeout)
    }
    #expect(await run("exit 0") == .succeeded)
    #expect(await run("echo 'execution error: User canceled. (-128)' >&2; exit 1") == .cancelled)
    #expect(await run("echo 'nope' >&2; exit 1") == .failed("nope"))
    #expect(
      await OsascriptAdminRunner.execute(
        executable: URL(fileURLWithPath: "/nonexistent/osascript"), arguments: [], timeout: 5)
        == .failed("The administrator command couldn't start."))
    #expect(
      await run("exec sleep 300", timeout: 0.3) == .failed("The administrator prompt timed out."))
  }

  @Test(.timeLimit(.minutes(1)))
  func theOsascriptRunnerReturnsPromptlyForFastAndTimedOutChildren() async {
    let clock = ContinuousClock()
    let fast = await clock.measure {
      let outcome = await OsascriptAdminRunner.execute(
        executable: URL(fileURLWithPath: "/usr/bin/true"), arguments: [], timeout: 300)
      #expect(outcome == .succeeded)
    }
    #expect(fast < .seconds(300))
    let slow = await clock.measure {
      let outcome = await OsascriptAdminRunner.execute(
        executable: URL(fileURLWithPath: "/bin/sleep"), arguments: ["300"], timeout: 0.3)
      #expect(outcome == .failed("The administrator prompt timed out."))
    }
    #expect(slow < .seconds(300))
  }

  @Test(.timeLimit(.minutes(1)))
  func theOsascriptRunnerKillsAChildThatIgnoresTermAndOutlivesItsPipe() async {
    let sh = URL(fileURLWithPath: "/bin/sh")
    let clock = ContinuousClock()
    let stubborn = PIDReport()
    let holder = PIDReport()
    let orphan = PIDReport()
    defer { for report in [stubborn, holder, orphan] { report.cleanUp() } }
    // The child ignores TERM and lives for 300 s, so only SIGKILL can have ended it. The 5 s
    // deadline gives it time to set the trap first.
    let ignoring = await clock.measure {
      let outcome = await OsascriptAdminRunner.execute(
        executable: sh,
        arguments: [
          "-c", "trap '' TERM; echo $$ > \"$0\"; exec /bin/sleep 300", stubborn.file.path,
        ],
        timeout: 5)
      #expect(outcome == .failed("The administrator prompt timed out."))
    }
    #expect(ignoring < .seconds(300))
    #expect(stubborn.isGone)
    let holding = await clock.measure {
      let outcome = await OsascriptAdminRunner.execute(
        executable: sh,
        arguments: ["-c", "echo nope >&2; sleep 300 & echo $! > \"$0\"", holder.file.path],
        timeout: 300)
      #expect(outcome == .succeeded)
    }
    #expect(holding < .seconds(300))
    #expect(holder.pid != nil)
    let descendant = await clock.measure {
      let outcome = await OsascriptAdminRunner.execute(
        executable: sh, arguments: ["-c", "sleep 300 & echo $! > \"$0\"; wait", orphan.file.path],
        timeout: 5)
      #expect(outcome == .failed("The administrator prompt timed out."))
    }
    #expect(descendant < .seconds(300))
    #expect(orphan.pid != nil)
  }

  @Test func theAdminPromptBoundIsFiveMinutes() {
    // Separate from BoundedProcess, which caps at 3 seconds and would kill the prompt.
    #expect(OsascriptAdminRunner.promptTimeout == 300)
  }

  @Test func aFailedScriptReportsTheStateAfterward() async {
    let runner = RecordingRunner(outcome: .failed("visudo said no"))
    let outcome = await permission(info: nil, probe: false, runner: runner).install()
    #expect(outcome == .failed("visudo said no", .notInstalled))
  }

  @Test func installRefusesWithoutPromptingForNonAdmins() async {
    let runner = RecordingRunner(outcome: .succeeded)
    let outcome = await permission(admin: false, runner: runner).install()
    guard case .failed(_, .notAdmin) = outcome else {
      Issue.record("expected a notAdmin failure, got \(outcome)")
      return
    }
    #expect(await runner.scripts.isEmpty)
  }

  @Test func restoreNormalSleepRunsTheFixedPmsetCommand() async {
    let runner = RecordingRunner(outcome: .succeeded)
    #expect(await permission(runner: runner).restoreNormalSleep() == .succeeded)
    let scripts = await runner.scripts
    #expect(scripts.count == 1)
    #expect(scripts[0].contains("/usr/bin/pmset -a disablesleep 0"))
    #expect(scripts[0].hasSuffix("with administrator privileges"))
    let cancelled = RecordingRunner(outcome: .cancelled)
    #expect(await permission(runner: cancelled).restoreNormalSleep() == .cancelled)
  }

  @Test func visudoAcceptsTheFixedContent() throws {
    let visudo = "/usr/sbin/visudo"
    guard FileManager.default.isExecutableFile(atPath: visudo) else { return }
    let file = FileManager.default.temporaryDirectory
      .appendingPathComponent("dilated-sudoers-\(UUID().uuidString)")
    try ClosedLidPermission.ruleContent.write(to: file)
    defer { try? FileManager.default.removeItem(at: file) }
    try FileManager.default.setAttributes([.posixPermissions: 0o440], ofItemAtPath: file.path)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: visudo)
    process.arguments = ["-cf", file.path]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = output
    try process.run()
    let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(waitForExit(process), "visudo did not exit.")
    #expect(process.terminationStatus == 0, "\(text)")
  }
}

private actor RecordingRunner: PrivilegedScriptRunning {
  private(set) var scripts: [String] = []
  private let outcome: PrivilegedScriptOutcome
  init(outcome: PrivilegedScriptOutcome) { self.outcome = outcome }
  func run(script: String) -> PrivilegedScriptOutcome {
    scripts.append(script)
    return outcome
  }
}
