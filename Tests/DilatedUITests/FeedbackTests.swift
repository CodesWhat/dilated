import AppKit
import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct FeedbackTests {
  @Test func agentTimeoutIsOptInAndPersists() throws {
    let old = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
    #expect(old.agentWaitMinutes == 0)
    var configured = old
    configured.agentWaitMinutes = 12
    let data = try JSONEncoder().encode(configured)
    #expect(try JSONDecoder().decode(AppSettings.self, from: data).agentWaitMinutes == 12)
  }

  @Test(arguments: [AgentHookTool.claude, .codex, .opencode])
  func hookTransitionsAndWaitingRelease(_ tool: AgentHookTool) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = FeedbackFixture()
    var uptime = 0.0
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel(),
      leavingClock: { uptime })
    model.feedback = fixture.controller()
    defer { model.shutdown() }
    model.settings.feedback.notifications = true
    model.settings.feedback.includeAutomation = true
    model.begin()
    let lifecycle = AgentLifecycle(stateDirectory: directory) { request in
      await model.control(request)
    }
    let waitEvent =
      switch tool {
      case .claude: "Notification"
      case .codex: "PermissionRequest"
      case .opencode: "PromptWaiting"
      default: "Notification"
      }
    @discardableResult
    func hook(_ event: String, run: String = "first") async throws -> ControlResponse {
      let data = try JSONSerialization.data(withJSONObject: [
        "session_id": run, "hook_event_name": event, "notification_type": "permission_prompt",
      ])
      let command = try AgentHookInput.command(data: data, pid: 42, tool: tool)
      let reply = try await lifecycle.run(command)
      await fixture.drain()
      return reply
    }

    let begin = try await hook("UserPromptSubmit")
    let id = try #require(begin.id)
    try await hook("PreToolUse")
    try await hook(waitEvent)
    let menu = AwakeMenu.make(model: model, openSettings: {})
    let items = menu.item(withTitle: "Agent activity")?.submenu?.items
    #expect(items?.first?.title == "\(tool.title) is waiting for input")
    uptime = 120
    model.tick()
    #expect(model.engine.holds.contains { $0.id == id })
    model.settings.agentWaitMinutes = 3
    try await hook(tool == .opencode ? "PromptReplied" : "PostToolUse")
    model.tick()
    #expect(model.engine.holds.contains { $0.id == id })
    try await hook("Stop")
    #expect(model.engine.holds.isEmpty)
    #expect(model.agentMenuTitles == ["\(tool.title) finished"])
    #expect(
      fixture.notices.map(\.title) == [
        "\(tool.title) is working", "\(tool.title) is waiting for input",
        "\(tool.title) is working", "\(tool.title) finished",
      ])
    model.settings.agentWaitMinutes = 1
    uptime = 181
    #expect(model.agentMenuTitles.isEmpty)

    let next = try await hook("UserPromptSubmit")
    let second = try await hook("UserPromptSubmit", run: "other")
    #expect(Set(model.agentMenuTitles).count == 2)
    try await hook(waitEvent)
    uptime += 59
    try await hook(waitEvent)
    let background = try await lifecycle.run(
      .init(verb: .renew, agent: tool.rawValue, run: "first", json: false))
    #expect(background.id == next.id)
    model.tick()
    #expect(model.engine.holds.count == 2)
    #expect(fixture.notices.count == 7)
    uptime += 1
    model.tick()
    let other = try #require(second.id)
    #expect(model.engine.holds.map(\.id) == [other])
    let late = try await hook("PreToolUse")
    #expect(!late.ok)
    #expect(model.engine.holds.count == 1)
    try await hook(waitEvent, run: "other")
    uptime += 60
    let atDeadline = try await hook("PreToolUse", run: "other")
    #expect(!atDeadline.ok && model.engine.holds.isEmpty)
    model.stopAll()
    let paused = try await hook("UserPromptSubmit")
    #expect(!paused.ok && model.agentMenuTitles.isEmpty)
  }
  @Test func onlyTheInstalledAppSupportsNotifications() {
    #expect(NativeFeedbackService.supportsNotifications(bundleID: "com.codeswhat.dilated"))
    #expect(!NativeFeedbackService.supportsNotifications(bundleID: nil))
    #expect(!NativeFeedbackService.supportsNotifications(bundleID: "test"))
  }

  /// `swift test` loads no German table, so this follows the text the app hands the notification
  /// center back to its catalog entry and requires German there.
  @Test func notificationContentHasGermanInTheCatalog() async throws {
    let file = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("packaging/Localizable.xcstrings")
    let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
    let catalog = try #require(json?["strings"] as? [String: Any])
    func expectGerman(_ key: String) {
      let entry = catalog[key] as? [String: Any]
      let german = (entry?["localizations"] as? [String: Any])?["de"] as? [String: Any]
      let value = (german?["stringUnit"] as? [String: Any])?["value"] as? String
      #expect(value != nil && value != key, "\(key)")
    }

    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.reminderMinutes = 1
    settings.expiryWarnings = true
    settings.expiryMinutes = 2
    let start = Date(timeIntervalSince1970: 10000)
    var engine = WakeEngine()
    controller.update(settings: settings, events: [], holds: [], uptime: 0, baseline: true)
    let hold = try engine.start(source: .manual, label: "Named", duration: 600, now: start)
    controller.update(
      settings: settings, events: [.init(hold: hold, at: start)],
      holds: engine.holds, uptime: 0)
    await fixture.drain()
    controller.tick(uptime: 60, now: start.addingTimeInterval(500))
    await fixture.drain()
    controller.closedLidEnded("Reason")
    await fixture.drain()
    controller.reportUnsavedAction()
    await fixture.drain()
    controller.testNotification()
    await fixture.drain()
    controller.update(
      settings: settings, events: [.init(hold: hold, at: start, endReason: .stopped)],
      holds: [], uptime: 61)
    await fixture.drain()

    let contents = fixture.notices.map { NativeFeedbackService.content($0, launchID: "launch") }
    #expect(contents.map(\.title) == fixture.notices.map(\.title))
    #expect(contents.map(\.body) == fixture.notices.map(\.body))
    let titles = Set(contents.map(\.title)).subtracting(["Dilated"])
    #expect(
      titles == [
        "Keeping awake", "Awake hold ending soon", "Still keeping awake", "Closed lid stopped",
        "Awake changes weren’t saved", "Awake hold ended",
      ])
    titles.forEach(expectGerman)
    [
      "%@ ends at %@.", "%@ active reason. Open Dilated to review or stop them.",
      "%@ active reasons. Open Dilated to review or stop them.",
      "The change took effect, but restarting Dilated may restore the previous timer. Check the hold in Dilated.",
      "Notifications are ready.", "The awake hold ended.", "Dilated is keeping your Mac awake.",
      "+15m", "+1h", "End",
    ].forEach(expectGerman)
  }

  @Test func expiryWarningsUseTheConfiguredWindowAndRetireStaleActions() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    let start = Date(timeIntervalSince1970: 10000)
    var engine = WakeEngine()
    let first = try engine.start(source: .manual, label: "First", duration: 600, now: start)
    let second = try engine.start(source: .manual, label: "Second", duration: 600, now: start)
    let extended = try engine.start(source: .manual, label: "Extended", duration: 600, now: start)
    try engine.start(source: .manual, label: "Indefinite", now: start)
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.sessionEnds = false
    settings.expiryMinutes = 2
    func update() {
      controller.update(settings: settings, events: [], holds: engine.holds, uptime: 0)
    }
    func tick(_ seconds: Double) async {
      controller.tick(uptime: seconds, now: start.addingTimeInterval(seconds))
      await fixture.drain()
    }
    update()
    await tick(300)
    settings.expiryWarnings = true
    update()
    try engine.extend(id: extended.id, by: 900, now: start.addingTimeInterval(305))
    update()
    await tick(479)
    #expect(fixture.notices.isEmpty)
    await tick(480)
    await tick(481)
    #expect(Set(fixture.notices.map(\.kind)) == [.expiry(first.id), .expiry(second.id)])
    #expect(fixture.notices.count == 2)
    let now = start.addingTimeInterval(482)
    try engine.extend(id: first.id, by: 900, now: now)
    engine.stop(id: second.id)
    update()
    for notice in fixture.notices {
      #expect(fixture.cancelled.contains(notice.id))
      #expect(controller.expiryTarget(notice.id, now: now) == nil)
    }
    await tick(1380)
    await tick(1381)
    #expect(fixture.notices.count == 3)
    #expect(fixture.notices.last?.kind == .expiry(extended.id))
  }

  @Test(arguments: [false, true])
  func expiryWarningsRetryAfterNotificationAccessReturns(sendFails: Bool) async throws {
    let fixture = FeedbackFixture()
    fixture.permission = sendFails ? .allowed : .denied
    fixture.sendFails = sendFails
    let controller = fixture.controller()
    defer { controller.stop() }
    let start = Date(timeIntervalSince1970: 10_000)
    var engine = WakeEngine()
    let hold = try engine.start(source: .manual, label: "Work", duration: 600, now: start)
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.expiryWarnings = true
    settings.expiryMinutes = 2
    controller.update(settings: settings, events: [], holds: engine.holds, uptime: 0)

    func tick(_ seconds: TimeInterval) async {
      controller.tick(uptime: seconds, now: start.addingTimeInterval(seconds))
      await fixture.drain()
    }

    await tick(480)
    #expect(fixture.notices.isEmpty)
    #expect(fixture.sendAttempts == (sendFails ? 1 : 0))
    #expect(fixture.authorizationRequests == 0)
    fixture.permission = .allowed
    fixture.sendFails = false
    await tick(509)
    #expect(fixture.notices.isEmpty)
    await tick(511)
    await tick(512)
    let notice = try #require(fixture.notices.first)
    #expect(notice.kind == .expiry(hold.id))
    #expect(fixture.notices.count == 1)
    #expect(fixture.authorizationRequests == 0)
    #expect(controller.expiryTarget(notice.id, now: start.addingTimeInterval(512)) == hold.id)
  }

  @Test func postedExpiryActionsSurviveSoundChanges() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    let start = Date(timeIntervalSince1970: 10_000)
    var engine = WakeEngine()
    let hold = try engine.start(source: .manual, label: "Work", duration: 600, now: start)
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.expiryWarnings = true
    controller.update(settings: settings, events: [], holds: engine.holds, uptime: 0)
    let now = start.addingTimeInterval(300)
    controller.tick(uptime: 300, now: now)
    await fixture.drain()
    let notice = try #require(fixture.notices.first)
    #expect(notice.kind == .expiry(hold.id))

    settings.startSound = true
    controller.update(settings: settings, events: [], holds: engine.holds, uptime: 301)
    #expect(!fixture.cancelled.contains(notice.id))
    #expect(controller.expiryTarget(notice.id, now: now.addingTimeInterval(1)) == hold.id)
    controller.tick(uptime: 301, now: now.addingTimeInterval(1))
    await fixture.drain()
    #expect(fixture.notices.count == 1)
  }

  @Test func expiryActionReportsFailedStateWrite() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = FeedbackFixture()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel())
    model.feedback = fixture.controller()
    defer { model.shutdown() }
    model.settings.feedback.notifications = true
    model.settings.feedback.expiryWarnings = true
    model.settings.feedback.sessionStarts = false
    model.settings.feedback.sessionEnds = false
    model.begin()
    model.start(duration: 600)
    let target = try #require(model.engine.holds.first)
    let deadline = try #require(target.expiry)
    model.start(duration: 3600)
    let other = try #require(model.engine.holds.first { $0.id != target.id })
    let now = deadline.addingTimeInterval(-300)
    model.feedback.tick(uptime: 300, now: now)
    await fixture.drain()
    let notice = try #require(fixture.notices.first)
    #expect(notice.kind == .expiry(target.id))
    let state = StateStore(directory: directory).file
    try FileManager.default.removeItem(at: state)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: false)
    model.handleExpiryAction(notice.id, action: .end, now: now)
    await fixture.drain()
    #expect(model.engine.holds.map(\.id) == [other.id])
    #expect(fixture.notices.last?.title.contains("saved") == true)
  }

  @Test(arguments: ExpiryAction.allCases)
  func expiryActionOnlyChangesItsOwnHoldOnce(_ action: ExpiryAction) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = FeedbackFixture()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel())
    model.feedback = fixture.controller()
    defer { model.shutdown() }
    model.settings.feedback.notifications = true
    model.settings.feedback.expiryWarnings = true
    model.settings.feedback.sessionStarts = false
    model.settings.feedback.sessionEnds = false
    model.begin()
    model.start(duration: 600)
    let target = try #require(model.engine.holds.first)
    let deadline = try #require(target.expiry)
    model.start(duration: 3600)
    let other = try #require(model.engine.holds.first { $0.id != target.id })
    let now = deadline.addingTimeInterval(-300)
    model.feedback.tick(uptime: 300, now: now)
    await fixture.drain()
    let notice = try #require(fixture.notices.first)
    #expect(notice.kind == .expiry(target.id))
    for _ in 0..<2 { model.handleExpiryAction(notice.id, action: action, now: now) }
    #expect(model.engine.holds.contains(other))
    let remaining = model.engine.holds.first { $0.id == target.id }
    switch action {
    case .end: #expect(remaining == nil)
    case .quarterHour: #expect(remaining?.expiry == deadline.addingTimeInterval(900))
    case .hour: #expect(remaining?.expiry == deadline.addingTimeInterval(3600))
    }
  }

  @Test(
    arguments: [ExpiryAction.quarterHour, .hour],
    [WakeError.lowPowerMode, .lowBattery, .tooHot])
  func expiryActionNamesTheLimitThatEndedItsHold(_ action: ExpiryAction, _ limit: WakeError)
    async throws
  {
    var power = PowerState()
    let read = { power }
    try await withExpiryNotice(power: read) { model, fixture, notice, target, now in
      switch limit {
      case .lowBattery: power = .init(onBattery: true, batteryPercent: 19)
      case .tooHot: power = .init(thermal: .serious)
      default: power = .init(lowPowerMode: true)
      }
      model.handleExpiryAction(notice, action: action, now: now)
      #expect(model.message == limit.errorDescription)
      #expect(!model.engine.holds.contains { $0.id == target })
    }
  }

  @Test(arguments: [WakeError.lowPowerMode, .lowBattery, .tooHot], [false, true])
  func addingTimeNamesTheLimitThatEndedTheHold(_ limit: WakeError, automation: Bool) async throws {
    var power = PowerState()
    let read = { power }
    try await withExpiryNotice(power: read) { model, fixture, notice, target, now in
      switch limit {
      case .lowBattery: power = .init(onBattery: true, batteryPercent: 19)
      case .tooHot: power = .init(thermal: .serious)
      default: power = .init(lowPowerMode: true)
      }
      if automation {
        #expect(throws: limit) { try model.extendAutomationHold(id: target, seconds: 900) }
      } else {
        model.extend(id: target, seconds: 900)
        #expect(model.message == limit.errorDescription)
      }
      #expect(model.engine.holds.isEmpty)
      // Nothing was held this time, so the limit isn't to blame.
      model.extend(id: target, seconds: 900)
      #expect(model.message == WakeError.holdNotFound.errorDescription)
    }
  }

  /// A battery override keeps the hold through a low battery, so Low Power Mode is what ended it.
  @Test func expiryActionSkipsALimitItsHoldOverrides() async throws {
    var power = PowerState()
    let read = { power }
    try await withExpiryNotice(power: read, batteryOverride: true) {
      model, fixture, notice, target, now in
      power = .init(onBattery: true, batteryPercent: 19, lowPowerMode: true)
      model.handleExpiryAction(notice, action: .quarterHour, now: now)
      #expect(model.message == WakeError.lowPowerMode.errorDescription)
    }
  }

  @Test func expiryActionKeepsItsMessageForAHoldThatEndedAnotherWay() async throws {
    var power = PowerState()
    var beforeRead: (() -> Void)?
    let read: () -> PowerState = {
      guard let end = beforeRead else { return power }
      beforeRead = nil
      end()
      return .init(lowPowerMode: true)
    }
    try await withExpiryNotice(power: read) { model, fixture, notice, target, now in
      // The user's stop lands while the action reads power, just as Low Power Mode comes on.
      beforeRead = { model.stop(id: target) }
      model.handleExpiryAction(notice, action: .quarterHour, now: now)
      #expect(model.message == WakeError.holdNotFound.errorDescription)
      #expect(model.engine.holds.isEmpty)
    }
  }

  /// A running model with a posted expiry notice for a ten-minute timer, with the battery and heat
  /// limits set.
  private func withExpiryNotice(
    power: @escaping () -> PowerState, batteryOverride: Bool = false,
    _ body: (AppModel, FeedbackFixture, UUID, UUID, Date) throws -> Void
  ) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = FeedbackFixture()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: power,
      closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel(), thermalCenter: NotificationCenter())
    model.feedback = fixture.controller()
    defer { model.shutdown() }
    model.settings.batteryFloor = 20
    model.settings.heatStop = true
    model.settings.feedback.notifications = true
    model.settings.feedback.expiryWarnings = true
    model.settings.feedback.sessionStarts = false
    model.settings.feedback.sessionEnds = false
    model.begin()
    model.start(duration: 600, batteryOverride: batteryOverride)
    let target = try #require(model.engine.holds.first)
    let now = try #require(target.expiry).addingTimeInterval(-300)
    model.feedback.tick(uptime: 300, now: now)
    await fixture.drain()
    let notice = try #require(fixture.notices.first { $0.kind == .expiry(target.id) })
    try body(model, fixture, notice.id, target.id, now)
  }

  @Test func oldSettingsStayQuietAndNewPreferencesRoundTrip() throws {
    let settings = try JSONDecoder().decode(
      AppSettings.self, from: Data(#"{"countdown":true}"#.utf8))
    #expect(!settings.feedback.notifications && !settings.feedback.startSound)
    #expect(!settings.feedback.endSound && !settings.feedback.extendSound)
    #expect(!settings.feedback.includeAutomation && settings.feedback.reminderMinutes == 0)
    var value = settings
    value.feedback.notifications = true
    value.feedback.startChoice = .custom(id: UUID(), name: "Mine")
    let saved = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(value))
    #expect(saved == value)
  }

  @Test func manualStartsEndsAndSafetyReasonsAreIndependentOfRecording() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.startSound = true
    settings.endSound = true
    var engine = WakeEngine()
    controller.update(settings: settings, events: [], holds: [], uptime: 0, baseline: true)
    let hold = try engine.start(source: .manual, label: "Upload", duration: 60)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 1)
    await fixture.drain()
    #expect(fixture.notices.map(\.kind) == [.started])
    #expect(fixture.played == [.awake])
    engine.updatePower(.init(lowPowerMode: true))
    controller.update(settings: settings, events: engine.takeHistoryEvents(), holds: [], uptime: 2)
    await fixture.drain()
    #expect(fixture.notices.last?.kind == .ended)
    #expect(fixture.notices.last?.body.contains("Low Power Mode") == true)
    #expect(fixture.played == [.awake, .rest])
    #expect(engine.automationPaused == false && engine.holds.isEmpty)
    #expect(hold.source == .manual)
    #expect(fixture.authorizationRequests == 0)
  }

  @Test func aHeatStopSendsTheGuardBannerEvenWithEndAlertsOff() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.sessionStarts = false
    settings.sessionEnds = false
    var engine = WakeEngine(heatStop: true)
    try engine.start(source: .manual, label: "Upload", duration: 60)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 0,
      baseline: true)
    engine.updatePower(.init(thermal: .serious))
    controller.update(settings: settings, events: engine.takeHistoryEvents(), holds: [], uptime: 1)
    await fixture.drain()
    #expect(fixture.notices.map(\.kind) == [.ended])
    #expect(fixture.notices.first?.body == "Upload: Mac too hot")
  }

  @Test func failedTransientStartsAndRestoredHoldsStaySilent() throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.startSound = true
    settings.endSound = true
    settings.includeAutomation = true
    var engine = WakeEngine()
    let restored = try engine.start(source: .manual, label: "Recovered", duration: 60)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 0,
      baseline: true)
    let failed = try engine.start(source: .cli, label: "Failed", duration: 60)
    engine.stop(id: failed.id, reason: .helperFailure)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: [restored], uptime: 1)
    #expect(fixture.played.isEmpty && fixture.notices.isEmpty)
  }

  @Test func notificationsStillWorkWhenHistoryRecordingIsDisabled() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = FeedbackFixture()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel())
    model.feedback = fixture.controller()
    defer { model.shutdown() }
    model.settings.historyEnabled = false
    model.settings.feedback.notifications = true
    model.begin()
    model.start(duration: 3600)
    await wait { fixture.notices.count == 1 }
    #expect(fixture.notices.first?.kind == .started)
    #expect(model.history.active.isEmpty && model.history.records.isEmpty)
    model.stopAll()
    await wait { fixture.notices.count == 2 }
    #expect(fixture.notices.last?.kind == .ended)
    #expect(model.engine.automationPaused && fixture.authorizationRequests == 0)
  }

  @Test func aClosedLidSafetyStopReportsItsReasonWithoutEndingOtherWork() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fixture = FeedbackFixture()
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel())
    model.feedback = fixture.controller()
    defer { model.shutdown() }
    model.settings.feedback.notifications = true
    model.settings.feedback.sessionStarts = false
    model.settings.feedback.endSound = true
    model.begin()
    model.start(duration: 3600)
    let id = try #require(model.engine.holds.first?.id)
    model.closedLid.onEnded?("Closed lid stopped: battery 19%.")
    await fixture.drain()
    #expect(fixture.notices.last?.title == "Closed lid stopped")
    #expect(fixture.notices.last?.body.contains("19%") == true)
    #expect(fixture.played == [.rest])
    #expect(model.engine.holds.map(\.id) == [id] && !model.engine.desiredState.closedLid)
  }

  @Test func explicitExtensionSoundsButLeaseRenewalDoesNot() throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.extendSound = true
    settings.includeAutomation = true
    var engine = WakeEngine()
    let hold = try engine.start(source: .lease, label: "Agent", duration: 60)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 0,
      baseline: true)
    try engine.renew(id: hold.id, duration: 120)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 1)
    #expect(fixture.played.isEmpty)
    try engine.extend(id: hold.id, by: 30)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 2)
    #expect(fixture.played == [.extended])
  }

  @Test func aNewTimerLengthNeverSoundsOrReadsAsStartedOrEnded() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.startSound = true
    settings.endSound = true
    settings.extendSound = true
    var engine = WakeEngine()
    let hold = try engine.start(source: .manual, label: "Manual timer", duration: 3600)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 0,
      baseline: true)
    // Shorter, longer, open-ended, then timed again. Only getting longer sounds.
    for (duration, sounds) in [(900, 0), (7200, 1), (nil, 2), (900, 2)] as [(Double?, Int)] {
      try engine.setDuration(id: hold.id, to: duration)
      controller.update(
        settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 1)
      await fixture.drain()
      #expect(fixture.played == Array(repeating: .extended, count: sounds))
    }
    #expect(fixture.notices.isEmpty)
  }

  @Test func theExpiryWarningFollowsANewTimerLength() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.expiryWarnings = true
    settings.expiryMinutes = 5
    let start = Date()
    var engine = WakeEngine(now: start)
    let hold = try engine.start(
      source: .manual, label: "Manual timer", duration: 3600, now: start)
    func update(at uptime: TimeInterval) {
      controller.update(
        settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds,
        uptime: uptime)
    }
    func warnings(at elapsed: TimeInterval) async -> [UUID] {
      controller.tick(uptime: elapsed, now: start.addingTimeInterval(elapsed))
      await fixture.drain()
      return fixture.notices.filter { $0.kind == .expiry(hold.id) }.map(\.id)
    }
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 0,
      baseline: true)
    let first = await warnings(at: 3400)
    try #require(first.count == 1)

    // A warned timer given more time is warned again near its new end, not the old one.
    try engine.setDuration(id: hold.id, to: 1200, now: start.addingTimeInterval(3400))
    update(at: 3401)
    #expect(fixture.cancelled.contains(first[0]))
    #expect(controller.expiryTarget(first[0], now: start.addingTimeInterval(3401)) == nil)
    #expect(await warnings(at: 3600).count == 1)
    #expect(await warnings(at: 4400).count == 2)

    // Open-ended has nothing to warn about, and the delivered banner is cleared.
    try engine.setDuration(id: hold.id, to: nil, now: start.addingTimeInterval(4400))
    update(at: 4401)
    let second = await warnings(at: 20_000)
    #expect(second.count == 2 && fixture.cancelled.contains(second[1]))

    // A length shorter than the lead time skips the warning, however long the hold has run.
    try engine.setDuration(id: hold.id, to: 240, now: start.addingTimeInterval(20_000))
    update(at: 20_001)
    #expect(await warnings(at: 20_100).count == 2)
  }

  @Test func aRefreshedTimedHoldWarnsAgainNearItsNewEnd() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.expiryWarnings = true
    settings.expiryMinutes = 5
    settings.includeAutomation = true
    let start = Date(timeIntervalSince1970: 10_000)
    var engine = WakeEngine(now: start)
    let hold = try engine.startOrRefresh(
      source: .cli, label: "At launch", duration: 600, automatic: true, now: start)
    func update(at elapsed: TimeInterval) {
      controller.update(
        settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds,
        uptime: elapsed)
    }
    func warnings(at elapsed: TimeInterval) async -> Int {
      controller.tick(uptime: elapsed, now: start.addingTimeInterval(elapsed))
      await fixture.drain()
      return fixture.notices.filter { $0.kind == .expiry(hold.id) }.count
    }
    update(at: 0)
    #expect(await warnings(at: 400) == 1)

    let again = try engine.startOrRefresh(
      source: .cli, label: "At launch", duration: 600, automatic: true,
      now: start.addingTimeInterval(450))
    #expect(again.id == hold.id && again.lengthStart == start.addingTimeInterval(450))
    update(at: 450)
    #expect(await warnings(at: 500) == 1)
    #expect(await warnings(at: 800) == 2)
  }

  @Test(arguments: [FeedbackAuthorization.allowed, .denied])
  func theAnswerCountsWhenHoldsAndSettingsChangedWhileMacOSAsked(
    _ answer: FeedbackAuthorization
  ) async throws {
    let fixture = FeedbackFixture()
    fixture.delayPermission = true
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Timer")
    controller.update(
      settings: settings, events: [], holds: engine.holds, uptime: 0, baseline: true)
    let request = Task { await controller.requestPermission() }
    await wait { fixture.permissionGate != nil }
    let gate = try #require(fixture.permissionGate)
    // The last hold ends and a feedback setting changes before the user answers.
    engine.stopAll()
    controller.update(settings: settings, events: engine.takeHistoryEvents(), holds: [], uptime: 1)
    settings.startSound = true
    controller.update(settings: settings, events: [], holds: [], uptime: 2)
    gate.resume(returning: answer)
    fixture.permissionGate = nil
    #expect(await request.value == (answer == .allowed))
    #expect(controller.permission == answer)
    #expect((controller.issue == nil) == (answer == .allowed))
  }

  @Test func remindersUseMonotonicDeadlinesAndNeverCatchUpAfterAHang() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.reminderMinutes = 1
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Timer")
    controller.update(
      settings: settings, events: [], holds: engine.holds, uptime: 0, baseline: true)
    controller.tick(uptime: 59)
    await fixture.drain()
    #expect(fixture.notices.isEmpty)
    controller.tick(uptime: 600)
    await fixture.drain()
    #expect(fixture.notices.map(\.kind) == [.reminder])
    controller.tick(uptime: 601)
    await fixture.drain()
    #expect(fixture.notices.count == 1)
    engine.stopAll()
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: [], uptime: 602)
    await fixture.drain()
    let reminders = fixture.notices.filter { $0.kind == .reminder }.count
    controller.tick(uptime: 1200)
    await fixture.drain()
    #expect(fixture.notices.filter { $0.kind == .reminder }.count == reminders)
    #expect(engine.automationPaused)
  }

  @Test func nextReminderUptimeReportsThePendingDeadlineOnly() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.reminderMinutes = 1
    #expect(controller.nextReminderUptime == nil)
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Timer")
    controller.update(
      settings: settings, events: [], holds: engine.holds, uptime: 10, baseline: true)
    #expect(controller.nextReminderUptime == 70)
    engine.stopAll()
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: [], uptime: 20)
    #expect(controller.nextReminderUptime == nil)
  }

  @Test func triggerAndAutomationScopesCoalesceEachBatch() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    var engine = WakeEngine()
    controller.update(settings: settings, events: [], holds: [], uptime: 0, baseline: true)
    _ = try engine.start(source: .trigger, label: "AC")
    _ = try engine.start(source: .trigger, label: "Editor")
    _ = try engine.start(source: .lease, label: "Agent", duration: 60)
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 1)
    await fixture.drain()
    #expect(fixture.notices.count == 1)
    #expect(fixture.notices[0].body.contains("AC") && fixture.notices[0].body.contains("Editor"))
    #expect(!fixture.notices[0].body.contains("Agent"))
  }

  @Test func deniedPermissionNeverPromptsFromEventsAndSoundFailureDoesNotChangeHolds() async throws
  {
    let fixture = FeedbackFixture()
    fixture.permission = .denied
    fixture.soundFails = true
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.startSound = true
    var engine = WakeEngine()
    controller.update(settings: settings, events: [], holds: [], uptime: 0, baseline: true)
    _ = try engine.start(source: .manual, label: "Work")
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 1)
    await fixture.drain()
    #expect(fixture.notices.isEmpty && fixture.authorizationRequests == 0)
    #expect(controller.issue != nil && engine.holds.count == 1)
    #expect(await controller.requestPermission() == false)
    #expect(fixture.authorizationRequests == 1)
  }

  @Test func anIdleRefreshDoesNotCancelTheCompletedEndNotice() async throws {
    let fixture = FeedbackFixture()
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Timer")
    controller.update(
      settings: settings, events: [], holds: engine.holds, uptime: 0, baseline: true)
    engine.stopAll()
    controller.update(settings: settings, events: engine.takeHistoryEvents(), holds: [], uptime: 1)
    await fixture.drain()
    let ended = try #require(fixture.notices.last?.id)
    controller.update(settings: settings, events: [], holds: [], uptime: 2)
    #expect(!fixture.cancelled.contains(ended))
  }

  @Test func lateAuthorizationAfterStopCannotSendAStartOrPrompt() async throws {
    let fixture = FeedbackFixture()
    fixture.delayAuthorization = true
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.sessionEnds = false
    var engine = WakeEngine()
    controller.update(settings: settings, events: [], holds: [], uptime: 0, baseline: true)
    _ = try engine.start(source: .manual, label: "Timer")
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 1)
    await wait { fixture.authorizationGate != nil }
    let gate = try #require(fixture.authorizationGate)
    engine.stopAll()
    controller.update(settings: settings, events: engine.takeHistoryEvents(), holds: [], uptime: 2)
    gate.resume(returning: .allowed)
    fixture.authorizationGate = nil
    await wait { fixture.authorizationReturned }
    #expect(fixture.notices.isEmpty && fixture.authorizationRequests == 0)
    #expect(engine.automationPaused && engine.holds.isEmpty)
  }

  @Test func aLateSendCancelsOnlyItsOwnRequestAfterANewerManualStart() async throws {
    let fixture = FeedbackFixture()
    fixture.delaySend = true
    let controller = fixture.controller()
    defer { controller.stop() }
    var settings = FeedbackSettings()
    settings.notifications = true
    settings.sessionEnds = false
    var engine = WakeEngine()
    controller.update(settings: settings, events: [], holds: [], uptime: 0, baseline: true)
    _ = try engine.start(source: .manual, label: "Old")
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 1)
    await wait { fixture.sendGate != nil }
    let gate = try #require(fixture.sendGate)
    let oldID = try #require(fixture.notices.first?.id)
    engine.stopAll()
    controller.update(settings: settings, events: engine.takeHistoryEvents(), holds: [], uptime: 2)
    fixture.delaySend = false
    _ = try engine.start(source: .manual, label: "New")
    controller.update(
      settings: settings, events: engine.takeHistoryEvents(), holds: engine.holds, uptime: 3)
    await wait { fixture.notices.count == 2 }
    let newID = try #require(fixture.notices.last?.id)
    let count = fixture.cancelled.filter { $0 == oldID }.count
    gate.resume()
    fixture.sendGate = nil
    await wait { fixture.cancelled.filter { $0 == oldID }.count > count }
    #expect(!fixture.cancelled.contains(newID))
    #expect(engine.automationPaused && engine.holds.count == 1)
  }

  @Test func shutdownDuringExplicitPermissionDiscardsTheLateResult() async throws {
    let fixture = FeedbackFixture()
    fixture.delayPermission = true
    let controller = fixture.controller()
    let request = Task { await controller.requestPermission() }
    await wait { fixture.permissionGate != nil }
    let gate = try #require(fixture.permissionGate)
    controller.stop()
    gate.resume(returning: .allowed)
    fixture.permissionGate = nil
    #expect(await request.value == false)
    #expect(fixture.authorizationRequests == 1 && fixture.notices.isEmpty)
  }

  /// Generous: in the full suite, tests that block cooperative threads on child processes can
  /// starve the sleeps this polls with for tens of seconds. A timeout is recorded here instead of
  /// surfacing as a confusing downstream expectation.
  private func wait(_ predicate: @MainActor () -> Bool) async {
    _ = try? await stallTolerantWait(budget: .seconds(120), poll: .milliseconds(1), predicate)
    if !predicate() { Issue.record("condition not met in time") }
  }

  @Test func customSoundImportIsTransactionalAndSharedChoicesArePreserved() async throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let store = FeedbackSoundStore(directory: directory)
    let data = try store.data(for: .awake)
    let custom = try store.save(data, name: "My sound")
    model.settings.feedback.startChoice = custom
    model.settings.feedback.endChoice = custom
    try model.setFeedbackSound(.awake, for: .start)
    #expect(try store.data(for: custom) == data)
    let source = directory.appendingPathComponent("input.wav")
    try data.write(to: source)
    let preferences = directory.appendingPathComponent("settings.json")
    try FileManager.default.removeItem(at: preferences)
    try FileManager.default.createDirectory(at: preferences, withIntermediateDirectories: false)
    await #expect(throws: (any Error).self) {
      try await model.importFeedbackSound(from: source, for: .end)
    }
    #expect(model.settings.feedback.endChoice == custom)
    #expect(try store.data(for: custom) == data)
    #expect(
      try FileManager.default.contentsOfDirectory(
        atPath: directory.appendingPathComponent("sounds").path
      ).count == 1)
    try FileManager.default.removeItem(at: preferences)
    try model.setFeedbackSound(.rest, for: .end)
    #expect(throws: (any Error).self) { try store.data(for: custom) }
  }

  @Test func bundledAndCustomSoundsDecodeWithoutPlayingAndFailedImportPreservesData() throws {
    _ = NSApplication.shared
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = FeedbackSoundStore(directory: directory)
    for choice in [FeedbackSound.awake, .rest, .extended] {
      let data = try store.data(for: choice)
      let sound = try #require(NSSound(data: data))
      #expect(sound.duration > 0 && sound.duration < 1)
    }
    let imported = try store.save(try store.data(for: .awake), name: "My cue.wav")
    #expect(try store.data(for: imported) == store.data(for: .awake))
    #expect(throws: (any Error).self) { try store.save(Data([1, 2, 3]), name: "Bad") }
    #expect(throws: (any Error).self) {
      try store.save(Data(repeating: 0, count: 2_000_001), name: "Large")
    }
    #expect(try store.data(for: imported) == store.data(for: .awake))
  }
}

