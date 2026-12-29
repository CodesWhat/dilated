import AppKit
import Carbon
import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

private final class CommandLog: @unchecked Sendable {
  private let lock = NSLock()
  private var log: [PowerCommand] = []
  var all: [PowerCommand] { lock.withLock { log } }
  func add(_ command: PowerCommand) { lock.withLock { log.append(command) } }
}

private final class CallNames: @unchecked Sendable {
  private let lock = NSLock()
  private var names: [String] = []
  var all: [String] { lock.withLock { names } }
  func add(_ name: String) { lock.withLock { names.append(name) } }
}

/// A Mac with no sudo rule and no script: every command is refused.
private struct MissingPermissionRunner: PowerCommandRunning {
  let log: CommandLog
  func run(_ command: PowerCommand) async throws {
    log.add(command)
    throw ClosedLidPowerError.permissionUnavailable
  }
}

@MainActor private final class NoAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}

/// Records what the quit decision did, with stand-ins for AppKit's reply, terminate and alert.
@MainActor private final class QuitHarness {
  var reasons: [String] = []
  var replies: [Bool] = []
  var terminations = 0
  var stayed = 0
  var quitAnyway = false
  /// The Apple event being handled, or nil for the Quit command.
  var event: NSAppleEventDescriptor?
  private(set) lazy var controller: QuitController = {
    let controller = QuitController(
      confirmQuitAnyway: { [weak self] reason in
        self?.reasons.append(reason)
        return self?.quitAnyway == true
      },
      stayedOpen: { [weak self] in self?.stayed += 1 })
    // The parallel suites can keep the main actor busy past the app's 5 seconds.
    controller.deadline = .seconds(60)
    controller.isSessionEnd = { [weak self] in QuitController.isSessionEnd(self?.event) }
    controller.reply = { [weak self] in self?.replies.append($0) }
    controller.terminate = { [weak self] in self?.terminations += 1 }
    return controller
  }()
}

private func appleEvent(
  _ id: AEEventID = AEEventID(kAEQuitApplication), reason: OSType? = nil, asParameter: Bool = false
) -> NSAppleEventDescriptor {
  let event = NSAppleEventDescriptor(
    eventClass: AEEventClass(kCoreEventClass), eventID: id, targetDescriptor: nil,
    returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
  if let reason {
    let value = NSAppleEventDescriptor(enumCode: reason)
    if asParameter {
      event.setParam(value, forKeyword: AEKeyword(kAEQuitReason))
    } else {
      event.setAttribute(value, forKeyword: AEKeyword(kAEQuitReason))
    }
  }
  return event
}

/// Refuses every request as busy and counts the restores asked for.
@MainActor private final class BusyTransport: HelperTransporting {
  var onDisconnect: (() -> Void)?
  var restores = 0
  func send(_ request: HelperRequest) async throws -> HelperReply {
    if request.action == .disable { restores += 1 }
    throw HelperClientError.busy("busy")
  }
  func invalidate() {}
}

/// The app's own closed-lid wiring over the real stored-value reading, on a preferences domain with
/// nothing in it, as on a Mac where `pmset disablesleep` has never run.
@MainActor private final class FreshMac {
  let directory: URL
  let commands = CommandLog()
  let controller: ClosedLidController
  let model: AppModel
  var alerts = 0
  var sleepRequests = 0
  var clock: TimeInterval = 1000

  init(folders: TestFolders, unreadable: Bool) throws {
    _ = NSApplication.shared
    directory = folders.url("fresh-mac-")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let domain = directory.appendingPathComponent("power").path
    if unreadable {
      try Data("not a plist {{{".utf8).write(to: URL(fileURLWithPath: domain + ".plist"))
    }
    let effective: Bool? = unreadable ? nil : false
    controller = ClosedLidController.configured(
      stateDirectory: directory,
      power: SerialPowerDriver(
        runner: MissingPermissionRunner(log: commands),
        readback: {
          ClosedLidReadback(
            effectiveDisabled: effective,
            storedDisabled: NativeClosedLidPower.storedSleepDisabled(
              domain: domain as CFString, user: kCFPreferencesCurrentUser,
              host: kCFPreferencesAnyHost))
        }),
      launchWatchdog: { _ in },
      environment: { .init(powerSource: .ac, thermal: .nominal, lidClosed: false) })
    final class Box { weak var owner: FreshMac? }
    let box = Box()
    model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: NoAssertions(),
      closedLid: controller, helperMigration: inertMigration(directory),
      closedLidPermission: missingPermissionModel(),
      leavingClock: { box.owner?.clock ?? 0 },
      requestSleep: { box.owner?.sleepRequests += 1 })
    box.owner = self
    model.onSleepRestoreFailed = { [weak self] _ in self?.alerts += 1 }
    model.onClosedLidBatteryWarning = { [weak self] in
      self?.alerts += 1
      return false
    }
    model.onBatteryOverrideNeeded = { [weak self] _ in self?.alerts += 1 }
  }

  /// Launch, then wait for the service to have finished its first pass.
  func launch() async throws {
    model.begin()
    try await controller.refresh()
    try await Task.sleep(for: .milliseconds(100))
  }
}

