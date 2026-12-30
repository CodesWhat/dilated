import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

private final class CLIBundleAnchor {}

/// A stand-in for the app behind the control socket. The real router answers hold requests;
/// the actions that need the app's own services answer from `overrides`.
private final class FakeControlApp: @unchecked Sendable {
  private let lock = NSLock()
  private var engine = WakeEngine()
  private var overrides: [ControlAction: ControlResponse] = [:]
  private var requests: [ControlRequest] = []

  func answer(_ action: ControlAction, with response: ControlResponse) {
    lock.withLock { overrides[action] = response }
  }

  var received: [ControlRequest] { lock.withLock { requests } }
  var labels: [String] { lock.withLock { engine.holds.map(\.label) } }

  func send(_ request: ControlRequest) -> ControlResponse {
    lock.withLock {
      requests.append(request)
      if let response = overrides[request.action] { return response }
      return ControlRouter.handle(request, engine: &engine)
    }
  }
}

private struct CLIResult {
  var status: Int32
  var output: String
  var errors: String
}

private struct CLIWorkspace {
  let directory: URL
  var app: FakeControlApp?
  private var server: LocalSocketServer?

  static func make(withApp: Bool = true, settings: String? = nil) throws -> CLIWorkspace {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "cli-command-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    if let settings {
      try Data(settings.utf8).write(to: directory.appendingPathComponent("settings.json"))
    }
    var workspace = CLIWorkspace(directory: directory)
    if withApp {
      let app = FakeControlApp()
      workspace.app = app
      workspace.server = try LocalSocketServer(endpoint: .init(stateDirectory: directory)) {
        app.send($0)
      }
    }
    return workspace
  }

  private init(directory: URL) { self.directory = directory }

  func finish() {
    server?.stop()
    try? FileManager.default.removeItem(at: directory)
  }

  static var executable: URL {
    Bundle(for: CLIBundleAnchor.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("dilated")
  }

  private var environment: [String: String] {
    var environment = ["DILATED_STATE_DIR": directory.path, "PATH": "/usr/bin:/bin"]
    // Keeps the child's coverage data next to the test run's when coverage is on.
    if let profile = ProcessInfo.processInfo.environment["LLVM_PROFILE_FILE"] {
      environment["LLVM_PROFILE_FILE"] = profile
    }
    return environment
  }

  /// Starts `dilated` in a session of its own, through `launcher` when one is given.
  func start(
    _ arguments: [String], terminal: Bool = false, launcher: [String] = []
  ) throws -> SessionProcess {
    try SessionProcess(
      launcher + [Self.executable.path] + arguments, environment: environment, terminal: terminal,
      outputFile: directory.appendingPathComponent("session-\(UUID().uuidString.prefix(6))"))
  }

  /// The hold went back through the app and nothing the command started is left.
  func expectReleased(after dilated: SessionProcess) async throws {
    try await dilated.waitForEmptySession()
    let app = try #require(app)
    #expect(app.received.map(\.action).contains(.release))
    #expect(app.labels.isEmpty)
  }

  func run(_ arguments: [String], executable: URL = Self.executable) async throws -> CLIResult {
    let outputFile = directory.appendingPathComponent("stdout-\(UUID().uuidString.prefix(6))")
    let errorFile = directory.appendingPathComponent("stderr-\(UUID().uuidString.prefix(6))")
    FileManager.default.createFile(atPath: outputFile.path, contents: nil)
    FileManager.default.createFile(atPath: errorFile.path, contents: nil)
    let output = try FileHandle(forWritingTo: outputFile)
    let errors = try FileHandle(forWritingTo: errorFile)
    defer {
      try? output.close()
      try? errors.close()
    }
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = output
    process.standardError = errors
    try process.run()
    let deadline = ContinuousClock.now.advanced(by: .seconds(30))
    while process.isRunning, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(10))
    }
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
    try #require(!process.isRunning, "dilated \(arguments.joined(separator: " ")) did not exit")
    return CLIResult(
      status: process.terminationReason == .uncaughtSignal
        ? 128 + process.terminationStatus : process.terminationStatus,
      output: String(decoding: try Data(contentsOf: outputFile), as: UTF8.self),
      errors: String(decoding: try Data(contentsOf: errorFile), as: UTF8.self))
  }
}

