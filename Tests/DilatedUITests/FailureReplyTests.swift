import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// What Dilated does and says when a hold or closed lid fails.
@MainActor struct FailureReplyTests {
  private func scratch() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }

  private func makeModel(
    _ directory: URL, lid: FailingLid, assertions: RecordingAssertions,
    permission: ClosedLidPermissionModel? = nil,
    power: @escaping () -> PowerState = { .init() }
  ) -> AppModel {
    AppModel(
      endpoint: .init(stateDirectory: directory), power: power, assertions: assertions,
      closedLid: lid.controller(), helperMigration: inertMigration(directory),
      closedLidPermission: permission ?? readyPermissionModel())
  }

  private func savedHolds(_ directory: URL) throws -> [Hold] {
    try StateStore(directory: directory).load().holds
  }

  private func blockStateFile(_ directory: URL) throws {
    let file = StateStore(directory: directory).file
    if FileManager.default.fileExists(atPath: file.path) {
      try FileManager.default.removeItem(at: file)
    }
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: true)
  }

  // MARK: Control requests

  @Test(arguments: [ControlAction.start, .lease, .runner])
  func aRefusedClosedLidStartLeavesNoHold(action: ControlAction) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lid = await FailingLid()
    let assertions = RecordingAssertions()
    let model = makeModel(directory, lid: lid, assertions: assertions)
    defer { model.shutdown() }
    lid.transport.refused = [.enable]

    let response = await model.control(.init(action: action, duration: 60, closedLid: true))

    #expect(lid.transport.actions.contains(.enable))
    #expect(!response.ok)
    #expect(response.id == nil)
    #expect(response.code == "helperFailure")
    #expect(response.message == ScriptedTransport.refusal)
    #expect(response.snapshot?.holds.isEmpty == true)
    #expect(model.engine.holds.isEmpty)
    #expect(try savedHolds(directory).isEmpty)
    #expect(assertions.held.isEmpty)
    #expect(!model.engine.desiredState.closedLid)
    #expect(!model.closedLid.hasLease && !model.closedLid.pendingEnable && !model.closedLid.busy)
    #expect(await lid.power.disabled == false)
  }

  @Test(arguments: [ControlAction.stopAll, .release, .toggle])
  func aStopThatCannotTurnSleepBackOnStillEndsTheHold(action: ControlAction) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lid = await FailingLid()
    let assertions = RecordingAssertions()
    let model = makeModel(directory, lid: lid, assertions: assertions)
    defer { model.shutdown() }
    let started = await model.control(.init(action: .lease, duration: 60, closedLid: true))
    #expect(started.ok)
    let id = try #require(started.id)
    #expect(model.closedLid.active && assertions.held == [id])
    await lid.power.denyReset()

    let response = await model.control(.init(action: action, id: action == .release ? id : nil))

    #expect(!response.ok)
    #expect(response.code == "helperFailure")
    #expect(response.message?.isEmpty == false)
    #expect(response.message == model.closedLid.lastError)
    #expect(response.snapshot?.holds.isEmpty == true)
    #expect(model.engine.holds.isEmpty)
    #expect(try savedHolds(directory).isEmpty)
    #expect(assertions.held.isEmpty)
    #expect(!model.engine.desiredState.closedLid)
    #expect(!model.closedLid.hasLease)
    // Sleep is still off, and still ours to restore.
    #expect(await lid.power.disabled)
    #expect(model.closedLid.restorationPending)
  }

  // MARK: Closed-lid permission

  @Test func aFailedPermissionInstallSaysWhy() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lid = await FailingLid()
    let world = RuleWorld(installed: false)
    world.outcome = .failed("visudo said no")
    let model = makeModel(
      directory, lid: lid, assertions: RecordingAssertions(), permission: world.model())
    defer { model.shutdown() }
    model.start(duration: 120)
    let holds = model.engine.holds

    let response = await model.control(.init(action: .lidPermissionInstall))

    #expect(world.scripts == 1)
    #expect(!response.ok)
    #expect(response.code == "permissionFailure")
    #expect(response.message == "visudo said no")
    #expect(response.lidPermission == "notInstalled")
    #expect(model.message == "visudo said no")
    #expect(model.engine.holds == holds)
    #expect(!lid.transport.actions.contains(.enable))
  }

  @Test func aCancelledPermissionRemovalKeepsThePermission() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lid = await FailingLid()
    let world = RuleWorld(installed: true)
    world.outcome = .cancelled
    let model = makeModel(
      directory, lid: lid, assertions: RecordingAssertions(), permission: world.model())
    defer { model.shutdown() }
    model.start(duration: 120)
    let holds = model.engine.holds

    let response = await model.control(.init(action: .lidPermissionRemove))

    #expect(world.scripts == 1)
    #expect(response.ok)
    #expect(response.code == "cancelled")
    #expect(response.message == "Cancelled. Nothing changed.")
    #expect(response.lidPermission == "ready")
    #expect(model.message == nil)
    #expect(model.engine.holds == holds)
  }

  @Test func aCancelledRemovalSaysClosedLidWentOff() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lid = await FailingLid()
    let world = RuleWorld(installed: true)
    world.outcome = .cancelled
    let permission = world.model()
    await permission.refresh()
    let model = makeModel(
      directory, lid: lid, assertions: RecordingAssertions(), permission: permission)
    defer { model.shutdown() }
    model.start(duration: 120)
    let id = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: id, enabled: true)

    let response = await model.control(.init(action: .lidPermissionRemove))

    #expect(response.ok && response.code == "cancelled")
    #expect(response.message == "Closed lid is off, but its permission wasn't removed.")
    #expect(model.message == response.message)
    #expect(response.lidPermission == "ready")
    #expect(model.engine.holds.map(\.id) == [id])
    #expect(!model.engine.desiredState.closedLid && !model.closedLid.hasLease)
    #expect(await lid.power.disabled == false)
  }

  /// Settings shows the permission's own error first too, so an old one must not outlive its attempt.
  @Test func aFailedRemovalDoesNotReportAnOlderError() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lid = await FailingLid()
    let world = RuleWorld(installed: true)
    world.outcome = .failed("visudo said no")
    let permission = world.model()
    let model = makeModel(
      directory, lid: lid, assertions: RecordingAssertions(), permission: permission)
    defer { model.shutdown() }
    let installed = await model.control(.init(action: .lidPermissionInstall))
    try #require(installed.message == "visudo said no" && permission.lastError != nil)
    model.start(duration: 120)
    let id = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: id, enabled: true)
    await lid.power.denyReset()

    let response = await model.control(.init(action: .lidPermissionRemove))

    #expect(!response.ok && response.code == "permissionFailure")
    #expect(model.closedLid.lastError != nil)
    #expect(response.message == model.closedLid.lastError)
    #expect(permission.lastError == nil)
  }

  @Test(arguments: [false, true])
  func aRemovalThatCannotTurnClosedLidOffKeepsThePermission(overControl: Bool) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lid = await FailingLid()
    let world = RuleWorld(installed: true)
    let permission = world.model()
    await permission.refresh()
    let assertions = RecordingAssertions()
    let model = makeModel(directory, lid: lid, assertions: assertions, permission: permission)
    defer { model.shutdown() }
    model.start(duration: 120)
    let id = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: id, enabled: true)
    await lid.power.denyReset()

    if overControl {
      let response = await model.control(.init(action: .lidPermissionRemove))
      #expect(!response.ok)
      #expect(response.code == "permissionFailure")
      #expect(response.message == model.closedLid.lastError)
      #expect(response.lidPermission == "ready")
    } else {
      #expect(await model.removeClosedLidPermission() == .failed)
    }

    #expect(model.closedLid.lastError != nil)
    #expect(model.message == model.closedLid.lastError)
    #expect(world.scripts == 0)
    #expect(permission.state == .ready)
    #expect(model.engine.holds.map(\.id) == [id])
    #expect(!model.engine.desiredState.closedLid)
    #expect(assertions.held == [id])
    #expect(await lid.power.disabled)
    #expect(model.closedLid.restorationPending)
  }

  // MARK: Download holds

  @Test func aDownloadIsRefusedWhileNewWorkIsNotAllowed() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let assertions = RecordingAssertions()
    let model = makeModel(directory, lid: await FailingLid(), assertions: assertions)
    defer { model.shutdown() }
    model.updater.updateWillRelaunch()
    let downloads = DownloadProbe()

    #expect {
      try model.startDownload(downloads.target, quietSeconds: 30, makeMonitor: downloads.monitor)
    } throws: {
      $0.localizedDescription == "Dilated is finishing an update or quitting."
    }

    #expect(downloads.made == 0)
    #expect(model.engine.holds.isEmpty)
    #expect(assertions.held.isEmpty)
  }

  @Test func aDownloadThatCannotBeWatchedLeavesNothingBehind() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let assertions = RecordingAssertions()
    let model = makeModel(directory, lid: await FailingLid(), assertions: assertions)
    defer { model.shutdown() }
    let downloads = DownloadProbe()
    downloads.watchable = false

    #expect {
      try model.startDownload(downloads.target, quietSeconds: 30, makeMonitor: downloads.monitor)
    } throws: {
      $0.localizedDescription
        == "Couldn't watch this download. Choose a local file or folder you can read."
    }

    #expect(downloads.subscriptions == 1)
    #expect(downloads.lastMonitor == nil)
    #expect(model.engine.holds.isEmpty)
    #expect(try savedHolds(directory).isEmpty)
    #expect(assertions.held.isEmpty)
  }

  @Test func aDownloadThatCannotBeSavedIsNeverWatched() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let assertions = RecordingAssertions()
    let model = makeModel(directory, lid: await FailingLid(), assertions: assertions)
    defer { model.shutdown() }
    try blockStateFile(directory)
    let downloads = DownloadProbe()

    #expect {
      try model.startDownload(downloads.target, quietSeconds: 30, makeMonitor: downloads.monitor)
    } throws: {
      $0.localizedDescription.hasPrefix("Couldn't save awake state: ")
    }

    #expect(downloads.made == 1 && downloads.subscriptions == 0)
    #expect(downloads.lastMonitor == nil)
    #expect(model.engine.holds.isEmpty)
    #expect(assertions.held.isEmpty)
  }

  // MARK: Expiry notice actions

  private func warnedTimer(
    _ model: AppModel, _ notices: NoticeProbe
  ) async throws -> (hold: Hold, notice: UUID, now: Date) {
    model.feedback = FeedbackController(service: notices, sounds: notices)
    model.settings.feedback.notifications = true
    model.settings.feedback.expiryWarnings = true
    model.settings.feedback.sessionStarts = false
    model.settings.feedback.sessionEnds = false
    model.begin()
    model.start(duration: 600)
    let hold = try #require(model.engine.holds.first)
    let now = try #require(hold.expiry).addingTimeInterval(-300)
    model.feedback.tick(uptime: 300, now: now)
    await drain(model)
    let notice = try #require(notices.sent.first)
    #expect(notice.kind == .expiry(hold.id))
    return (hold, notice.id, now)
  }

  private func drain(_ model: AppModel) async {
    for delivery in model.feedback.pendingDeliveriesForTesting { await delivery.value }
  }

  @Test(arguments: [ExpiryAction.quarterHour, .hour])
  func anExtensionRefusedForNewWorkCanBeAskedForAgain(action: ExpiryAction) async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let assertions = RecordingAssertions()
    let model = makeModel(directory, lid: await FailingLid(), assertions: assertions)
    defer { model.shutdown() }
    let notices = NoticeProbe()
    let warned = try await warnedTimer(model, notices)
    model.updater.updateWillRelaunch()

    model.handleExpiryAction(warned.notice, action: action, now: warned.now)

    #expect(model.engine.holds == [warned.hold])
    #expect(assertions.held == [warned.hold.id])
    #expect(model.message == "Dilated is finishing an update or quitting.")
    #expect(notices.cancelled.contains(warned.notice))
    model.feedback.tick(uptime: 331, now: warned.now.addingTimeInterval(31))
    await drain(model)
    #expect(notices.sent.map(\.kind) == [.expiry(warned.hold.id), .expiry(warned.hold.id)])
    #expect(notices.sent.last?.id != warned.notice)
  }

  /// The only way the extension itself throws from a live notice: a power limit ends the timer
  /// first, so there is no hold left to warn about again.
  @Test func anExtensionThatThrowsDoesNotExtendAndDropsTheEndedHold() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let assertions = RecordingAssertions()
    var power = PowerState()
    let model = makeModel(
      directory, lid: await FailingLid(), assertions: assertions, power: { power })
    defer { model.shutdown() }
    let notices = NoticeProbe()
    let warned = try await warnedTimer(model, notices)
    power.lowPowerMode = true

    model.handleExpiryAction(warned.notice, action: .hour, now: warned.now)

    #expect(model.engine.holds.isEmpty)
    #expect(try savedHolds(directory).isEmpty)
    #expect(assertions.held.isEmpty)
    #expect(model.message != nil)
    #expect(notices.cancelled.contains(warned.notice))
    let record = model.history.records.first { $0.holdID == warned.hold.id }
    #expect(record?.endReason == .lowPowerMode)
  }

  // MARK: Battery warning

  @Test func aSecondRequestWhileTheBatteryWarningIsOpenIsRefused() async throws {
    let directory = scratch()
    defer { try? FileManager.default.removeItem(at: directory) }
    let lid = await FailingLid()
    let model = makeModel(
      directory, lid: lid, assertions: RecordingAssertions(), power: { .init(onBattery: true) })
    defer { model.shutdown() }
    var answer: CheckedContinuation<Bool, Never>?
    var asked = 0
    model.onClosedLidBatteryWarning = {
      asked += 1
      // A second warning would leave the first one unanswerable.
      guard asked == 1 else { return false }
      return await withCheckedContinuation { answer = $0 }
    }
    model.start(duration: 120)
    model.start(duration: 180)
    let first = model.engine.holds[0].id
    let second = model.engine.holds[1].id
    let enabling = Task { try await model.setClosedLid(id: first, enabled: true) }
    defer { answer?.resume(returning: false) }
    #expect(try await stallTolerantWait { answer != nil })
    let busy = "Closed lid is already changing. Wait for it to finish."

    await #expect {
      try await model.setClosedLid(id: second, enabled: true)
    } throws: {
      $0.localizedDescription == busy
    }
    let response = await model.control(.init(action: .lease, duration: 60, closedLid: true))

    #expect(!response.ok && response.code == "helperFailure" && response.message == busy)
    #expect(model.engine.holds.map(\.id) == [first, second])
    #expect(asked == 1)
    #expect(!model.engine.desiredState.closedLid)
    #expect(!lid.transport.actions.contains(.enable))
    #expect(!model.settings.closedLidBatteryWarningAccepted)

    let gate = try #require(answer)
    answer = nil
    gate.resume(returning: false)
    await #expect(throws: (any Error).self) { try await enabling.value }
    #expect(!model.engine.desiredState.closedLid && !model.closedLid.hasLease)
  }

  // MARK: Controller

  private func active(_ lid: FailingLid) async throws -> (ClosedLidController, EndProbe) {
    let controller = lid.controller()
    let ended = EndProbe()
    controller.onEnded = { ended.reasons.append($0) }
    try await controller.enable(policy: .init())
    #expect(controller.active && controller.lastError == nil)
    return (controller, ended)
  }

  @Test func aFailedRefreshEndsTheLeaseAndKeepsTheError() async throws {
    let lid = await FailingLid()
    let (controller, ended) = try await active(lid)
    defer { controller.invalidate() }
    lid.transport.refused = [.status]

    await #expect(throws: (any Error).self) { try await controller.refresh() }

    #expect(controller.lastError == ScriptedTransport.refusal)
    #expect(ended.reasons == [ScriptedTransport.refusal])
    #expect(!controller.hasLease && !controller.active)
    #expect(!controller.busy && !controller.pendingEnable)
    // Dropping the lease has the service turn sleep back on.
    let power = lid.power
    #expect(try await eventually { await power.disabled == false })
  }

  @Test func enablingWhileActiveIsRefusedAndKeepsTheLease() async throws {
    let lid = await FailingLid()
    let (controller, ended) = try await active(lid)
    defer { controller.invalidate() }
    let state = controller.state
    let sent = lid.transport.actions

    await #expect {
      try await controller.enable(policy: .init())
    } throws: {
      $0.localizedDescription == "Closed lid is already active or changing."
    }

    #expect(controller.active && controller.state == state)
    #expect(controller.lastError == nil)
    #expect(ended.reasons.isEmpty)
    #expect(lid.transport.actions == sent)
    #expect(await lid.power.disabled)
  }

  @Test func aHelperThatIsNotReadyIsNeverAskedToEnable() async throws {
    let lid = await FailingLid()
    let controller = lid.controller()
    defer { controller.invalidate() }
    lid.transport.rewrite = { _, reply in
      reply.state?.ready = false
      reply.state?.message = nil
    }

    await #expect(throws: (any Error).self) { try await controller.enable(policy: .init()) }

    #expect(controller.lastError == "The helper isn't ready to enable.")
    #expect(controller.state?.ready == false)
    #expect(!controller.hasLease && !controller.busy && !controller.pendingEnable)
    #expect(lid.transport.actions == [.status])
    #expect(await lid.power.disabled == false)
  }

  @Test func aDisableThatMacOSHasNotConfirmedIsAFailure() async throws {
    let lid = await FailingLid()
    let (controller, ended) = try await active(lid)
    defer { controller.invalidate() }
    lid.transport.rewrite = { action, reply in
      guard action == .disable else { return }
      reply.state?.readback = .init(effectiveDisabled: true, storedDisabled: true)
      reply.state?.sleepOwned = true
      reply.state?.message = nil
    }

    await #expect(throws: (any Error).self) { try await controller.disable() }

    #expect(controller.lastError == "macOS hasn't confirmed closed lid is off.")
    #expect(controller.restorationPending)
    #expect(!controller.hasLease && !controller.busy)
    // Already dropped before the request went out, so nothing is reported as ended.
    #expect(ended.reasons.isEmpty)
  }

  @Test func aReplyWithTheWrongProtocolVersionIsNotApplied() async throws {
    let lid = await FailingLid()
    let (controller, ended) = try await active(lid)
    defer { controller.invalidate() }
    let state = controller.state
    lid.transport.rewrite = { _, reply in reply.state?.protocolVersion += 1 }

    await #expect(throws: (any Error).self) { try await controller.refresh() }

    #expect(controller.lastError == "Closed lid returned an invalid reply.")
    #expect(controller.state == state)
    #expect(ended.reasons == ["Closed lid returned an invalid reply."])
    #expect(!controller.hasLease && !controller.active && !controller.busy)
  }

  @Test func aLostConnectionEndsTheLeaseAndSaysSo() async throws {
    let lid = await FailingLid()
    let (controller, ended) = try await active(lid)
    defer { controller.invalidate() }
    let state = controller.state
    let text = "Closed lid stopped. Enable closed lid again to continue."

    lid.transport.onDisconnect?()

    #expect(controller.lastError == text)
    #expect(ended.reasons == [text])
    #expect(controller.state == state)
    #expect(!controller.hasLease && !controller.active)
    #expect(!controller.busy && !controller.pendingEnable)
    let power = lid.power
    #expect(try await eventually { await power.disabled == false })
  }

  private func eventually(_ condition: @MainActor () async -> Bool) async throws -> Bool {
    let end = ContinuousClock.now.advanced(by: .seconds(30))
    while ContinuousClock.now < end {
      if await condition() { return true }
      try await Task.sleep(for: .milliseconds(10))
    }
    return false
  }
}

