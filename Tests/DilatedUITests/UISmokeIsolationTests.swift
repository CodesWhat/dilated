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

#if MAS_CHANNEL
  @MainActor struct MASChannelUISmokeIsolationTests {
    @Test func isolatedModelReportsTheRestoreRunnerRefusal() async {
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let calls = Calls()
      let model = UISmokeIsolation.makeModel(
        endpoint: .init(stateDirectory: directory), power: { .init() },
        assertions: QuietAssertions(), onSystemCall: { calls.add($0) })
      defer { model.shutdown() }
      await model.restoreNormalSleep()
      #expect(calls.all == ["restore.run"])
      #expect(model.message == ClosedLidPowerError.permissionUnavailable.localizedDescription)
    }
  }
#else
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
      for _ in 0..<200 where model.closedLidPermission.state != .notInstalled {
        try await Task.sleep(for: .milliseconds(100))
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
      #expect(!calls.all.contains("script.beat"))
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

    @Test func theMASRestoreRunnerStandInRefusesAndReports() async {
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
      for _ in 0..<50 where counter.value == 0 { try await Task.sleep(for: .milliseconds(100)) }
      #expect(counter.value == 1)
    }
  }
#endif