struct CLICommandProcessTests {
  @Test func loginRecoveryCommandWithEmptyStateExitsSilently() async throws {
    let workspace = try CLIWorkspace.make(withApp: false)
    defer { workspace.finish() }
    let result = try await workspace.run(["_recover-at-login"])

    #expect(result.status == 0)
    #expect(result.output.isEmpty)
    #expect(result.errors.isEmpty)
    let store = ClosedLidMarkerStore(directory: workspace.directory)
    #expect(store.read() == nil)
    #expect(!FileManager.default.fileExists(atPath: store.lockFile.path))
  }

  @Test func helpAndNoArgumentsPrintUsageAndSucceed() async throws {
    let workspace = try CLIWorkspace.make(withApp: false)
    defer { workspace.finish() }
    for arguments in [[], ["--help"], ["-h"], ["help"]] {
      let result = try await workspace.run(arguments)
      #expect(result.status == 0)
      #expect(result.output.hasPrefix("Usage: dilated status"))
      #expect(result.output.contains("dilated package-check"))
      for command in ["prepare-update", "prepare-uninstall"] {
        #expect(
          result.output.contains(
            "Turn off closed-lid mode before running \(command), unless only agents hold it."))
      }
      #expect(
        result.output.contains(
          """
          It tries to remove the integrations Dilated installed for Claude Code,
          Codex, OpenCode, Gemini CLI, Antigravity, Copilot CLI, Cursor and Grok Build CLI.
          Check each tool afterward.
          """))
      #expect(result.errors.isEmpty)
    }
  }

  @Test func parseErrorsGoToStandardErrorWithTheToolPrefixAndExitOne() async throws {
    let workspace = try CLIWorkspace.make(withApp: false)
    defer { workspace.finish() }
    let cases: [([String], String)] = [
      (["bogus"], "dilated: Unknown command: bogus. Use dilated --help.\n"),
      (["on", "--for"], "dilated: Missing value for --for.\n"),
      (["release"], "dilated: release requires --id or --label.\n"),
      (["hold"], "dilated: hold requires --ttl or --for, for example --ttl 10m.\n"),
      (["run"], "dilated: Use dilated run -- command arguments.\n"),
      (["package-check", "extra"], "dilated: Use dilated package-check.\n"),
    ]
    for (arguments, expected) in cases {
      let result = try await workspace.run(arguments)
      #expect(result.status == 1, "\(arguments)")
      #expect(result.errors == expected, "\(arguments)")
      #expect(result.output.isEmpty, "\(arguments)")
    }
  }

  /// The CLI ships inside Dilated.app, where Bundle.main is the app and finds its catalog. Its output
  /// stays English however the app is translated.
  @Test func staysEnglishInsideAnAppTranslatedIntoTheUsersLanguage() async throws {
    let workspace = try CLIWorkspace.make(withApp: false)
    defer { workspace.finish() }
    let app = workspace.directory.appendingPathComponent("Dilated.app")
    let contents = app.appendingPathComponent("Contents")
    let executable = contents.appendingPathComponent("MacOS/dilated")
    let french = contents.appendingPathComponent("Resources/fr.lproj")
    for directory in [executable.deletingLastPathComponent(), french] {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    try FileManager.default.copyItem(at: CLIWorkspace.executable, to: executable)
    let info: [String: Any] = [
      "CFBundleIdentifier": "invalid.dilated.cli-language", "CFBundleExecutable": "dilated",
      "CFBundlePackageType": "APPL", "CFBundleDevelopmentRegion": "en",
      "CFBundleLocalizations": ["en", "fr"],
    ]
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0).write(
      to: contents.appendingPathComponent("Info.plist"))
    try Data(#""That duration isn't valid. Use a value such as 90m or 2h." = "En français.";"#.utf8)
      .write(to: french.appendingPathComponent("Localizable.strings"))
    #expect(Bundle(url: app)?.localizations.contains("fr") == true)

    // -AppleLanguages sets one process's language and leaves the Mac's alone. The parser stops at
    // the bad duration, before it reaches these two arguments.
    let result = try await workspace.run(
      ["on", "--for", "bogus", "-AppleLanguages", "(fr)"], executable: executable)

    #expect(result.status == 1)
    #expect(result.errors == "dilated: That duration isn't valid. Use a value such as 90m or 2h.\n")
  }

  @Test func statusWithoutTheAppFailsInsteadOfLaunchingIt() async throws {
    let workspace = try CLIWorkspace.make(withApp: false)
    defer { workspace.finish() }
    for arguments in [["status"], ["lid-permission", "status"], ["helper", "status"]] {
      let result = try await workspace.run(arguments)
      #expect(result.status == 1, "\(arguments)")
      #expect(result.errors.hasPrefix("dilated: "), "\(arguments)")
      #expect(result.output.isEmpty, "\(arguments)")
    }
  }

  @Test func statusReportsIdleThenEachActiveHold() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    #expect(try await workspace.run(["status"]).output == "Sleeping normally.\n")

    let timed = try await workspace.run(["on", "--for", "2h", "--label", "build"])
    #expect(timed.status == 0)
    let timedID = try #require(UUID(uuidString: timed.output.trimmingCharacters(in: .newlines)))
    let open = try await workspace.run(["on", "--label", "long"])
    let openID = try #require(UUID(uuidString: open.output.trimmingCharacters(in: .newlines)))

    let lines = try await workspace.run(["status"]).output.split(separator: "\n").map(String.init)
    #expect(lines.count == 2)
    let timedLine = try #require(lines.first { $0.hasPrefix(timedID.uuidString) })
    #expect(timedLine.contains("  build  until "))
    #expect(lines.contains("\(openID.uuidString)  long  indefinitely"))
  }

  @Test func statusAndStartPrintJSONWithoutTheHumanText() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let started = try await workspace.run(["on", "--json", "--label", "json"])
    let response = try WireJSON.decode(ControlResponse.self, from: Data(started.output.utf8))
    #expect(response.ok)
    #expect(response.snapshot?.holds.map(\.label) == ["json"])
    let status = try WireJSON.decode(
      ControlResponse.self, from: Data(try await workspace.run(["status", "--json"]).output.utf8))
    #expect(status.snapshot?.holds.count == 1)
  }

  @Test func offReleasesByLabelAndByIDAndStopsEverythingOtherwise() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    _ = try await workspace.run(["on", "--label", "alpha"])
    let beta = try await workspace.run(["on", "--label", "beta"])
    _ = try await workspace.run(["on", "--label", "gamma"])
    #expect(try await workspace.run(["off", "--label", "alpha"]).status == 0)
    #expect(Set(app.labels) == ["beta", "gamma"])
    let betaID = beta.output.trimmingCharacters(in: .newlines)
    #expect(try await workspace.run(["off", "--id", betaID]).status == 0)
    #expect(app.labels == ["gamma"])
    #expect(try await workspace.run(["off"]).status == 0)
    #expect(app.labels.isEmpty)
  }

  @Test func aRejectedRequestPrintsTheAppsMessageAndExitsOne() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let result = try await workspace.run(["release", "--label", "nothing-here"])
    #expect(result.status == 1)
    #expect(result.output.isEmpty)
    #expect(result.errors.hasPrefix("dilated: "))
    let json = try await workspace.run(["release", "--label", "nothing-here", "--json"])
    #expect(json.status == 1)
    #expect(json.errors.isEmpty)
    let response = try WireJSON.decode(ControlResponse.self, from: Data(json.output.utf8))
    #expect(!response.ok)
  }

  @Test func aRejectionWithoutAMessageUsesTheDefaultText() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    try #require(workspace.app).answer(.status, with: ControlResponse(ok: false))
    let result = try await workspace.run(["status"])
    #expect(result.status == 1)
    #expect(result.errors == "dilated: Dilated rejected the request.\n")
  }

  @Test func pausedAutomationExitsFourSoScriptsCanTellItApart() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    app.answer(
      .start,
      with: ControlResponse(
        ok: false, message: "Automation is paused.", code: WakeError.automationPaused.rawValue))
    let result = try await workspace.run(["on"])
    #expect(result.status == 4)
    #expect(result.errors == "dilated: Automation is paused.\n")
    let json = try await workspace.run(["on", "--json"])
    #expect(json.status == 4)
    #expect(json.errors.isEmpty)
  }

  @Test func leavingArmsAndCancelsWithItsOwnConfirmation() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let armed = try await workspace.run(["leaving"])
    #expect(armed.status == 0)
    #expect(armed.output == "Sleep when idle is armed.\n")
    let cancelled = try await workspace.run(["leaving", "--cancel"])
    #expect(cancelled.output == "Sleep when idle cancelled.\n")
    let actions = try #require(workspace.app).received.map(\.action)
    #expect(actions == [.leaving, .cancelLeaving])
  }

  @Test func statusMentionsAPendingLeavingAfterTheHoldList() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    var response = ControlResponse(ok: true, snapshot: EngineSnapshot())
    response.leavingPending = true
    try #require(workspace.app).answer(.status, with: response)
    let result = try await workspace.run(["status"])
    #expect(result.output == "Sleeping normally.\nSleep when idle is armed.\n")
  }

  @Test func leavingWithAnActionNamesItWhenArmingShowingAndCancelling() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let armed = try await workspace.run(["leaving", "--action", "display-off"])
    #expect(armed.status == 0)
    #expect(armed.output == "Display off when idle is armed.\n")
    let status = try await workspace.run(["status"])
    #expect(status.output.isEmpty || status.output.contains("Sleeping normally."))
    let cancelled = try await workspace.run(["leaving", "--cancel"])
    #expect(cancelled.output == "Display off when idle cancelled.\n")
    #expect(
      try #require(workspace.app).received.map(\.leavingAction) == [.displayOff, nil, nil])
  }

  @Test func statusNamesTheArmedAction() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    var response = ControlResponse(ok: true, snapshot: EngineSnapshot())
    response.leavingPending = true
    response.leavingAction = .screenSaver
    try #require(workspace.app).answer(.status, with: response)
    let result = try await workspace.run(["status"])
    #expect(result.output == "Sleeping normally.\nScreen saver when idle is armed.\n")
  }

  @Test(arguments: [false, true])
  func anOlderAppThatWouldSleepIsDisarmedAndReported(json: Bool) async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    app.answer(.leaving, with: ControlResponse(ok: true, snapshot: EngineSnapshot()))
    let result = try await workspace.run(
      ["leaving", "--action", "screen-saver"] + (json ? ["--json"] : []))
    #expect(result.status == 1)
    #expect(app.received.map(\.action) == [.leaving, .cancelLeaving])
    if json {
      #expect(result.output.contains("Restart Dilated to use this action."))
    } else {
      #expect(result.errors == "dilated: Restart Dilated to use this action.\n")
    }
  }

  @Test func anOlderAppIsFineForSleep() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    app.answer(.leaving, with: ControlResponse(ok: true, snapshot: EngineSnapshot()))
    let result = try await workspace.run(["leaving", "--action", "sleep"])
    #expect(result.status == 0 && result.output == "Sleep when idle is armed.\n")
    #expect(app.received.map(\.action) == [.leaving])
  }

  @Test func statusSaysWhenAutomationIsPaused() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    var snapshot = EngineSnapshot()
    snapshot.automationPaused = true
    try #require(workspace.app).answer(.status, with: ControlResponse(ok: true, snapshot: snapshot))
    #expect(
      try await workspace.run(["status"]).output == "Sleeping normally. Automation paused.\n")
  }

  @Test func holdSendsALeaseAndRenewalKeepsTheID() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    let created = try await workspace.run(["hold", "--ttl", "10m", "--label", "agent"])
    let id = created.output.trimmingCharacters(in: .newlines)
    #expect(UUID(uuidString: id) != nil)
    let renewed = try await workspace.run(["hold", "--id", id, "--ttl", "20m"])
    #expect(renewed.status == 0)
    #expect(renewed.output.trimmingCharacters(in: .newlines) == id)
    #expect(app.received.map(\.action) == [.lease, .renew])
    #expect(app.received.last?.duration == 1200)
  }

  @Test func lidPermissionAndHelperCommandsPrintTheAppsAnswer() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    app.answer(.lidPermissionStatus, with: ControlResponse(ok: true, lidPermission: "ready"))
    app.answer(
      .lidPermissionInstall, with: ControlResponse(ok: true, message: "Permission installed."))
    app.answer(.lidPermissionRemove, with: ControlResponse(ok: true))
    app.answer(.helperStatus, with: ControlResponse(ok: true, message: "Helper absent."))
    app.answer(.helperSetup, with: ControlResponse(ok: true))
    #expect(try await workspace.run(["lid-permission", "status"]).output == "ready\n")
    #expect(
      try await workspace.run(["lid-permission", "install"]).output == "Permission installed.\n")
    #expect(
      try await workspace.run(["lid-permission", "remove"]).output
        == "Closed-lid permission updated.\n")
    #expect(try await workspace.run(["helper", "status"]).output == "Helper absent.\n")
    #expect(try await workspace.run(["helper", "setup"]).output == "Done.\n")
  }

  @Test func closedLidRequestsWithoutTheAppAreRefusedByTheRouter() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let result = try await workspace.run(["on", "--lid"])
    #expect(result.status == 1)
    #expect(result.errors == "dilated: Closed-lid requests require the Dilated app.\n")
  }

  @Test func prepareUpdateNeedsTheAppToIdentifyItself() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    app.answer(.prepareUpdate, with: ControlResponse(ok: true, message: "Prepared."))
    let result = try await workspace.run(["prepare-update"])
    #expect(result.status == 1)
    #expect(
      result.errors
        == "dilated: Dilated didn't identify the prepared app. Update both app and CLI.\n")
  }

  @Test func prepareUpdateFinishesWhenThePreparedAppIsAlreadyGone() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    // A pid that no live process owns: nothing is left to quit.
    app.answer(
      .prepareUpdate, with: ControlResponse(ok: true, message: "Prepared.", appPID: 999_999))
    app.answer(.prepareUninstall, with: ControlResponse(ok: true, appPID: 999_999))
    let update = try await workspace.run(["prepare-update"])
    #expect(update.status == 0)
    #expect(update.output == "Prepared.\n")
    let uninstall = try await workspace.run(["prepare-uninstall", "--remove-lid-permission"])
    #expect(uninstall.output == "Done.\n")
    #expect(try #require(app.received.last).removeLidPermission)
  }

  @Test func aFailedPreparationSkipsTheQuitStep() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    try #require(workspace.app).answer(
      .prepareUpdate, with: ControlResponse(ok: false, message: "Busy.", appPID: 1))
    let result = try await workspace.run(["prepare-update"])
    #expect(result.status == 1)
    #expect(result.errors == "dilated: Busy.\n")
  }

  @Test func packageCheckRefusesACLIThatIsNotInsideAnInstalledApp() async throws {
    let workspace = try CLIWorkspace.make(withApp: false)
    defer { workspace.finish() }
    let result = try await workspace.run(["package-check"])
    #expect(result.status == 1)
    #expect(
      result.errors == "dilated: Use the command line tool inside the installed Dilated app.\n")
    #expect(result.output.isEmpty)
  }

  @Test func packageCheckInsideAnAppRefusesWithoutPreparation() async throws {
    let workspace = try CLIWorkspace.make(withApp: false)
    defer { workspace.finish() }
    let executable = workspace.directory.appendingPathComponent(
      "Dilated.app/Contents/MacOS/dilated")
    try FileManager.default.createDirectory(
      at: executable.deletingLastPathComponent(), withIntermediateDirectories: true)
    try FileManager.default.copyItem(at: CLIWorkspace.executable, to: executable)
    let result = try await workspace.run(["package-check"], executable: executable)
    #expect(result.status == 1)
    #expect(result.output.isEmpty)
    // A Mac with Dilated open, or its old helper, is refused before the missing preparation.
    let refusals = [
      "dilated: Dilated is still running. Use prepare-update",
      "dilated: Dilated's helper is still registered",
      "dilated: Run dilated prepare-update before upgrading",
    ]
    #expect(refusals.contains { result.errors.hasPrefix($0) }, "\(result.errors)")
  }

  @Test func statusAssertionsListsAssertionsWithAndWithoutTheApp() async throws {
    let withoutApp = try CLIWorkspace.make(withApp: false)
    defer { withoutApp.finish() }
    let plain = try await withoutApp.run(["status", "--assertions"])
    #expect(plain.status == 0)
    #expect(plain.errors.isEmpty)
    let json = try await withoutApp.run(["status", "--assertions", "--json"])
    #expect(json.status == 0)
    #expect(try JSONSerialization.jsonObject(with: Data(json.output.utf8)) is [String: Any])

    let withApp = try CLIWorkspace.make()
    defer { withApp.finish() }
    #expect(try await withApp.run(["status", "--assertions"]).status == 0)
  }

  @Test func agentVerbsPrintTheRunIDAndHonorJSON() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    let begun = try await workspace.run(["agent", "begin", "--agent", "codex", "--run", "r1"])
    #expect(begun.status == 0)
    #expect(UUID(uuidString: begun.output.trimmingCharacters(in: .newlines)) != nil)
    #expect(app.labels.count == 1)
    let json = try await workspace.run([
      "agent", "renew", "--agent", "codex", "--run", "r1", "--json",
    ])
    #expect(json.status == 0)
    #expect(try WireJSON.decode(ControlResponse.self, from: Data(json.output.utf8)).ok)
    let ended = try await workspace.run(["agent", "end", "--agent", "codex", "--run", "r1"])
    #expect(ended.status == 0)
    #expect(app.labels.isEmpty)
  }

  @Test func agentBeginPausedExitsFourAndMalformedAgentArgumentsFail() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    _ = app.send(ControlRequest(action: .stopAll))
    app.answer(
      .lease,
      with: ControlResponse(
        ok: false, message: "Automation is paused.", code: WakeError.automationPaused.rawValue))
    let paused = try await workspace.run(["agent", "begin", "--agent", "codex", "--run", "r2"])
    #expect(paused.status == 4)
    #expect(paused.errors.hasPrefix("dilated: "))
    let invalid = try await workspace.run(["agent", "begin", "--agent", "bad name", "--run", "r2"])
    #expect(invalid.status == 1)
    #expect(invalid.errors.hasPrefix("dilated: "))
  }

  @Test func theHookEntryPointStaysSilentOnBadInput() async throws {
    let workspace = try CLIWorkspace.make()
    defer { workspace.finish() }
    for arguments in [
      ["agent", "claude-hook"], ["agent", "claude-hook", "--pid", "abc", "x"],
      ["agent", "claude-hook", "--wrong", "1", "x"],
      ["agent", "grok-hook"], ["agent", "grok-hook", "--pid", "abc"],
    ] {
      let result = try await workspace.run(arguments)
      #expect(result.status == 0, "\(arguments)")
      #expect(result.output.isEmpty && result.errors.isEmpty, "\(arguments)")
    }
  }
}