private actor FailingPower: ClosedLidPowerControlling {
  private(set) var disabled = false
  private var resetDenied = false
  func denyReset() { resetDenied = true }
  func setSleepDisabled(_ value: Bool) throws -> ClosedLidReadback {
    if !value && resetDenied { throw ClosedLidPowerError.commandFailed(1) }
    disabled = value
    return .init(effectiveDisabled: value, storedDisabled: value)
  }
  func readback() -> ClosedLidReadback {
    .init(effectiveDisabled: disabled, storedDisabled: disabled)
  }
  func sleep() {}
}

/// The real service in process, with requests that can be refused and replies that can be changed.
@MainActor private final class ScriptedTransport: HelperTransporting {
  static let refusal = "The power switch refused."
  var onDisconnect: (() -> Void)?
  var actions: [HelperAction] = []
  var refused: Set<HelperAction> = []
  var rewrite: ((HelperAction, inout HelperReply) -> Void)?
  private let service: ClosedLidService
  private let owner = UUID()
  init(service: ClosedLidService) { self.service = service }
  func send(_ request: HelperRequest) async throws -> HelperReply {
    actions.append(request.action)
    if refused.contains(request.action) { throw HelperClientError.rejected(Self.refusal) }
    var reply = await service.handle(request, owner: owner)
    rewrite?(request.action, &reply)
    return reply
  }
  func invalidate() {
    let service = service
    let owner = owner
    Task { await service.disconnected(owner: owner) }
  }
}

