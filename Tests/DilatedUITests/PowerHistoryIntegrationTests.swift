import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor private final class HistoryAssertions: AssertionControlling {
  var activeTypes: Set<String> = []
  func synchronize(holds: [Hold], now: Date) throws {
    activeTypes = holds.isEmpty ? [] : ["PreventUserIdleSystemSleep"]
  }
  func releaseAll() { activeTypes.removeAll() }
}

@MainActor struct PowerHistoryIntegrationTests {
  @Test func sleepCapturesBeforeStopAndWakePairsOnlyOnce() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: HistoryAssertions(), closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory))
    defer { model.shutdown() }
    model.settings.powerHistoryEnabled = true
    model.settings.stopOnSystemSleep = true
    model.start(duration: 600)
    let label = try #require(model.engine.holds.first?.label)
    model.handleSystemTransition(.sleep)
    #expect(model.engine.holds.isEmpty)
    let store = HistoryStore(directory: directory)
    let sleep = try #require(store.load().powerEvents.first)
    #expect(sleep.kind == .sleep && sleep.cause == nil)
    #expect(sleep.holdLabels == [label])
    #expect(sleep.assertionTypes == ["PreventUserIdleSystemSleep"])
    model.capturePowerHistory(.wake) { .init(sleep: "Clamshell Sleep", wake: "Lid Open") }
    model.refreshPower()
    model.capturePowerHistory(.wake) { .init(sleep: "Other", wake: nil) }
    model.refreshPower()
    let events = try store.load().powerEvents
    #expect(events.map(\.cause) == ["Clamshell Sleep", "Lid Open", nil])
    #expect(events.last?.holdLabels == [] && events.last?.assertionTypes == [])
    model.clearHistory()
    #expect(try store.load().powerEvents.isEmpty)
  }

  @Test func disabledRecordingNeverRequestsCauses() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: HistoryAssertions(), closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory))
    defer { model.shutdown() }
    #expect(!model.settings.powerHistoryEnabled)
    for enabled in [true, false] {
      model.settings.historyEnabled = enabled
      model.settings.powerHistoryEnabled = !enabled
      model.handleSystemTransition(.sleep)
      model.capturePowerHistory(.wake) {
        Issue.record("Unexpected lookup")
        return .init()
      }
      model.refreshPower()
    }
    #expect(model.history.powerEvents.isEmpty)
    #expect(try HistoryStore(directory: directory).load().powerEvents.isEmpty)
  }
}