struct CLIRunCommandProcessTests {
  /// `dilated run` reads the real power state, and with Low Power Mode on it refuses to start a hold
  /// unless settings.json overrides it. The override keeps these tests off the host's power mode.
  private static func workspace(withApp: Bool = true) throws -> CLIWorkspace {
    try CLIWorkspace.make(withApp: withApp, settings: #"{"overrideLowPower":true}"#)
  }

  @Test func runPassesThroughOutputAndTheChildsExitStatus() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let ok = try await workspace.run(["run", "--label", "job", "--", "echo", "hello"])
    #expect(ok.status == 0)
    #expect(ok.output == "hello\n")
    let failed = try await workspace.run(["run", "--", "sh", "-c", "echo oops >&2; exit 7"])
    #expect(failed.status == 7)
    #expect(failed.errors == "oops\n")
  }

  @Test func runReportsASignalDeathAs128PlusTheSignal() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let result = try await workspace.run(["run", "--", "sh", "-c", "kill -TERM $$"])
    #expect(result.status == 128 + SIGTERM)
  }

  @Test func runHoldsAwakeThroughTheAppAndReleasesWhenTheChildEnds() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let app = try #require(workspace.app)
    let result = try await workspace.run(["run", "--label", "tracked", "--", "true"])
    #expect(result.status == 0)
    let actions = app.received.map(\.action)
    #expect(actions.first == .runner)
    #expect(actions.contains(.release))
    #expect(app.received.first?.label == "tracked")
    #expect(app.labels.isEmpty)
  }

  @Test func runWorksWithoutTheAppAndStillReportsTheChildStatus() async throws {
    let workspace = try Self.workspace(withApp: false)
    defer { workspace.finish() }
    let result = try await workspace.run(["run", "--", "sh", "-c", "echo local; exit 3"])
    #expect(result.status == 3)
    #expect(result.output == "local\n")
  }

  @Test func runRefusesWhenAutomationIsPausedAndTheAppIsAbsent() async throws {
    let workspace = try Self.workspace(withApp: false)
    defer { workspace.finish() }
    var snapshot = EngineSnapshot()
    snapshot.automationPaused = true
    try StateStore(directory: workspace.directory).save(snapshot)
    let result = try await workspace.run(["run", "--", "echo", "never"])
    #expect(result.status == 1)
    #expect(result.output.isEmpty)
    #expect(result.errors.hasPrefix("dilated: "))
  }

  @Test func runSurfacesAnAppRejectionAsAnError() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    try #require(workspace.app).answer(
      .runner, with: ControlResponse(ok: false, message: "Low Power Mode is on."))
    let result = try await workspace.run(["run", "--", "echo", "never"])
    #expect(result.status == 1)
    #expect(result.output.isEmpty)
    #expect(result.errors == "dilated: Low Power Mode is on.\n")
  }

  @Test func aLowPowerRefusalNamesTheOverrideFlag() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    try #require(workspace.app).answer(
      .start,
      with: ControlResponse(ok: false, message: "Low Power Mode is on.", code: "lowPowerMode"))
    let result = try await workspace.run(["on"])
    #expect(result.status == 1)
    #expect(result.errors == "dilated: Low Power Mode is on. Or pass --override-low-power.\n")
  }

  @Test func aLowPowerRefusalFromTheAppDuringRunNamesTheOverrideFlagOnce() async throws {
    // The setting lets the CLI's own check pass, so the refusal is the app's.
    let workspace = try CLIWorkspace.make(settings: #"{"overrideLowPower":true}"#)
    defer { workspace.finish() }
    try #require(workspace.app).answer(
      .runner,
      with: ControlResponse(ok: false, message: "Low Power Mode is on.", code: "lowPowerMode"))
    let result = try await workspace.run(["run", "--", "echo", "never"])
    #expect(result.status == 1)
    #expect(result.output.isEmpty)
    #expect(result.errors == "dilated: Low Power Mode is on. Or pass --override-low-power.\n")
  }

  @Test func runAbandonsAnUnknownCommandWithEnvsStatus() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let result = try await workspace.run(["run", "--", "dilated-no-such-command-xyz"])
    #expect(result.status == 127)
  }
}