@MainActor private struct FailingLid {
  let power = FailingPower()
  let transport: ScriptedTransport
  init() async {
    let service = ClosedLidService(
      power: power,
      environment: { .init(powerSource: .ac, thermal: .nominal, lidClosed: false) },
      clock: { 0 }, buildIdentity: "test-build")
    await service.start()
    transport = ScriptedTransport(service: service)
  }
  func controller() -> ClosedLidController {
    ClosedLidController(transport: transport, expectedBuild: { "test-build" })
  }
}

@MainActor private final class RecordingAssertions: AssertionControlling {
  private(set) var held: [UUID] = []
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws { held = holds.map(\.id) }
  func releaseAll() { held = [] }
}

/// The permission rule as present or absent, and what the admin prompt answers.
private final class RuleWorld: PrivilegedScriptRunning, @unchecked Sendable {
  private let lock = NSLock()
  private let installed: Bool
  private var _outcome = PrivilegedScriptOutcome.succeeded
  private var _scripts = 0
  init(installed: Bool) { self.installed = installed }
  var outcome: PrivilegedScriptOutcome {
    get { lock.withLock { _outcome } }
    set { lock.withLock { _outcome = newValue } }
  }
  var scripts: Int { lock.withLock { _scripts } }
  func run(script: String) async -> PrivilegedScriptOutcome {
    lock.withLock {
      _scripts += 1
      return _outcome
    }
  }
  @MainActor func model() -> ClosedLidPermissionModel {
    let installed = installed
    return ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { _ in
            installed
              ? ClosedLidFileInfo(isRegularFile: true, owner: 0, group: 0, mode: 0o440) : nil
          },
          readFile: { _ in installed ? ClosedLidPermission.ruleContent : nil },
          probe: { installed }, isAdmin: { true }),
        runner: self))
  }
}