@MainActor private final class FeedbackFixture: FeedbackService, FeedbackSoundPlaying {
  var permission = FeedbackAuthorization.allowed
  var authorizationRequests = 0
  var notices: [FeedbackNotice] = []
  var cancelled: [UUID] = []
  var played: [FeedbackSound] = []
  var soundFails = false
  var sendFails = false
  var sendAttempts = 0
  var stops = 0
  var delayAuthorization = false
  var authorizationReturned = false
  var authorizationGate: CheckedContinuation<FeedbackAuthorization, Never>?
  var delayPermission = false
  var permissionGate: CheckedContinuation<FeedbackAuthorization, Never>?
  var delaySend = false
  var sendGate: CheckedContinuation<Void, Never>?
  private weak var lastController: FeedbackController?
  func controller() -> FeedbackController {
    let controller = FeedbackController(service: self, sounds: self)
    lastController = controller
    return controller
  }
  func authorization() async -> FeedbackAuthorization {
    try? await Task.sleep(for: .milliseconds(5))
    if delayAuthorization {
      let result = await withCheckedContinuation { authorizationGate = $0 }
      authorizationReturned = true
      return result
    }
    return permission
  }
  func requestAuthorization() async throws -> FeedbackAuthorization {
    authorizationRequests += 1
    if delayPermission { return await withCheckedContinuation { permissionGate = $0 } }
    return permission
  }
  func send(_ notice: FeedbackNotice) async throws {
    sendAttempts += 1
    if sendFails { throw InputError("Notification unavailable") }
    notices.append(notice)
    if delaySend { await withCheckedContinuation { sendGate = $0 } }
  }
  func cancel(_ ids: [UUID]) { cancelled += ids }
  func play(_ choice: FeedbackSound) throws {
    if soundFails { throw InputError("Sound unavailable") }
    played.append(choice)
  }
  func stop() { stops += 1 }
  func drain() async {
    for delivery in lastController?.pendingDeliveriesForTesting ?? [] { await delivery.value }
  }
}