/// `dilated run` passes signals and terminal input on to its command. Each of these starts
/// `dilated` in a session of its own, with a terminal only where the test says so.
struct CLIRunSignalProcessTests {
  private static func workspace() throws -> CLIWorkspace {
    try CLIWorkspace.make(settings: #"{"overrideLowPower":true}"#)
  }

  private static let waiting = ["run", "--", "sh", "-c", "echo ready; exec sleep 30"]

  /// Reports how it found the signal named first, counts its arrivals, and prints the count when the
  /// signal named second arrives. The alarm ends it if a test can't.
  private static let counter = [
    "run", "--", "perl", "-e",
    #"""
    my ($counted, $report) = @ARGV;
    alarm 60;
    $| = 1;
    print "at launch: ", ($SIG{$counted} || "DEFAULT"), "\n";
    my $count = 0;
    $SIG{$counted} = sub { $count++; print "got it\n" };
    $SIG{$report} = sub { print "received: $count\n"; exit 0 };
    print "ready\n";
    sleep 1 while 1;
    """#,
  ]

  @Test(arguments: [SIGINT, SIGQUIT, SIGTERM, SIGHUP])
  func aSignalSentOnlyToDilatedReachesTheCommand(signal: Int32) async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start(Self.waiting)
    defer { dilated.finish() }
    try await dilated.waitForOutput("ready")

    try dilated.send(signal)

    #expect(try await dilated.exitStatus() == 128 + signal)
    try await workspace.expectReleased(after: dilated)
  }

  @Test func aCommandThatHandlesInterruptKeepsItsOwnExitStatus() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start([
      "run", "--", "perl", "-e",
      #"alarm 60; $| = 1; $SIG{INT} = sub { exit 0 }; print "ready\n"; sleep 1 while 1"#,
    ])
    defer { dilated.finish() }
    try await dilated.waitForOutput("ready")

    try dilated.send(SIGINT)

    #expect(try await dilated.exitStatus() == 0)
    try await workspace.expectReleased(after: dilated)
  }

  @Test(arguments: [("HUP", "TERM"), ("INT", "TERM"), ("QUIT", "TERM"), ("TERM", "HUP")])
  func aSignalIgnoredAtLaunchStaysIgnoredAndIsNotPassedOn(ignored: String, report: String)
    async throws
  {
    let numbers = ["HUP": SIGHUP, "INT": SIGINT, "QUIT": SIGQUIT, "TERM": SIGTERM]
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start(
      Self.counter + [ignored, report],
      launcher: ["/bin/sh", "-c", "trap '' \(ignored); exec \"$0\" \"$@\""])
    defer { dilated.finish() }
    try await dilated.waitForOutput("ready")
    #expect(dilated.output.contains("at launch: IGNORE"), "\(dilated.output)")

    try dilated.send(try #require(numbers[ignored]))
    try dilated.send(try #require(numbers[report]))

    #expect(try await dilated.exitStatus() == 0)
    #expect(dilated.output.contains("received: 0"), "\(dilated.output)")
    try await workspace.expectReleased(after: dilated)
  }

  @Test func theCommandReadsFromTheTerminal() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start(
      ["run", "--", "sh", "-c", #"echo ready; read line; echo "GOT:$line""#], terminal: true)
    defer { dilated.finish() }
    try await dilated.waitForOutput("ready")

    try dilated.type("hello\n")

    try await dilated.waitForOutput("GOT:hello")
    #expect(try await dilated.exitStatus() == 0)
    try await workspace.expectReleased(after: dilated)
  }

  @Test func controlCEndsTheWholeCommandAtOnce() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    // The inner shell says it's ready, so the outer one has started it by the time Ctrl-C arrives.
    let dilated = try workspace.start(
      ["run", "--", "sh", "-c", #"sh -c "echo ready; exec sleep 20"; echo after"#], terminal: true)
    defer { dilated.finish() }
    try await dilated.waitForOutput("ready")

    try dilated.type("\u{3}")

    #expect(try await dilated.exitStatus(within: .seconds(15)) == 128 + SIGINT)
    #expect(!dilated.output.contains("after"))
    try await workspace.expectReleased(after: dilated)
  }

  @Test(arguments: [("\u{3}", "INT"), ("\u{1C}", "QUIT")])
  func aKeyedSignalReachesTheCommandOnce(key: String, name: String) async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start(Self.counter + [name, "TERM"], terminal: true)
    defer { dilated.finish() }
    try await dilated.waitForOutput("ready")

    try dilated.type(key)
    try await dilated.waitForOutput("got it")
    // dilated takes the two signals in order, so a second copy would arrive before this one.
    try dilated.send(SIGTERM)

    #expect(try await dilated.exitStatus() == 0)
    #expect(dilated.output.contains("received: 1"), "\(dilated.output)")
    try await workspace.expectReleased(after: dilated)
  }

  @Test func interruptSentToABackgroundJobReachesTheCommand() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let shell = try workspace.start(
      Self.waiting, terminal: true,
      launcher: [
        "/bin/sh", "-c", #"set -m; "$0" "$@" & echo "job=$!."; wait $!; echo "status=$?.""#,
      ])
    defer { shell.finish() }
    try await shell.waitForOutput("ready")
    try await shell.waitForOutput("job=")
    let job = try #require(shell.output.firstMatch(of: /job=(\d+)\./).flatMap { pid_t($0.1) })
    try #require(getsid(job) == shell.pid)

    try #require(kill(job, SIGINT) == 0)

    try await shell.waitForOutput("status=\(128 + SIGINT).")
    _ = try await shell.exitStatus()
    try await workspace.expectReleased(after: shell)
  }

  @Test func controlZStopsDilatedAndTheCommandAndForegroundResumesBoth() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let shell = try workspace.start(
      ["run", "--", "sh", "-c", #"echo ready; read line; echo "GOT:$line""#], terminal: true,
      // Only an interactive shell notices that its foreground job stopped.
      launcher: [
        "/bin/bash", "--norc", "--noprofile", "-i", "-c", #""$0" "$@"; echo "stopped=$?."; fg"#,
      ])
    defer { shell.finish() }
    try await shell.waitForOutput("ready")

    try shell.type("\u{1A}")
    try await shell.waitForOutput("stopped=\(128 + SIGTSTP).")
    try shell.type("hello\n")

    try await shell.waitForOutput("GOT:hello")
    #expect(try await shell.exitStatus() == 0)
    try await workspace.expectReleased(after: shell)
  }

  @Test func closingTheTerminalEndsTheCommand() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start(Self.waiting, terminal: true)
    defer { dilated.finish() }
    try await dilated.waitForOutput("ready")

    dilated.hangUp()

    #expect(try await dilated.exitStatus() == 128 + SIGHUP)
    try await workspace.expectReleased(after: dilated)
  }

  @Test func theCommandGetsOnlyTheThreeStandardDescriptors() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start([
      "run", "--", "perl", "-MPOSIX", "-e",
      #"print join(" ", grep { my @found = POSIX::fstat($_) } 0..255), "\n""#,
    ])
    defer { dilated.finish() }

    #expect(try await dilated.exitStatus() == 0)
    #expect(dilated.output == "0 1 2\n")
  }

  @Test func aClosedStandardInputStillStartsTheCommand() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start(
      ["run", "--", "echo", "started"],
      launcher: ["/bin/sh", "-c", #"exec "$0" "$@" 0<&-"#])
    defer { dilated.finish() }

    #expect(try await dilated.exitStatus() == 0)
    #expect(dilated.output == "started\n")
  }

  @Test func anIgnoredChildSignalDoesNotLoseTheExitStatus() async throws {
    let workspace = try Self.workspace()
    defer { workspace.finish() }
    let dilated = try workspace.start(
      ["run", "--", "sh", "-c", "exit 7"],
      launcher: ["/usr/bin/perl", "-e", #"$SIG{CHLD} = "IGNORE"; exec @ARGV"#])
    defer { dilated.finish() }

    #expect(try await dilated.exitStatus() == 7)
  }
}