@MainActor private final class DownloadProbe {
  let target = DownloadTarget(url: URL(fileURLWithPath: "/nonexistent/example.part"), mode: .file)
  var watchable = true
  var made = 0
  var subscriptions = 0
  weak var lastMonitor: DownloadMonitor?
  func monitor(
    _ target: DownloadTarget, _ quietSeconds: TimeInterval,
    _ finished: @escaping @MainActor (String?) -> Void
  ) -> DownloadMonitor {
    made += 1
    let monitor = DownloadMonitor(
      target: target, quietSeconds: quietSeconds,
      read: { _ in DownloadSnapshot(files: [:]) },
      subscribe: { [self] _, _ -> (@MainActor () -> Void)? in
        subscriptions += 1
        if !watchable { return nil }
        return {}
      }, clock: { 0 }, finished: finished)
    lastMonitor = monitor
    return monitor
  }
}

@MainActor private final class NoticeProbe: FeedbackService, FeedbackSoundPlaying {
  var sent: [FeedbackNotice] = []
  var cancelled: [UUID] = []
  func authorization() async -> FeedbackAuthorization { .allowed }
  func requestAuthorization() async throws -> FeedbackAuthorization { .allowed }
  func send(_ notice: FeedbackNotice) async throws { sent.append(notice) }
  func cancel(_ ids: [UUID]) { cancelled += ids }
  func play(_ choice: FeedbackSound) throws {}
  func stop() {}
}

@MainActor private final class EndProbe {
  var reasons: [String] = []
}
