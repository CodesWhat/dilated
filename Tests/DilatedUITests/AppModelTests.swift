import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct AppModelTests {
  @Test func installationBlocksNewStartsButStillAcceptsStop() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.start(duration: 120)
    model.updater.updateWillRelaunch()
    model.start()
    #expect(model.engine.holds.count == 1)
    let blocked = await model.control(.init(action: .start, duration: 60))
    #expect(!blocked.ok)
    let stopped = await model.control(.init(action: .stopAll))
    #expect(stopped.ok)
    #expect(model.engine.holds.isEmpty)
    model.updater.updateFinished(error: nil)
    model.start(duration: 60)
    #expect(model.engine.holds.count == 1)
  }

  @Test(arguments: [(900, 3600), (3600, 900), (nil, 1800), (1800, nil)] as [(Double?, Double?)])
  func aPillChangesTheTimerInPlace(first: TimeInterval?, second: TimeInterval?) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    model.start(duration: first)
    let old = try #require(model.engine.holds.first)
    var published: [Int] = []
    model.onChange = { published.append(model.engine.holds.count) }
    model.replaceTimer(duration: second)
    #expect(published == [1])
    let hold = try #require(model.engine.holds.first)
    #expect(model.engine.holds.count == 1 && hold.id == old.id && hold.createdAt == old.createdAt)
    #expect(hold.label == (second == nil ? "Keep awake" : "Manual timer"))
    #expect(hold.expiry.map { $0.timeIntervalSince(hold.lengthStart).rounded() } == second)
  }

  @Test(arguments: [600, nil] as [Double?])
  func aShorterPillOnALowBatteryNeverAsks(first: TimeInterval?) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: true, batteryPercent: 15) })
    defer { model.shutdown() }
    model.settings.batteryFloor = 30
    model.start(duration: first, batteryOverride: true)
    let running = model.engine.holds.map(\.id)
    try #require(running.count == 1)
    var offers = 0
    model.onBatteryOverrideNeeded = { _ in offers += 1 }
    model.replaceTimer(duration: 60)
    #expect(offers == 0 && model.message == nil)
    #expect(model.engine.holds.map(\.id) == running)
    #expect(model.engine.holds.first?.batteryOverride == true)
    #expect(model.engine.holds.first?.expiry.map { $0.timeIntervalSinceNow <= 60 } == true)
  }

  @Test func aPillLeavesEveryOtherHoldRunning() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let transport = LocalClosedLidTransport(
      power: TimerLidPower(),
      environment: {
        .init(powerSource: .ac, batteryPercent: 100, thermal: .nominal, lidClosed: false)
      },
      tickInterval: .seconds(3600))
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      closedLid: ClosedLidController(transport: transport),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.runningApps = RunningAppSource(
      list: { [] }, isRunning: { _ in true }, observeTermination: { _, _ in {} })
    model.start(duration: 600)
    let lidHold = try #require(model.engine.holds.first?.id)
    try await model.setClosedLid(id: lidHold, enabled: true)
    model.startAppRun(
      .init(pid: 101, name: "Alpha", bundleID: "test.alpha", isRegular: true, isFrontmost: false))
    try model.startTapHold(label: "Widget")
    try model.startTapHold(label: "Control Center")
    model.automaticStart(label: "At launch")
    for action in [ControlAction.start, .lease, .runner] {
      #expect(await model.control(.init(action: action, duration: 60)).ok)
    }
    let kept = model.engine.holds.map(\.id)
    try #require(kept.count == 8)
    model.start(duration: 120)
    model.start()
    model.replaceTimer(duration: 1800)
    // The closed-lid timer takes the new length, the two extra timers stop and the rest stay.
    #expect(model.engine.holds.map(\.id) == kept)
    let changed = try #require(model.engine.holds.first { $0.id == lidHold })
    #expect(changed.label == "Manual timer" && changed.closedLid == true)
    #expect(changed.expiry.map { $0.timeIntervalSince(changed.lengthStart).rounded() } == 1800)
    #expect(model.engine.desiredState.closedLid)
  }

  @Test func applyPresetsSortsAndDedupesValidText() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(model.applyPresets(text: "60, 15, 15, 30"))
    #expect(model.settings.presets == [15, 30, 60])
    #expect(AppModel.presetsText(model.settings.presets) == "15, 30, 60")
  }

  @Test func applyPresetsResetsDefaultOnlyWhenItLeavesThePresets() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(model.applyPresets(text: "15, 30, 60"))
    model.settings.defaultMinutes = 30
    #expect(model.applyPresets(text: "30, 45"))
    #expect(model.settings.defaultMinutes == 30)
    #expect(model.applyPresets(text: "45, 90"))
    #expect(model.settings.defaultMinutes == 0)
  }

  @Test func applyPresetsRejectsInvalidTextWithoutChangingAnything() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(model.applyPresets(text: "15, 30, 60"))
    model.settings.defaultMinutes = 30
    let eleven = (1...11).map(String.init).joined(separator: ", ")
    for text in ["", "15, abc", "0", "10081", eleven] {
      model.message = nil
      #expect(!model.applyPresets(text: text), "\(text)")
      #expect(model.settings.presets == [15, 30, 60], "\(text)")
      #expect(model.settings.defaultMinutes == 30, "\(text)")
      #expect(model.message == "Use up to 10 durations between 1 and 10080 minutes.", "\(text)")
    }
  }

  @Test func successfulApplyClearsOnlyThePresetsError() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    #expect(!model.applyPresets(text: "abc"))
    #expect(model.message != nil)
    #expect(model.applyPresets(text: "15, 30"))
    #expect(model.message == nil)
    model.message = "Something else"
    #expect(model.applyPresets(text: "15, 45"))
    #expect(model.message == "Something else")
    #expect(!model.applyPresets(text: "abc"))
    model.clearPresetsError()
    #expect(model.message == nil)
  }

  @Test(arguments: [false, true])
  func presetSaveRetryClearsOnlyItsOwnFailure(replaceMessage: Bool) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer {
      model.shutdown()
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try? FileManager.default.removeItem(at: directory)
    }
    try #require(model.applyPresets(text: "15, 30, 60"))
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o500], ofItemAtPath: directory.path)
    try #require(!model.applyPresets(text: "10, 20"))
    #expect(model.settings.presets == [15, 30, 60])
    let failure = try #require(model.message)
    try #require(failure.hasPrefix("Couldn't save settings"))
    model.clearPresetsError()
    #expect(model.message == failure)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: directory.path)
    if replaceMessage { model.message = "Something else" }
    let expectedMessage = replaceMessage ? "Something else" : nil
    var lastNotification: String? = "No notification"
    model.onChange = { [weak model] in lastNotification = model?.message }
    try #require(model.applyPresets(text: "10, 20"))
    #expect(model.settings.presets == [10, 20])
    #expect(model.message == expectedMessage)
    #expect(lastNotification == expectedMessage)
  }

  @Test func presetRetryPreservesAnIdenticalErrorFromAnotherSettingsSave() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer {
      model.shutdown()
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: directory.path)
      try? FileManager.default.removeItem(at: directory)
    }
    try #require(model.applyPresets(text: "15, 30, 60"))
    let originalDefault = model.settings.defaultMinutes
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o500], ofItemAtPath: directory.path)
    try #require(!model.applyPresets(text: "10, 20"))
    let presetError = try #require(model.message)
    model.settings.defaultMinutes = 30
    try #require(model.message == presetError)
    try #require(model.settings.defaultMinutes == originalDefault)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o700], ofItemAtPath: directory.path)
    try #require(model.applyPresets(text: "10, 20"))
    #expect(model.message == presetError)
    #expect(model.settings.defaultMinutes == originalDefault)
    #expect(model.settings.presets == [10, 20])
  }

  @Test func plannedUpdateRestoresOnlyTimersWithTheirOriginalDeadlines() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let endpoint = SocketEndpoint(stateDirectory: directory)
    let model = AppModel(endpoint: endpoint, power: { PowerState() })
    defer { model.shutdown() }
    model.stopAll()
    model.start(duration: 120)
    model.start()
    let timer = try #require(model.engine.holds.first { $0.expiry != nil })
    #expect(await model.prepareToUpdate(deadline: .seconds(60)))
    model.shutdown()
    let restored = AppModel(endpoint: endpoint, power: { PowerState() })
    defer { restored.shutdown() }
    #expect(restored.engine.automationPaused)
    #expect(restored.engine.holds.count == 1)
    #expect(restored.engine.holds.first == timer)
  }

  @Test func stopPersistsAcrossModelsAndQuitDiscardsTimers() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let endpoint = SocketEndpoint(stateDirectory: directory)
    let model = AppModel(endpoint: endpoint, power: { PowerState() })
    defer { model.shutdown() }
    model.start(duration: 60)
    #expect(model.engine.holds.count == 1)
    model.stopAll()
    model.start(duration: 120)
    #expect(model.engine.automationPaused)
    let restored = AppModel(endpoint: endpoint, power: { PowerState() })
    defer { restored.shutdown() }
    #expect(restored.engine.automationPaused)
    #expect(restored.engine.holds.count == 1)
    let paused = await restored.control(ControlRequest(action: .start))
    #expect(!paused.ok)
    restored.resumeAutomation()
    let resumed = await restored.control(ControlRequest(action: .lease, duration: 30))
    #expect(resumed.ok)
    restored.shutdown()
    let afterQuit = AppModel(endpoint: endpoint, power: { PowerState() })
    defer { afterQuit.shutdown() }
    #expect(afterQuit.engine.holds.isEmpty)
  }
  @Test func controlReportsNativeAssertionFailure() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: UnavailableAssertions())
    defer { model.shutdown() }
    let response = await model.control(ControlRequest(action: .start, duration: 60))
    #expect(!response.ok)
    #expect(response.code == "systemFailure")
    #expect(response.id == nil)
    #expect(model.engine.holds.isEmpty)
    #expect(model.message?.contains("Power management unavailable") == true)
  }
  @Test func assertionRefreshUsesMonotonicClockNotWallClock() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let counter = CountingAssertions()
    var clock: TimeInterval = 1000
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: counter, leavingClock: { clock })
    defer { model.shutdown() }
    model.start(duration: 3600)
    let baseline = counter.calls
    clock += 10
    model.tick()
    #expect(counter.calls == baseline)
    clock += 10
    model.tick()
    #expect(counter.calls == baseline + 1)
  }
  @Test func quietIndefiniteHoldTicksEveryTwentySecondsAndStillRenews() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let counter = CountingAssertions()
    var clock: TimeInterval = 1000
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: counter, leavingClock: { clock })
    defer { model.shutdown() }
    model.start()
    #expect(model.nextTickInterval() == 20)
    #expect(model.scheduledTickInterval == 20)
    let baseline = counter.calls
    clock += 12
    #expect(model.nextTickInterval() == 8)
    model.tick()
    #expect(counter.calls == baseline)
    let checkpoint = Date().addingTimeInterval(-60)
    model.lastHistoryCheckpoint = checkpoint
    clock += 8
    model.tick()
    #expect(counter.calls == baseline + 1)
    #expect(model.lastHistoryCheckpoint > checkpoint)
    #expect(model.nextTickInterval() == 20)
  }

  @Test func maintenanceTickAlwaysSchedulesItsSuccessor() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let counter = CountingAssertions()
    var clock: TimeInterval = 1000
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: counter, leavingClock: { clock })
    defer { model.shutdown() }
    model.start()
    for _ in 0..<4 {
      let fired = try #require(model.timer)
      #expect(fired.timeInterval == 0)
      let before = counter.calls
      clock += AppModel.maintenanceInterval
      // The same path the run loop takes: the callback runs while the one-shot timer is still valid.
      fired.fire()
      #expect(counter.calls == before + 1)
      let successor = try #require(model.timer)
      #expect(successor !== fired)
      #expect(successor.isValid)
      #expect(successor.fireDate > Date())
      #expect(model.scheduledTickInterval == 20)
    }
  }

  @Test func rescheduleReplacesAOneShotTimerWhoseFireDateHasPassed() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: CountingAssertions(), leavingClock: { 1000 })
    defer { model.shutdown() }
    model.start()
    let stale = try #require(model.timer)
    stale.fireDate = Date().addingTimeInterval(-1)
    model.tick()
    let replacement = try #require(model.timer)
    #expect(replacement !== stale)
    #expect(replacement.fireDate > Date())
  }

  @Test func overdueMaintenanceRetriesEverySecond() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var clock: TimeInterval = 1000
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: CountingAssertions(), leavingClock: { clock })
    defer { model.shutdown() }
    model.start()
    clock += 45
    #expect(model.nextTickInterval() == 1)
  }

  @Test func timedHoldForcesPerSecondTicksAndStartingOneFromQuietReturnsToOneSecond() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: CountingAssertions(), leavingClock: { 1000 })
    defer { model.shutdown() }
    model.start()
    #expect(model.scheduledTickInterval == 20)
    model.start(duration: 600)
    #expect(model.nextTickInterval() == 1)
    #expect(model.scheduledTickInterval == 1)
    model.stopAll()
    #expect(model.scheduledTickInterval == nil)
  }

  @Test func settingsWindowForcesPerSecondTicksWhileOpen() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: CountingAssertions(), leavingClock: { 1000 })
    defer { model.shutdown() }
    model.start()
    #expect(model.scheduledTickInterval == 20)
    model.settingsWindowOpen = true
    #expect(model.nextTickInterval() == 1)
    #expect(model.scheduledTickInterval == 1)
    model.settingsWindowOpen = false
    #expect(model.nextTickInterval() == 20)
    #expect(model.scheduledTickInterval == 20)
  }

  @Test func countdownOnlyForcesPerSecondTicksWhenAHoldCanCountDown() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: CountingAssertions(), leavingClock: { 1000 })
    defer { model.shutdown() }
    model.settings.countdown = true
    model.start()
    // The menu bar shows a fixed infinity sign for an indefinite hold, so nothing changes per second.
    #expect(model.nextTickInterval() == 20)
    model.start(duration: 600)
    #expect(model.nextTickInterval() == 1)
  }

  @Test func pendingLeavingActionForcesPerSecondTicks() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() },
      assertions: CountingAssertions(), leavingClock: { 1000 })
    defer { model.shutdown() }
    model.start()
    try model.leaveWhenIdle()
    #expect(model.nextTickInterval() == 1)
    #expect(model.scheduledTickInterval == 1)
    model.cancelLeaving()
    #expect(model.nextTickInterval() == 20)
  }

  @Test func partialSettingsKeepNewDefaults() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try Data(#"{"onboardingComplete":true,"glyph":"can"}"#.utf8).write(
      to: directory.appendingPathComponent("settings.json"))
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() })
    defer { model.shutdown() }
    #expect(model.settings.onboardingComplete)
    #expect(model.settings.glyph == .can)
    #expect(model.settings.allowDisplaySleep)
    #expect(model.message == nil)
  }
  @Test func freshDefaultsAndCorruptStateAreVisible() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() })
    #expect(model.settings.defaultMinutes == 0)
    #expect(model.settings.allowDisplaySleep)
    model.shutdown()
    try Data("broken".utf8).write(to: StateStore(directory: directory).file)
    let corrupt = AppModel(
      endpoint: SocketEndpoint(stateDirectory: directory), power: { PowerState() })
    defer { corrupt.shutdown() }
    #expect(corrupt.engine.automationPaused)
    #expect(corrupt.message != nil)
  }
  @Test func unreadableSettingsDoNotRestoreTimersWithoutTheirSafetyPreferences() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var saved = WakeEngine()
    try saved.start(source: .manual, label: "Saved timer", duration: 600)
    try StateStore(directory: directory).save(saved.snapshot)
    let file = directory.appendingPathComponent("settings.json")
    let original = Data(#"{"batteryFloor":30,"glyph":"#.utf8)
    try original.write(to: file)
    let model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: { .init(onBattery: true, batteryPercent: 15) })
    defer { model.shutdown() }
    #expect(model.engine.holds.isEmpty)
    #expect(model.engine.automationPaused)
    #expect(model.attention != nil)
    #expect(try Data(contentsOf: file) == original)
  }
  @Test func unreadableSettingsBlockStartsAndChangesButStillAcceptStop() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("settings.json")
    let original = Data("broken".utf8)
    try original.write(to: file)
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: RecoveryAssertions(), closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory),
      closedLidPermission: readyPermissionModel())
    defer { model.shutdown() }
    model.begin()
    model.start(duration: 60, batteryOverride: true)
    model.automaticStart(label: "At launch")
    model.resumeAutomation()
    model.settings.batteryFloor = 10
    #expect(model.settings.batteryFloor == 0)
    for origin in [ControlOrigin.commandLine, .url, .shortcut] {
      for action in [ControlAction.start, .lease, .runner, .renew, .toggle, .helperSetup] {
        let response = await model.control(.init(action: action, duration: 60), origin: origin)
        #expect(!response.ok)
        #expect(response.code == "settingsRecovery")
      }
    }
    for action in [ControlAction.status, .stopAll] {
      #expect(await model.control(.init(action: action)).ok)
    }
    let status = await model.control(.init(action: .status))
    #expect(status.message == model.attention)
    await #expect(throws: (any Error).self) {
      try await model.startScript(.init(duration: 60))
    }
    model.message = "Couldn't reset closed-lid."
    #expect(model.attention == model.message)
    model.stopAll()
    #expect(model.engine.holds.isEmpty && model.engine.automationPaused)
    #expect(model.attention?.contains("settings") == true)
    #expect(try Data(contentsOf: file) == original)
    let persisted = try StateStore(directory: directory).load()
    #expect(persisted.holds.isEmpty && persisted.automationPaused)
  }
  @Test func repeatedAfterWakeStartsKeepOneIndefiniteHold() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: RecoveryAssertions())
    defer { model.shutdown() }
    model.settings.defaultMinutes = 0
    model.automaticStart(label: "After wake")
    model.automaticStart(label: "After wake")
    #expect(model.engine.holds.filter { $0.label == "After wake" }.count == 1)
    #expect(model.engine.holds.count == 1)
  }

  @Test func repeatedAfterWakeStartsKeepOneTimedHoldAndRestartItsDeadline() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: RecoveryAssertions())
    defer { model.shutdown() }
    model.settings.defaultMinutes = 30
    model.automaticStart(label: "After wake")
    let first = try #require(model.engine.holds.first)
    model.automaticStart(label: "After wake")
    #expect(model.engine.holds.count == 1)
    let second = try #require(model.engine.holds.first)
    #expect(second.id == first.id)
    #expect(try #require(second.expiry) >= #require(first.expiry))
  }

  @Test func automaticAfterWakeLeavesAUserCLIHoldWithTheSameLabelAlone() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var previous = WakeEngine()
    let user = try previous.start(source: .cli, label: "After wake", duration: 900)
    try StateStore(directory: directory).save(previous.snapshot)
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: RecoveryAssertions())
    defer { model.shutdown() }
    model.settings.defaultMinutes = 0
    model.automaticStart(label: "After wake")
    model.automaticStart(label: "After wake")
    #expect(model.engine.holds.count == 2)
    let kept = try #require(model.engine.holds.first { $0.id == user.id })
    #expect(kept.expiry == user.expiry && kept.automatic == nil)
    #expect(model.engine.holds.filter { $0.automatic == true }.count == 1)
  }

  @Test func launchStartRefreshesARestoredAtLaunchTimer() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var previous = WakeEngine()
    let restored = try previous.start(
      source: .cli, label: "At launch", duration: 600, automatic: true)
    try StateStore(directory: directory).save(previous.snapshot)
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: RecoveryAssertions())
    defer { model.shutdown() }
    #expect(model.engine.holds.map(\.id) == [restored.id])
    model.settings.defaultMinutes = 30
    model.automaticStart(label: "At launch")
    #expect(model.engine.holds.map(\.id) == [restored.id])
    let expiry = try #require(model.engine.holds.first?.expiry)
    #expect(expiry > Date().addingTimeInterval(600))
  }

  @Test func settingsResetPreservesOriginalAndLeavesAutomationPaused() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("settings.json")
    let original = Data("broken".utf8)
    try original.write(to: file)
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: RecoveryAssertions())
    defer { model.shutdown() }
    let backup = try model.resetUnreadableSettings()
    #expect(try Data(contentsOf: backup) == original)
    let attributes = try FileManager.default.attributesOfItem(atPath: backup.path)
    #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
    #expect(
      try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: file)) == AppSettings())
    #expect(model.settingsRecoveryIssue == nil && model.attention == nil)
    #expect(model.engine.holds.isEmpty && model.engine.automationPaused)
    let persisted = try StateStore(directory: directory).load()
    #expect(persisted.holds.isEmpty && persisted.automationPaused)
    model.start(duration: 60)
    #expect(model.engine.holds.count == 1 && model.engine.automationPaused)
  }
  @Test func settingsResetFailurePreservesOriginalAndRecoveryGate() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("settings.json")
    let original = Data("broken".utf8)
    try original.write(to: file)
    try Data("occupied".utf8).write(to: directory.appendingPathComponent("recovery"))
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: RecoveryAssertions())
    defer { model.shutdown() }
    #expect(throws: (any Error).self) { try model.resetUnreadableSettings() }
    #expect(model.settingsRecoveryIssue != nil)
    model.start(duration: 60)
    model.resumeAutomation()
    #expect(model.engine.holds.isEmpty && model.engine.automationPaused)
    #expect(try Data(contentsOf: file) == original)
  }
  @Test func settingsResetCannotPublishDefaultsBeforePersistingThePause() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("settings.json")
    let original = Data("broken".utf8)
    try original.write(to: file)
    try FileManager.default.createDirectory(
      at: StateStore(directory: directory).file, withIntermediateDirectories: true)
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: RecoveryAssertions())
    defer { model.shutdown() }
    #expect(throws: (any Error).self) { try model.resetUnreadableSettings() }
    #expect(model.settingsRecoveryIssue != nil)
    #expect(try Data(contentsOf: file) == original)
    let backups = try FileManager.default.contentsOfDirectory(
      at: directory.appendingPathComponent("recovery"), includingPropertiesForKeys: nil)
    #expect(backups.count == 1)
    #expect(try Data(contentsOf: #require(backups.first)) == original)
  }
}

private actor TimerLidPower: ClosedLidPowerControlling {
  private var disabled = false
  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    self.disabled = disabled
    return await readback()
  }
  func readback() async -> ClosedLidReadback {
    .init(effectiveDisabled: disabled, storedDisabled: disabled)
  }
  func sleep() async throws {}
}

@MainActor private final class RecoveryAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}

@MainActor private final class UnavailableAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {
    throw NSError(
      domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Power management unavailable"]
    )
  }
  func releaseAll() {}
}

@MainActor private final class CountingAssertions: AssertionControlling {
  var calls = 0
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws { calls += 1 }
  func releaseAll() {}
}