@MainActor struct FreshMacAppModelTests {
  private let folders = TestFolders()

  @Test(arguments: [false, true])
  func aMacThatNeverStoredTheSettingCanStopSleepAndQuit(unreadable: Bool) async throws {
    let mac = try FreshMac(folders: folders, unreadable: unreadable)
    let model = mac.model
    defer { model.shutdown() }
    try await mac.launch()
    #expect(mac.commands.all.isEmpty)
    #expect(mac.alerts == 0)
    #expect(model.updateActivity == .idle)
    #expect(!model.closedLid.restorationPending && !model.quitNeedsRestore)
    let state = try #require(model.closedLid.state)
    #expect(state.phase == .off && state.message == nil)
    // Readable, closed-lid can be enabled. Unreadable, it can't, and that blocks nothing else.
    #expect(state.ready == !unreadable)

    model.start(duration: 120)
    #expect(await model.control(.init(action: .stopAll)).ok)
    // Stop pauses automation, which control starts respect.
    model.resumeAutomation()
    #expect(await model.control(.init(action: .toggle)).ok)
    #expect(await model.control(.init(action: .toggle)).ok)
    model.resumeAutomation()
    let started = await model.control(.init(action: .start))
    let id = try #require(started.id)
    #expect(await model.control(.init(action: .release, id: id)).ok)

    try model.leaveWhenIdle()
    model.tick()
    mac.clock += 5
    model.tick()
    await waitUntil { await MainActor.run { mac.sleepRequests == 1 } }
    #expect(!model.engine.leavingPending && model.message == nil)

    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateNow)
    #expect(model.isStopped)
    #expect(quit.reasons.isEmpty && quit.terminations == 0)
    #expect(mac.commands.all.isEmpty)
    #expect(mac.alerts == 0)
  }

  @Test func aFailedSleepIsReportedAndDoesNotHoldUpTheNextQuit() async throws {
    let mac = try FreshMac(folders: folders, unreadable: true)
    defer { mac.model.shutdown() }
    try await mac.launch()
    await mac.model.sleepNow()
    #expect(mac.model.message != nil)
    #expect(!mac.model.quitNeedsRestore)
    #expect(QuitHarness().controller.shouldTerminate(mac.model) == .terminateNow)
    #expect(mac.commands.all.isEmpty)
  }

  @Test(arguments: [false, true])
  func theAsyncQuitAndUpdatePreparationsSucceedToo(update: Bool) async throws {
    let mac = try FreshMac(folders: folders, unreadable: false)
    defer { mac.model.shutdown() }
    try await mac.launch()
    #expect(
      update
        ? await mac.model.prepareToUpdate(deadline: .seconds(60))
        : await mac.model.prepareToQuit(deadline: .seconds(60)))
    #expect(mac.commands.all.isEmpty)
  }

  /// What the UI smoke run's fresh-Mac mode launches.
  @Test func theSmokeRunsFreshMacQuitsWithoutARestore() async throws {
    _ = NSApplication.shared
    let calls = CallNames()
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: folders.url("smoke-fresh-")), power: { .init() },
      assertions: NoAssertions(), onSystemCall: { calls.add($0) },
      closedLidEnvironment: { .init(powerSource: .ac, thermal: .nominal, lidClosed: false) },
      freshMac: true)
    defer { model.shutdown() }
    model.begin()
    try await model.closedLid.refresh()
    #expect(model.closedLid.state?.ready == true)
    #expect(QuitHarness().controller.shouldTerminate(model) == .terminateNow)
    #expect(!calls.all.contains("restore.run"))
  }

  @Test func packagePreparationSucceeds() async throws {
    let mac = try FreshMac(folders: folders, unreadable: false)
    defer { mac.model.shutdown() }
    try await mac.launch()
    #expect(
      await mac.model.prepareForPackage(.update, app: mac.directory.appendingPathComponent("A.app"))
    )
    #expect(mac.commands.all.isEmpty)
  }
}

