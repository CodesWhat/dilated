import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

private final class Calls: @unchecked Sendable {
  private let lock = NSLock()
  private var names: [String] = []
  func add(_ name: String) { lock.withLock { names.append(name) } }
  var all: [String] { lock.withLock { names } }
}

@MainActor private final class QuietAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}

@MainActor struct UISmokeIsolationTests {
  @Test func switchNeedsTheStateDirectory() {
    #expect(!UISmokeIsolation.isActive(environment: [:]))
    #expect(!UISmokeIsolation.isActive(environment: ["DILATED_UI_SMOKE": "1"]))
    #expect(
      !UISmokeIsolation.isActive(environment: ["DILATED_UI_SMOKE": "1", "DILATED_STATE_DIR": ""]))
    #expect(!UISmokeIsolation.isActive(environment: ["DILATED_STATE_DIR": "/tmp/x"]))
    #expect(
      !UISmokeIsolation.isActive(
        environment: ["DILATED_UI_SMOKE": "0", "DILATED_STATE_DIR": "/tmp/x"]))
    #expect(
      UISmokeIsolation.isActive(
        environment: ["DILATED_UI_SMOKE": "1", "DILATED_STATE_DIR": "/tmp/x"]))
  }

  @Test func fullSizeWindowCountsOnlyInsideASmokeRun() {
    let smoke = ["DILATED_UI_SMOKE": "1", "DILATED_STATE_DIR": "/tmp/x"]
    #expect(!UISmokeIsolation.isFullSize(environment: smoke))
    #expect(!UISmokeIsolation.isFullSize(environment: ["DILATED_UI_SMOKE_FULL_SIZE": "1"]))
    #expect(
      UISmokeIsolation.isFullSize(
        environment: smoke.merging(["DILATED_UI_SMOKE_FULL_SIZE": "1"]) { $1 }))
  }

  @Test func batteryAndStuckSleepCountOnlyInsideASmokeRun() {
    let smoke = ["DILATED_UI_SMOKE": "1", "DILATED_STATE_DIR": "/tmp/x"]
    let requested = [
      "DILATED_UI_SMOKE_BATTERY": "15", "DILATED_UI_SMOKE_STUCK_SLEEP": "1",
    ]
    let system = PowerState(onBattery: false, batteryPercent: 80)
    // Neither variable does anything alone, or with only one half of the smoke switch.
    for environment in [
      requested,
      requested.merging(["DILATED_UI_SMOKE": "1"]) { $1 },
      requested.merging(["DILATED_STATE_DIR": "/tmp/x"]) { $1 },
      requested.merging(["DILATED_UI_SMOKE": "0", "DILATED_STATE_DIR": "/tmp/x"]) { $1 },
    ] {
      #expect(UISmokeIsolation.power(environment: environment, system: { system })() == system)
      #expect(!UISmokeIsolation.isStuckSleep(environment: environment))
    }
    #expect(UISmokeIsolation.power(environment: smoke, system: { system })() == system)
    #expect(!UISmokeIsolation.isStuckSleep(environment: smoke))
    for invalid in ["", "low", "-1", "101"] {
      let environment = smoke.merging(["DILATED_UI_SMOKE_BATTERY": invalid]) { $1 }
      #expect(UISmokeIsolation.power(environment: environment, system: { system })() == system)
    }
    let active = smoke.merging(requested) { $1 }
    #expect(
      UISmokeIsolation.power(environment: active, system: { system })()
        == PowerState(onBattery: true, batteryPercent: 15))
    #expect(UISmokeIsolation.isStuckSleep(environment: active))
  }

  /// The files the German alert smoke tests seed, so a format change fails here and not only in CI's
  /// UI run.
  private func fixture(_ name: String) throws -> Data {
    try Data(
      contentsOf: URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("UITests/DilatedSmokeUITests/Fixtures/\(name)"))
  }

  private func stateDirectory(_ files: [String: Data]) throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    for (path, data) in files {
      let file = directory.appendingPathComponent(path)
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
      try data.write(to: file)
    }
    return directory
  }

  @Test func alertFixturesLoadAsTheSmokeTestsExpect() throws {
    let rules = try stateDirectory(["triggers.json": fixture("triggers.json")])
    defer { try? FileManager.default.removeItem(at: rules) }
    let loaded = try TriggerStore(directory: rules).load()
    #expect(loaded.map(\.name) == ["Smoke rule"])
    #expect(loaded.allSatisfy { !$0.enabled })

    let damaged = try stateDirectory([
      "triggers-v2.json": Data("damaged".utf8),
      "trigger-backups/triggers-v2-0000000000000001.json": fixture("trigger-backup.json"),
      "history-power.jsonl": Data("damaged\n".utf8),
    ])
    defer { try? FileManager.default.removeItem(at: damaged) }
    #expect(TriggerStore(directory: damaged).recovery()?.ruleCount == 1)
    #expect(try HistoryStore(directory: damaged).load().powerIssue != nil)
  }

  @Test func stuckSleepRaisesTheRestoreFailureAndBlocksQuitWithoutReachingTheSystem() async throws {
    let directory = try stateDirectory([
      "closed-lid-session.json": fixture("closed-lid-session.json")
    ])
    defer { try? FileManager.default.removeItem(at: directory) }
    let calls = Calls()
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: QuietAssertions(), onSystemCall: { calls.add($0) }, freshMac: false,
      stuckSleep: true)
    defer { model.shutdown() }
    var reasons: [String] = []
    model.onSleepRestoreFailed = { reasons.append($0) }
    model.begin()
    for _ in 0..<200 where reasons.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    let expected = ClosedLidPowerError.permissionUnavailable.localizedDescription
    #expect(reasons == [expected])
    #expect(model.quitNeedsRestore)
    let quit = await model.prepareToQuit(deadline: .seconds(60))
    #expect(!quit)
    #expect(model.quitFailure == expected)
    let reached = Set(calls.all)
    #expect(reached.contains("restore.run"))
    #expect(!reached.contains("admin.run"))
    #expect(!reached.contains("watchdog.launch"))
  }

  @MainActor private final class Counter { var value = 0 }

  private func launch(isolated: Bool, directory: URL, counter: Counter) -> AppModel {
    let migration = inertMigration(directory)
    return AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: QuietAssertions(), closedLid: inertClosedLid(),
      helperMigration: migration,
      closedLidPermission: readyPermissionModel(recovery: {
        counter.value += 1
        return .notChecked
      }), isolatedForUISmoke: isolated)
  }

  @Test func isolatedModelReachesNoSystemCommandThroughLaunchOrActivation() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let calls = Calls()
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: QuietAssertions(), onSystemCall: { calls.add($0) })
    defer { model.shutdown() }
    #expect(model.isolatedForUISmoke)
    #expect(!model.updater.isAvailable)
    model.begin()
    model.refreshClosedLidPermission()
    // The probe is asynchronous; wait for it to settle. Count yields rather than wall time: if
    // another suite stalls the main actor past a deadline, the queued refresh hasn't run yet,
    // and each yield here gives it the chance to.
    _ = try await stallTolerantWait(budget: .seconds(60), poll: .milliseconds(100)) {
      model.closedLidPermission.state == .notInstalled
    }
    // No tick loop, no admin prompt, no sleep change. The permission probe sees an empty system.
    let reached = Set(calls.all)
    #expect(!reached.contains("power.readback"))
    #expect(!reached.contains("power.set"))
    #expect(!reached.contains("admin.run"))
    #expect(model.closedLidPermission.state == .notInstalled)
    #expect(model.helperMigration.record == nil)
  }

  @Test func isolatedModelStartsNoLiveWatchdogAndRestoresThroughTheStandIn() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let calls = Calls()
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: QuietAssertions(), onSystemCall: { calls.add($0) },
      // Fixed readings, so the safety veto never depends on the host (CI VMs report none).
      closedLidEnvironment: {
        ClosedLidEnvironment(
          powerSource: .ac, batteryPercent: 100, thermal: .nominal, lidClosed: false)
      })
    defer { model.shutdown() }
    // The session guard launches the watchdog before it asks power to disable sleep, so a live
    // launcher would spawn a process here. The stand-in hears it; the isolated power refuses.
    await #expect(throws: (any Error).self) {
      try await model.closedLid.enable(policy: .init())
    }
    #expect(calls.all.contains("watchdog.launch"))
    await model.restoreNormalSleep()
    #expect(calls.all.contains("admin.run"))
    #expect(model.closedLidPermission.state != .ready)
  }

  @Test func isolatedModelRefusesPackagePreparation() async {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: QuietAssertions())
    defer { model.shutdown() }
    for action in [ControlAction.prepareUpdate, .prepareUninstall] {
      let response = await model.control(ControlRequest(action: action))
      #expect(!response.ok)
      #expect(response.code == "unavailable")
      #expect(response.appPID == nil)
    }
  }

  @Test func theRefusingPowerRunnerThrowsAndReports() async {
    let calls = Calls()
    let runner = IsolatedPowerRunner(onCall: { calls.add($0) })
    await #expect(throws: (any Error).self) { try await runner.run(.setSleepDisabled(false)) }
    #expect(calls.all == ["restore.run"])
  }

  @Test func normalStartupStillProbes() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let counter = Counter()
    let model = launch(isolated: false, directory: directory, counter: counter)
    defer { model.shutdown() }
    model.begin()
    _ = try await stallTolerantWait(poll: .milliseconds(100)) { counter.value != 0 }
    #expect(counter.value == 1)
  }
}
