import Foundation
import Testing

@testable import DilatedCore

/// Text the app shows from the core modules goes through the string catalog. A test process has no
/// catalog and gets the keys, so these pin the English and everything that must not follow it.
struct LocalizedCopyTests {
  @Test func holdEndReasonsKeepTheirTitlesAndRawValues() {
    #expect(
      HoldEndReason.allCases.map { "\($0.rawValue)=\($0.title)" } == [
        "stopped=Stopped", "expired=Timer ended", "lowBattery=Battery limit",
        "lowPowerMode=Low Power Mode", "tooHot=Mac too hot", "conditionEnded=Conditions ended",
        "reconfigured=Trigger changed or paused", "sleep=Mac went to sleep",
        "userSwitch=Switched users", "screenLocked=Screen locked",
        "onBattery=Switched to battery", "quit=Quit", "update=App update",
        "packageRemoval=Prepared for removal", "helperFailure=Closed-lid start failed",
        "interrupted=Interrupted at the last save",
        "recordingDisabled=History recording turned off", "unrecognized=Ended",
      ])
  }

  @Test func leavingActionsKeepEverySentence() {
    #expect(
      LeavingAction.allCases.map {
        [
          $0.rawValue, $0.title, $0.armedTitle, $0.cancelTitle, $0.cancelledMessage, $0.armFailure,
          $0.failure,
        ]
      } == [
        [
          "sleep", "Sleep", "Sleep when idle is set", "Cancel sleep when idle",
          "Sleep when idle cancelled.", "Couldn't set sleep when idle.",
          "Couldn't sleep when idle",
        ],
        [
          "lock", "Lock screen", "Lock when idle is set", "Cancel lock when idle",
          "Lock when idle cancelled.", "Couldn't set lock when idle.",
          "Couldn't lock the screen when idle",
        ],
        [
          "display-off", "Turn off display", "Display off when idle is set",
          "Cancel display off when idle", "Display off when idle cancelled.",
          "Couldn't set display off when idle.", "Couldn't turn off the display when idle",
        ],
        [
          "screen-saver", "Start screen saver", "Screen saver when idle is set",
          "Cancel screen saver when idle", "Screen saver when idle cancelled.",
          "Couldn't set screen saver when idle.", "Couldn't start the screen saver when idle",
        ],
      ])
  }

  @Test func eventActionsKeepTheirTitlesRawValuesAndMessages() {
    #expect(
      EventAction.Event.allCases.map { "\($0.rawValue)=\($0.title)" } == [
        "hold-started=A hold starts", "hold-ended=A hold ends",
        "closed-lid-stopped=Closed-lid mode stops", "agent-finished=An agent finishes",
      ])
    #expect(
      EventAction.Kind.allCases.map { "\($0.rawValue)=\($0.title)" } == [
        "shortcut=Run a Shortcut", "script=Run a script",
      ])
    func message(_ name: String, _ kind: EventAction.Kind = .script) -> String? {
      EventAction(event: .holdStarted, kind: kind, name: name).validationMessage
    }
    #expect(message(" ") == "Use a name of 1 to 200 characters.")
    #expect(message("a\u{7}") == "A name can't contain control characters.")
    #expect(message(".hidden") == "Choose a visible file in the scripts folder.")
    #expect(message("dilated-power") == "dilated-power belongs to closed-lid mode.")
    let action = EventAction(event: .holdStarted, kind: .shortcut, name: "a")
    #expect(
      EventAction.validationMessage(for: [action, action]) == "Two event actions share an ID.")
    #expect(
      EventAction.validationMessage(for: Array(repeating: action, count: 21))
        == "Keep up to 20 event actions.")
  }

  @Test func wakeErrorsKeepTheirTextAndCodes() {
    let errors: [(WakeError, String, String)] = [
      (
        .automationPaused, "automationPaused",
        "Automation is paused. Choose Resume automation in Dilated."
      ),
      (.holdNotFound, "holdNotFound", "That hold has ended or doesn't exist."),
      (.notRenewable, "notRenewable", "Only agent and command holds can be renewed."),
      (
        .lowPowerMode, "lowPowerMode",
        "Low Power Mode is on, so Dilated can't start or extend that. You can change this in Battery and safety."
      ),
      (
        .lowBattery, "lowBattery",
        "The battery is below your limit, so Dilated can't start or extend that."
      ),
      (
        .invalidDuration, "invalidDuration",
        "That duration isn't valid. Use a value such as 90m or 2h."
      ),
      (.notTimed, "notTimed", "An indefinite hold can't be extended."),
      (
        .tooHot, "tooHot",
        "Your Mac is too hot, so Dilated can't start or extend that. The heat limit is in Battery and safety."
      ),
    ]
    for (error, code, text) in errors {
      #expect(error.rawValue == code)
      #expect(error.localizedDescription == text)
    }
  }

  @Test func aBatteryStopNamesTheChargeWithoutDigitGrouping() throws {
    var engine = WakeEngine(batteryFloor: 50)
    try engine.start(source: .manual, label: "Manual")
    engine.updatePower(PowerState(onBattery: true, batteryPercent: 7))
    #expect(engine.attention == "Stopped: battery 7%.")
  }

  @Test func aPowerStopAndARefusalReadDifferently() throws {
    let cases: [(PowerState, WakeError, String)] = [
      (PowerState(lowPowerMode: true), .lowPowerMode, "Stopped: Low Power Mode is on."),
      (
        PowerState(thermal: .serious), .tooHot,
        "Stopped: your Mac is too hot. The heat limit is in Battery and safety."
      ),
      (PowerState(onBattery: true, batteryPercent: 7), .lowBattery, "Stopped: battery 7%."),
    ]
    for (power, refusal, stop) in cases {
      var engine = WakeEngine(batteryFloor: 50)
      engine.heatStop = true
      try engine.start(source: .manual, label: "Manual")
      engine.updatePower(power)
      #expect(engine.holds.isEmpty)
      #expect(engine.attention == stop)
      #expect(refusal.localizedDescription != stop)
      #expect(throws: refusal) { try engine.start(source: .manual, label: "Manual") }
    }
  }

  @Test func closedLidReasonsAndErrorsKeepTheirText() {
    let reasons: [(ClosedLidStopReason, String)] = [
      (.disabled, "Closed-lid mode is off."),
      (
        .disconnected,
        "Closed lid stopped because the app disconnected. Enable it again to continue."
      ),
      (.noClosedLidHolds, "Closed lid stopped because its awake holds ended."),
      (
        .leaseExpired,
        "Closed lid stopped because the app stopped responding. Enable it again to continue."
      ),
      (.invalidClock, "Closed lid stopped because its safety clock couldn't be verified."),
      (
        .lowBattery,
        "Closed lid stopped below the battery limit. Enable it again after charging."
      ),
      (.lowPowerMode, "Closed lid stopped for Low Power Mode."),
      (
        .thermal,
        "Closed lid stopped because the Mac is too hot. Enable it again after it cools."
      ),
      (.requiresAC, "Closed-lid mode is set to require a power adapter."),
      (
        .batteryTimeLimit,
        "Closed lid stopped at the battery time limit. Enable it again to continue."
      ),
      (.telemetryUnavailable, "Closed lid stopped because its safety readings are unavailable."),
    ]
    for (reason, text) in reasons {
      #expect(reason.localizedDescription == text)
      #expect(ClosedLidError.unsafe(reason).localizedDescription == text)
      #expect(ClosedLidStopReason(rawValue: reason.rawValue) == reason)
    }
    let errors: [(any Error, String)] = [
      (
        ClosedLidError.invalidPolicy,
        "Use a battery limit of 10–100% and a battery time limit of 1 minute to 24 hours."
      ),
      (ClosedLidError.alreadyActive, "Closed lid is already in use."),
      (
        ClosedLidError.missingLease,
        "That closed-lid session has ended. Enable closed lid again to continue."
      ),
      (
        ClosedLidError.notLeaseOwner,
        "That closed-lid session belongs to a different app connection."
      ),
      (ClosedLidPowerError.requiresRoot, "Closed-lid permission is required for this operation."),
      (
        ClosedLidPowerError.permissionUnavailable,
        "Closed-lid permission isn't available. Set it up again to continue."
      ),
      (ClosedLidPowerError.commandTimedOut, "The power-setting operation timed out."),
      (
        ClosedLidPowerError.commandFailed(-536_870_212),
        "The power-setting operation failed (-536870212)."
      ),
      (ClosedLidPowerError.readbackMismatch, "macOS didn't confirm the requested power setting."),
      (ClosedLidPowerError.invalidDeadline, "The power operation has an invalid deadline."),
      (
        ClosedLidPowerError.childDidNotExit,
        "The power-setting process didn't exit after termination."
      ),
      (ClosedLidPowerError.sleepFailed(5000), "macOS couldn't start sleep (5000)."),
      (
        ClosedLidSessionError.revertedWhileUnresponsive,
        "Closed lid stopped because Dilated stopped responding. Enable it again to continue."
      ),
      (ClosedLidSessionError.lockTimeout, "Closed-lid state is busy. Try again."),
      (
        ClosedLidSessionError.startTimeUnreadable,
        "Dilated couldn't read its own start time, so it won't disable sleep."
      ),
    ]
    for (error, text) in errors { #expect(error.localizedDescription == text) }
  }

  @Test func administratorOutcomesKeepTheirText() async {
    #expect(
      ClosedLidPermission.outcome(status: 1, stderr: "", timedOut: true)
        == .failed("The administrator prompt timed out."))
    #expect(
      ClosedLidPermission.outcome(status: 1, stderr: " ")
        == .failed("The administrator command failed."))
    let missing = OsascriptAdminRunner(executable: URL(fileURLWithPath: "/nonexistent/dilated"))
    #expect(
      await missing.run(script: "") == .failed("The administrator command couldn't start."))
    let standard = ClosedLidPermission(
      seams: .init(
        stat: { _ in nil }, readFile: { _ in nil }, probe: { false }, isAdmin: { false }),
      runner: missing)
    #expect(
      await standard.install()
        == .failed("Your account isn't an administrator, so the rule can't cover it.", .notAdmin))
  }

  @Test func helperRepliesKeepTheirTextAndCodes() async {
    let power = StuckPower()
    let service = ClosedLidService(
      power: power,
      environment: { .init(powerSource: .ac, thermal: .nominal, lidClosed: false) },
      clock: { 0 }, buildIdentity: "test-helper")
    let owner = UUID()
    let outdated = await service.handle(.init(action: .status, protocolVersion: -1), owner: owner)
    #expect(outdated.code == "protocolMismatch")
    #expect(outdated.message == "Dilated needs a matching update.")
    let early = await service.handle(.init(action: .enable, policy: .init()), owner: owner)
    #expect(early.code == "notReady" && early.message == "The helper isn't ready to enable.")
    await service.start()
    let unpoliced = await service.handle(.init(action: .enable), owner: owner)
    #expect(unpoliced.code == "invalidRequest")
    #expect(unpoliced.message == "A closed-lid safety policy is required.")
    await power.holdResets()
    let first = Task { await service.handle(.init(action: .disable), owner: owner) }
    await power.waitForReset()
    let busy = await service.handle(.init(action: .disable), owner: owner)
    #expect(busy.code == "busy" && busy.message == "The helper is finishing a power operation.")
    await power.releaseReset()
    _ = await first.value
    await power.disableForAnotherApp()
    _ = await service.handle(.init(action: .disable), owner: owner)
    #expect(
      await service.snapshot().message
        == "Another app has turned sleep off, so Dilated left it alone.")
  }

  @Test func triggerMessagesAndStatusesKeepTheirText() {
    var rule = TriggerRule(name: " ", criteria: [.process(name: "make")])
    #expect(rule.validationMessage == "Use a name between 1 and 100 characters.")
    rule.name = "Build"
    rule.criteria = []
    #expect(rule.validationMessage == "Choose at least one condition, up to 12.")
    rule.criteria = [.battery(minimum: 90, maximum: 10)]
    #expect(rule.validationMessage == "Check the condition values.")
    rule.criteria = [.process(name: "make")]
    rule.dwellSeconds = -1
    #expect(rule.validationMessage == "Dwell and grace must be between 0 and 3600 seconds.")

    rule.dwellSeconds = 10
    rule.graceSeconds = 10
    var input = TriggerInputs()
    var evaluator = TriggerEvaluator()
    var engine = WakeEngine()
    func status(uptime: TimeInterval) -> String? {
      evaluator.reconcile(rules: [rule], inputs: input, engine: &engine, uptime: uptime)
      return evaluator.statuses[rule.id]
    }
    #expect(status(uptime: 0) == "Waiting for conditions")
    input.processNames = ["make"]
    #expect(status(uptime: 1) == "Waiting for dwell period")
    #expect(status(uptime: 11) == "Keeping awake")
    input.processNames = []
    #expect(status(uptime: 12) == "Ending after grace period")
    input.processNames = ["make"]
    engine.stopAll()
    engine.resumeAutomation()
    #expect(status(uptime: 13) == "Stopped until conditions change")
    rule.enabled = false
    #expect(status(uptime: 14) == "Off")
    rule.enabled = true
    rule.pausedUntil = .distantFuture
    #expect(status(uptime: 15) == "Paused")
  }

  @Test func triggerStoreErrorsAndTheRestoreQuestionKeepTheirText() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TriggerStore(directory: directory)
    func message(_ body: () throws -> Void) -> String? {
      do { try body() } catch { return error.localizedDescription }
      return nil
    }
    #expect(
      message { _ = try store.restoreLastGood(confirmed: false) }
        == "Restoring triggers needs confirmation.")
    #expect(
      message { _ = try store.restoreLastGood(confirmed: true) }
        == "Triggers load fine; nothing to restore.")
    #expect(
      message { try store.save([TriggerRule(name: "Empty", criteria: [])]) }
        == "Saved triggers contain invalid rules. Saved files were kept.")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(#"{"schemaVersion":99,"rules":[],"legacy":[]}"#.utf8).write(
      to: directory.appendingPathComponent("triggers-v2.json"))
    #expect(
      message { _ = try store.load() }
        == "These triggers need a newer version of Dilated. Saved files were kept.")
    #expect(
      message { _ = try store.restoreLastGood(confirmed: true) }
        == "No readable trigger backup was found. Saved files were kept.")

    let date = Date(timeIntervalSince1970: 0)
    let shown = date.formatted(date: .abbreviated, time: .shortened)
    #expect(
      TriggerStore.Recovery(backupDate: date, ruleCount: 1, currentIsNewerSchema: false)
        .confirmation
        == "Restore 1 automation rule saved \(shown)? "
        + "The unreadable file stays beside it, renamed, and isn't deleted.")
    #expect(
      TriggerStore.Recovery(backupDate: date, ruleCount: 3, currentIsNewerSchema: true)
        .confirmation
        == "Restore 3 automation rules saved \(shown)? "
        + "The newer file stays beside it, renamed, and isn't downgraded or deleted.")
  }

  @Test func historyErrorsKeepTheirText() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = HistoryStore(directory: directory, maximumBytes: 1024)
    let completed = directory.appendingPathComponent("history.jsonl")
    func message() -> String? {
      do { _ = try store.load() } catch { return error.localizedDescription }
      return nil
    }
    try FileManager.default.createDirectory(at: completed, withIntermediateDirectories: false)
    #expect(message() == "Saved history isn't a regular file.")
    try FileManager.default.removeItem(at: completed)
    try Data(repeating: 32, count: 1025).write(to: completed)
    #expect(message() == "Saved history exceeds its size limit.")
    try FileManager.default.removeItem(at: completed)
    try Data("[]".utf8).write(to: directory.appendingPathComponent("history-active.json"))
    // A completed record with no end.
    let record =
      #"{"id":"00000000-0000-0000-0000-000000000001","source":"manual","label":"a","#
      + #""holdID":"00000000-0000-0000-0000-000000000002","startedAt":0,"lastObservedAt":0}"#
    try Data((record + "\n").utf8).write(to: completed)
    #expect(message() == "Saved history contains invalid records.")

    var history = SessionHistory()
    history.markPowerUnreadable(HistoryError("broken"))
    #expect(history.powerIssue == "Couldn't load sleep and wake history: broken")
    let event = PowerHistoryRecord(
      kind: .sleep, at: Date(timeIntervalSince1970: 0), cause: nil, assertionTypes: [])
    #expect(throws: HistoryError.self) { try history.loadPowerEvents([event, event]) }
  }
}

/// A power driver whose reset can be held open, and that can report another app's sleep-disable.
private actor StuckPower: ClosedLidPowerControlling {
  private var held = false
  private var foreign = false
  private var release: CheckedContinuation<Void, Never>?
  private var arrived: CheckedContinuation<Void, Never>?

  func holdResets() { held = true }
  func disableForAnotherApp() { foreign = true }
  func waitForReset() async {
    if release == nil { await withCheckedContinuation { arrived = $0 } }
  }
  func releaseReset() {
    held = false
    release?.resume()
    release = nil
  }
  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    if held {
      await withCheckedContinuation {
        release = $0
        arrived?.resume()
        arrived = nil
      }
    }
    return state
  }
  func readback() -> ClosedLidReadback { state }
  func sleep() {}
  func foreignSleepDisabled() -> Bool { foreign }
  private var state: ClosedLidReadback {
    .init(effectiveDisabled: foreign, storedDisabled: foreign)
  }
}