private enum RelaunchRefusal: CaseIterable { case atOnce, afterARestore, atLogout }

@MainActor struct QuitAppModelTests {
  private let folders = TestFolders()

  private func fixture(
    runner: FakeSudoRunner, staleMarker: Bool = false,
    tickInterval: Duration = .milliseconds(5), lockTimeout: Duration = .seconds(5)
  ) -> (GuardedFixture, AppModel, ClosedLidMarkerStore) {
    _ = NSApplication.shared
    let fixture = GuardedFixture(
      folders: folders, runner: runner, tickInterval: tickInterval,
      backoff: RetryBackoff(initial: .milliseconds(5), cap: .milliseconds(20)),
      staleMarker: staleMarker, lockTimeout: lockTimeout)
    let model = AppModel(
      endpoint: .init(stateDirectory: fixture.directory), power: { .init() },
      assertions: NoAssertions(), closedLid: fixture.controller,
      closedLidPermission: readyPermissionModel())
    return (fixture, model, ClosedLidMarkerStore(directory: fixture.directory))
  }

  private func restored(_ controller: ClosedLidController) async {
    await waitUntil { await MainActor.run { !controller.restorationPending } }
  }

  @Test func anOwnedSessionIsRestoredThenTerminatesAgain() async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    try await fixture.controller.enable(policy: .init())
    #expect(model.quitNeedsRestore)
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await MainActor.run { quit.terminations == 1 } }
    #expect(model.isStopped && !store.exists && quit.reasons.isEmpty)
    #expect(await runner.readback().confirmedDisabled)
    #expect(quit.controller.shouldTerminate(model) == .terminateNow)
  }

  @Test func aFailedOwnedRestoreOffersTheChoiceAndKeepingItOpenBlocksUpdates() async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    var liveAlerts = 0
    model.onSleepRestoreFailed = { _ in liveAlerts += 1 }
    try await fixture.controller.enable(policy: .init())
    await runner.deny()
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await MainActor.run { quit.stayed == 1 } }
    #expect(quit.reasons.count == 1 && quit.terminations == 0)
    #expect(!model.isStopped && store.exists)
    #expect(model.updateActivity == .recovering)
    #expect(await model.prepareToUpdate(deadline: .seconds(60)) == false)
    #expect(await model.prepareForPackage(.uninstall) == false)
    // The quit alert said it, so the live-revert alert doesn't repeat it.
    try await Task.sleep(for: .milliseconds(100))
    #expect(liveAlerts == 0)
    await runner.allow()
    await restored(fixture.controller)
    #expect(!store.exists)
    #expect(quit.controller.shouldTerminate(model) == .terminateNow)
  }

  @Test func quitAnywayEndsTheAppAndKeepsTheMarker() async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    try await fixture.controller.enable(policy: .init())
    await runner.deny()
    let quit = QuitHarness()
    quit.quitAnyway = true
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await MainActor.run { quit.terminations == 1 } }
    #expect(model.isStopped && quit.stayed == 0)
    try await Task.sleep(for: .milliseconds(100))
    #expect(store.exists)
    #expect(quit.controller.shouldTerminate(model) == .terminateNow)
  }

  @Test func aSecondQuitDuringAPendingRestoreExitsAtOnceAndKeepsTheMarker() async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    try await fixture.controller.enable(policy: .init())
    await runner.holdNextRestore()
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await runner.holding }
    #expect(quit.controller.shouldTerminate(model) == .terminateNow)
    #expect(store.exists)
    await runner.release()
    await waitUntil { await MainActor.run { quit.terminations == 1 } }
  }

  @Test func aHangingRestoreReachesTheDeadlineAndLeavesTheModelUsable() async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    try await fixture.controller.enable(policy: .init())
    await runner.holdNextRestore()
    // The deadline the restore sets for itself. Elapsed time would also count a busy Mac's stalls.
    var ends: [ContinuousClock.Instant] = []
    model.sleepUntilRestoreDeadline = {
      ends.append($0)
      try await Task.sleep(until: $0, clock: .continuous)
    }
    let began = ContinuousClock.now
    #expect(await model.prepareToQuit(deadline: .milliseconds(300)) == false)
    try #require(ends.count == 1)
    #expect(began.duration(to: ends[0]) < .seconds(4))
    #expect(model.quitFailure == HelperClientError.timedOut.errorDescription)
    #expect(store.exists)
    // Not stuck preparing to quit.
    model.start(duration: 60)
    #expect(model.engine.holds.count == 1)
    await runner.release()
    await waitUntil { !store.exists }
  }

  @Test func aBusyServiceIsAskedAgainUntilItAnswers() async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    try await fixture.controller.enable(policy: .init())
    await runner.deny()
    await #expect(throws: (any Error).self) { try await fixture.controller.disable() }
    // The service's own retry is now mid-command.
    await runner.holdNextRestore()
    await runner.allow()
    await waitUntil { await runner.holding }
    let quitting = Task { await model.prepareToQuit(deadline: .seconds(60)) }
    await waitUntil {
      await MainActor.run {
        fixture.controller.lastError == "The helper is finishing a power operation."
      }
    }
    #expect(!model.isStopped)
    await runner.release()
    #expect(await quitting.value)
    #expect(!store.exists)
  }

  /// Sleep now during an enable leaves the last normal reading behind while sudo is still turning
  /// sleep off. A quit waits for the restore that follows, and the sleep still happens.
  @Test(.timeLimit(.minutes(1)))
  func aQuitDuringSleepNowAndAnEnableWaitsForTheRestore() async throws {
    let runner = FakeSudoRunner()
    // The restore waits on the marker lock for as long as the enable is held.
    let (fixture, model, store) = fixture(runner: runner, lockTimeout: .seconds(600))
    defer { model.shutdown() }
    let controller = fixture.controller
    await runner.holdNextEnable()
    let enabling = Task { try? await controller.enable(policy: .init()) }
    await waitUntil { await runner.holding }
    let sleeping = Task { await model.sleepNow() }
    // Sleep now has dropped the pending enable and gone to the service.
    #expect(try await stallTolerantWait { !controller.pendingEnable })
    var quit: Bool?
    let quitting = Task { quit = await model.prepareToQuit(deadline: .seconds(600)) }
    // Either the service has said it's busy, or the quit has already gone through.
    #expect(try await stallTolerantWait { controller.state?.phase == .disabling || quit != nil })
    #expect(quit == nil)
    #expect(store.exists)
    await runner.release()
    await quitting.value
    #expect(quit == true)
    #expect(!store.exists)
    #expect(await runner.readback().confirmedDisabled)
    await sleeping.value
    await enabling.value
    #expect(await runner.calls == [.setSleepDisabled(true), .setSleepDisabled(false), .sleep])
  }

  /// A leftover marker with a sudo rule that no longer works. Sleep now's restore is still out when
  /// the quit asks, and its failed answer is dropped, so the quit has to read the service again. It
  /// goes through only when sleep reads normal.
  @Test(.timeLimit(.minutes(1)), arguments: [false, true])
  func aQuitDuringARefusedSleepNowReadsTheServiceAgain(sleepOff: Bool) async throws {
    let runner = FakeSudoRunner()
    await runner.setValue(.init(effectiveDisabled: sleepOff, storedDisabled: sleepOff))
    await runner.deny()
    // No retries of the service's own, so the only commands are the ones asked for.
    let (fixture, model, store) = fixture(
      runner: runner, staleMarker: true, tickInterval: .seconds(600))
    defer { model.shutdown() }
    let controller = fixture.controller
    try await controller.refresh()
    #expect(controller.state?.phase == .failed)
    await runner.holdNextRestore(evenIfRefused: true)
    let sleeping = Task { await model.sleepNow() }
    await waitUntil { await runner.holding }
    var quit: Bool?
    let quitting = Task { quit = await model.prepareToQuit(deadline: .seconds(600)) }
    #expect(try await stallTolerantWait { controller.state?.phase == .disabling || quit != nil })
    #expect(quit == nil)
    await runner.release()
    await quitting.value
    await sleeping.value
    #expect(quit == !sleepOff)
    #expect(store.exists)
    // The startup restore and Sleep now's, then the quit's own only while sleep is still off.
    #expect(await runner.disableAttempts == (sleepOff ? 3 : 2))
  }

  @Test(arguments: [false, true])
  func aLogoutRepliesAfterTheRestoreWithoutAnAlert(hangs: Bool) async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    try await fixture.controller.enable(policy: .init())
    if hangs { await runner.holdNextRestore() } else { await runner.deny() }
    let quit = QuitHarness()
    quit.event = appleEvent(reason: OSType(kAEReallyLogOut))
    quit.controller.deadline = .milliseconds(300)
    #expect(quit.controller.shouldTerminate(model) == .terminateLater)
    await waitUntil { await MainActor.run { quit.replies == [true] } }
    #expect(quit.reasons.isEmpty && quit.terminations == 0)
    #expect(store.exists)
    await runner.release()
  }

  @Test(arguments: [false, true])
  func aMarkerOnDiskIsSeenBeforeTheServiceHasReported(corrupt: Bool) async throws {
    _ = NSApplication.shared
    let directory = folders.url("lid-early-")
    let store = ClosedLidMarkerStore(directory: directory)
    try store.write(
      ClosedLidSessionMarker(
        pid: 999_999, processStartMicros: 1_000, generation: UUID(),
        enabledAt: Date(timeIntervalSince1970: 1)))
    if corrupt { try Data("{".utf8).write(to: store.file) }
    let runner = FakeSudoRunner()
    await runner.setValue(.init(effectiveDisabled: true, storedDisabled: true))
    let controller = ClosedLidController.configured(
      stateDirectory: directory,
      power: SerialPowerDriver(runner: runner, readback: { await runner.readback() }),
      launchWatchdog: { _ in })
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: NoAssertions(),
      closedLid: controller, closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    #expect(controller.state == nil && model.quitNeedsRestore)
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await MainActor.run { quit.terminations == 1 } }
    #expect(!store.exists)
    #expect(await runner.readback().confirmedDisabled)
  }

  @Test func aForeignDisableDoesNotHoldUpAQuit() async throws {
    let runner = FakeSudoRunner()
    await runner.setValue(.init(effectiveDisabled: true, storedDisabled: true))
    let (fixture, model, _) = fixture(runner: runner)
    defer { model.shutdown() }
    await waitUntil {
      await MainActor.run { fixture.controller.state?.foreignSleepDisabled == true }
    }
    #expect(QuitHarness().controller.shouldTerminate(model) == .terminateNow)
    #expect(await runner.calls.isEmpty)
  }

  @Test(arguments: [false, true])
  func theUpdateRelaunchStillNeedsClosedLidOffAndNeverWaitsToAllowIt(owned: Bool) async throws {
    _ = NSApplication.shared
    let runner = FakeSudoRunner()
    let fixture = GuardedFixture(folders: folders, runner: runner, tickInterval: .milliseconds(5))
    let updater = AppUpdater(driver: nil, activity: { .idle })
    let model = AppModel(
      endpoint: .init(stateDirectory: fixture.directory), power: { .init() },
      assertions: NoAssertions(), closedLid: fixture.controller,
      closedLidPermission: readyPermissionModel(), updater: updater)
    defer { model.shutdown() }
    if owned { try await fixture.controller.enable(policy: .init()) }
    updater.updateWillRelaunch()
    let quit = QuitHarness()
    #expect(
      quit.controller.shouldTerminate(model) == (owned ? .terminateCancel : .terminateNow))
    #expect(model.isStopped == !owned)
    #expect(quit.stayed == (owned ? 1 : 0) && quit.reasons.isEmpty)
  }

  @Test(arguments: [false, true])
  func aLogoutDuringAnUpdateRelaunchRepliesWithWhetherItIsSafe(restoreFails: Bool) async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, _) = fixture(runner: runner)
    defer { model.shutdown() }
    if restoreFails {
      try await fixture.controller.enable(policy: .init())
      await runner.deny()
    }
    model.updater.updateWillRelaunch()
    let quit = QuitHarness()
    quit.event = appleEvent(reason: OSType(kAERestart))
    #expect(quit.controller.shouldTerminate(model) == .terminateLater)
    await waitUntil { await MainActor.run { !quit.replies.isEmpty } }
    #expect(quit.replies == [!restoreFails])
    #expect(quit.stayed == (restoreFails ? 1 : 0))
    #expect(model.isStopped == !restoreFails)
    #expect(quit.terminations == 0)
    await runner.allow()
  }

  @Test(arguments: [false, true])
  func anUpdateRelaunchWithALeftoverMarkerRestoresFirst(restoreFails: Bool) async throws {
    _ = NSApplication.shared
    let runner = FakeSudoRunner()
    await runner.setValue(.init(effectiveDisabled: true, storedDisabled: true))
    if restoreFails { await runner.deny() }
    let directory = folders.url("lid-update-")
    let store = ClosedLidMarkerStore(directory: directory)
    try store.write(
      ClosedLidSessionMarker(
        pid: 999_999, processStartMicros: 1_000, generation: UUID(),
        enabledAt: Date(timeIntervalSince1970: 1)))
    let controller = ClosedLidController.configured(
      stateDirectory: directory,
      power: SerialPowerDriver(runner: runner, readback: { await runner.readback() }),
      launchWatchdog: { _ in })
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: NoAssertions(),
      closedLid: controller, closedLidPermission: readyPermissionModel(),
      updater: AppUpdater(driver: nil, activity: { .idle }))
    defer { model.shutdown() }
    model.updater.updateWillRelaunch()
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    #expect(!model.isStopped)
    await waitUntil { await MainActor.run { quit.terminations == 1 || quit.stayed == 1 } }
    #expect(quit.terminations == (restoreFails ? 0 : 1))
    #expect(quit.stayed == (restoreFails ? 1 : 0))
    #expect(store.exists == restoreFails)
    #expect(model.isStopped == !restoreFails)
    await runner.allow()
  }

  @Test(arguments: RelaunchRefusal.allCases)
  private func aRefusedUpdateRelaunchGoesBackToWorking(_ refusal: RelaunchRefusal) async throws {
    let runner = FakeSudoRunner()
    // Set up before the model exists, so its service can't recover the marker first.
    if refusal == .afterARestore {
      await runner.setValue(.init(effectiveDisabled: true, storedDisabled: true))
      await runner.deny()
    }
    let (fixture, model, _) = fixture(runner: runner, staleMarker: refusal == .afterARestore)
    defer { model.shutdown() }
    if refusal != .afterARestore { try await fixture.controller.enable(policy: .init()) }
    if refusal == .atLogout { await runner.deny() }
    model.updater.updateWillRelaunch()
    let quit = QuitHarness()
    if refusal == .atLogout { quit.event = appleEvent(reason: OSType(kAERestart)) }
    #expect(
      quit.controller.shouldTerminate(model)
        == (refusal == .atLogout ? .terminateLater : .terminateCancel))
    await waitUntil { await MainActor.run { quit.stayed == 1 } }
    #expect(!model.isStopped)
    #expect(!model.updater.blocksNewWork)
    model.start(duration: 120)
    #expect(model.engine.holds.count == 1)
    try model.saveTrigger(.init(name: "AC", criteria: [.power(onBattery: false)]))
    model.reconcileTriggers(.init())
    #expect(model.engine.holds.map(\.label).contains("AC"))
    await runner.allow()
  }

  @Test func aLaterQuitInstallsTheStagedUpdateAndKeepsTimers() throws {
    let (fixture, model, _) = fixture(runner: FakeSudoRunner())
    defer { model.shutdown() }
    // The relaunch is refused because the timers can't be saved for it.
    let file = StateStore(directory: fixture.directory).file
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
    model.updater.updateWillRelaunch()
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    #expect(quit.stayed == 1)
    try FileManager.default.removeItem(at: file)
    model.start(duration: 600)
    try #require(model.engine.holds.count == 1)
    #expect(quit.controller.shouldTerminate(model) == .terminateNow)
    #expect(model.isStopped)
    #expect(model.history.records.map(\.endReason) == [.update])
    #expect(try StateStore(directory: fixture.directory).load().holds.count == 1)
  }

  @Test func aStagedUpdateLeavesAQuitWithClosedLidOnToRestoreSleep() async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    try await fixture.controller.enable(policy: .init())
    model.updater.updateWillRelaunch()
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    try #require(quit.stayed == 1)
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await MainActor.run { quit.terminations == 1 || quit.stayed == 2 } }
    #expect(quit.terminations == 1 && quit.stayed == 1)
    #expect(model.isStopped && !store.exists)
    #expect(await runner.readback().effectiveDisabled == false)
  }

  /// A marker is a restore still owed, even before the service has said anything about it.
  @Test func aStagedUpdateLeavesAQuitWithAMarkerToTheQuitThatCanBeForced() async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    let file = StateStore(directory: fixture.directory).file
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
    model.updater.updateWillRelaunch()
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    try #require(quit.stayed == 1)
    try FileManager.default.removeItem(at: file)
    await runner.setValue(.init(effectiveDisabled: true, storedDisabled: true))
    await runner.deny()
    try store.write(
      ClosedLidSessionMarker(
        pid: 999_999, processStartMicros: 1_000, generation: UUID(),
        enabledAt: Date(timeIntervalSince1970: 1)))
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await MainActor.run { quit.stayed == 2 } }
    #expect(quit.reasons.count == 1)
    await runner.allow()
  }

  @Test(arguments: [false, true])
  func onlyAQuitWithASessionEndReasonOrFromLoginwindowEndsTheSession(asParameter: Bool) {
    for reason in [
      kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog,
      kAEShutDown,
    ] {
      let event = appleEvent(reason: OSType(reason), asParameter: asParameter)
      #expect(QuitController.isSessionEnd(event))
    }
    #expect(!QuitController.isSessionEnd(appleEvent()))
    #expect(
      !QuitController.isSessionEnd(
        appleEvent(reason: OSType(kAEQuitAll), asParameter: asParameter)))
    #expect(
      !QuitController.isSessionEnd(
        appleEvent(AEEventID(kAEOpenApplication), reason: OSType(kAELogOut))))
    #expect(!QuitController.isSessionEnd(nil))
    #expect(QuitController.isSessionEnd(appleEvent()) { _ in "com.apple.loginwindow" })
    #expect(!QuitController.isSessionEnd(appleEvent()) { _ in "com.apple.dock" })
  }

  @Test(arguments: [false, true])
  func aQuitAppleEventWithoutAReasonIsHandledLikeTheQuitCommand(restoreFails: Bool) async throws {
    let runner = FakeSudoRunner()
    let (fixture, model, store) = fixture(runner: runner)
    defer { model.shutdown() }
    try await fixture.controller.enable(policy: .init())
    if restoreFails { await runner.deny() }
    let quit = QuitHarness()
    quit.event = appleEvent()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await MainActor.run { quit.terminations == 1 || quit.stayed == 1 } }
    #expect(quit.replies.isEmpty)
    #expect(quit.reasons.count == (restoreFails ? 1 : 0))
    #expect(quit.stayed == (restoreFails ? 1 : 0))
    #expect(quit.terminations == (restoreFails ? 0 : 1))
    #expect(model.isStopped == !restoreFails)
    #expect(store.exists == restoreFails)
    await runner.allow()
  }

  @Test func aSecondQuitDoesNotSkipAnUpdateBeingPreparedUnlessTheSessionEnds() async throws {
    _ = NSApplication.shared
    let runner = FakeSudoRunner()
    await runner.setValue(.init(effectiveDisabled: true, storedDisabled: true))
    await runner.holdNextRestore()
    let directory = folders.url("lid-update-twice-")
    try ClosedLidMarkerStore(directory: directory).write(
      ClosedLidSessionMarker(
        pid: 999_999, processStartMicros: 1_000, generation: UUID(),
        enabledAt: Date(timeIntervalSince1970: 1)))
    let controller = ClosedLidController.configured(
      stateDirectory: directory,
      power: SerialPowerDriver(runner: runner, readback: { await runner.readback() }),
      launchWatchdog: { _ in })
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: NoAssertions(),
      closedLid: controller, closedLidPermission: readyPermissionModel(),
      updater: AppUpdater(driver: nil, activity: { .idle }))
    defer { model.shutdown() }
    model.updater.updateWillRelaunch()
    let quit = QuitHarness()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    await waitUntil { await runner.holding }
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    quit.event = appleEvent()
    #expect(quit.controller.shouldTerminate(model) == .terminateCancel)
    quit.event = appleEvent(reason: OSType(kAEShutDown))
    #expect(quit.controller.shouldTerminate(model) == .terminateNow)
    #expect(!model.isStopped && quit.terminations == 0)
    await runner.release()
    await waitUntil { await MainActor.run { quit.terminations == 1 } }
    #expect(model.isStopped && quit.stayed == 0)
  }

  @Test func noNewRestoreAttemptStartsOnceTheDeadlineHasPassed() async throws {
    _ = NSApplication.shared
    let directory = folders.url("lid-busy-")
    try ClosedLidMarkerStore(directory: directory).write(
      ClosedLidSessionMarker(
        pid: 999_999, processStartMicros: 1_000, generation: UUID(),
        enabledAt: Date(timeIntervalSince1970: 1)))
    let transport = BusyTransport()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: NoAssertions(),
      closedLid: ClosedLidController(transport: transport),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    #expect(await model.prepareToQuit(deadline: .milliseconds(50)) == false)
    // Past the busy retry's own pause.
    try await Task.sleep(for: .milliseconds(300))
    #expect(transport.restores == 1)
  }

  @Test func theQuitCommandWorksUnderAModalAlert() throws {
    _ = NSApplication.shared
    let model = AppModel(
      endpoint: .init(stateDirectory: folders.url("quit-menu-")), power: { .init() },
      assertions: NoAssertions(), closedLid: inertClosedLid())
    defer { model.shutdown() }
    let menu = AwakeMenu.make(model: model, openSettings: {})
    func worksWhenModal(_ title: String) throws -> Bool? {
      let item = try #require(menu.items.first { $0.title == title })
      return (item.target as? NSObject)?.value(forKey: "worksWhenModal") as? Bool
    }
    #expect(try worksWhenModal("Quit Dilated") == true)
    #expect(try worksWhenModal("Settings…") == false)
  }

  @Test func theShortcutRecorderLeavesPlainCommandQAlone() {
    #expect(ShortcutsSettings.isQuitKey(characters: "q", modifiers: .command))
    #expect(ShortcutsSettings.isQuitKey(characters: "Q", modifiers: [.command, .capsLock]))
    #expect(!ShortcutsSettings.isQuitKey(characters: "q", modifiers: [.command, .shift]))
    #expect(!ShortcutsSettings.isQuitKey(characters: "q", modifiers: [.command, .control]))
    #expect(!ShortcutsSettings.isQuitKey(characters: "w", modifiers: .command))
  }
}
