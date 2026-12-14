import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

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

  @Test func isolatedStartupSkipsTheSystemProbes() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let counter = Counter()
    let model = launch(isolated: true, directory: directory, counter: counter)
    defer { model.shutdown() }
    model.begin()
    try await Task.sleep(for: .milliseconds(500))
    #expect(counter.value == 0)
    #expect(model.closedLidPermission.state == nil)
  }

  @Test func normalStartupStillProbes() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let counter = Counter()
    let model = launch(isolated: false, directory: directory, counter: counter)
    defer { model.shutdown() }
    model.begin()
    for _ in 0..<50 where counter.value == 0 { try await Task.sleep(for: .milliseconds(100)) }
    #expect(counter.value == 1)
  }
}

@MainActor private final class QuietAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}
