import DilatedCore
import Foundation
import IOKit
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

  @Test func clearingADamagedLogResumesRecordingAndKeepsAwakeHistory() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    var engine = WakeEngine()
    var healthy = SessionHistory()
    let now = Date()
    try engine.start(source: .manual, label: "Build", now: now.addingTimeInterval(-60))
    healthy.receive(engine.takeHistoryEvents(), now: now.addingTimeInterval(-60))
    engine.stopAll(now: now)
    healthy.receive(engine.takeHistoryEvents(), now: now)
    try store.save(healthy, now: now)
    let powerFile = directory.appendingPathComponent("history-power.jsonl")
    let damaged = Data("malformed log\n".utf8)
    try damaged.write(to: powerFile)

    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: HistoryAssertions(), closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory))
    defer { model.shutdown() }
    model.settings.powerHistoryEnabled = true
    #expect(model.history.powerIssue != nil)
    model.capturePowerHistory(.wake) {
      Issue.record("Unexpected lookup")
      return .init()
    }
    model.refreshPower()
    #expect(model.history.powerEvents.isEmpty)
    #expect(try Data(contentsOf: powerFile) == damaged)
    let records = model.history.records
    #expect(records.map(\.label) == ["Build"])

    var changes = 0
    model.onChange = { changes += 1 }
    try model.clearDamagedPowerHistory()
    #expect(changes == 1)
    #expect(model.history.powerIssue == nil && model.history.records == records)
    #expect(try store.load().records == records)

    model.capturePowerHistory(.wake) { .init(sleep: nil, wake: "Lid Open") }
    model.refreshPower()
    let reloaded = try store.load()
    #expect(reloaded.powerIssue == nil && reloaded.records == records)
    #expect(reloaded.powerEvents.map(\.cause) == ["Lid Open"])
  }

  @Test func aClearThatCannotWriteThrowsAndKeepsTheIssue() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    // A folder at the log's path is unreadable as history and can't be overwritten.
    let powerFile = directory.appendingPathComponent("history-power.jsonl")
    try FileManager.default.createDirectory(at: powerFile, withIntermediateDirectories: true)
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: HistoryAssertions(), closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory))
    defer { model.shutdown() }
    let issue = try #require(model.history.powerIssue)
    var changes = 0
    model.onChange = { changes += 1 }
    #expect(throws: (any Error).self) { try model.clearDamagedPowerHistory() }
    #expect(model.history.powerIssue == issue && changes == 0)
  }

  @Test func currentCausesMatchThePowerManagementRegistry() throws {
    let causes = PowerHistoryCauses.current()
    let service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    try #require(service != 0)
    defer { IOObjectRelease(service) }
    var unmanaged: Unmanaged<CFMutableDictionary>?
    try #require(
      IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0)
        == KERN_SUCCESS)
    let properties = try #require(unmanaged?.takeRetainedValue() as? [String: Any])
    func text(_ key: String) -> String? {
      let value = (properties[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
      return value?.isEmpty == false ? value : nil
    }
    // A Mac that has never slept, like a fresh CI runner, has neither.
    #expect(causes.sleep == text("Last Sleep Reason"))
    #expect(causes.wake == text("Wake Reason") ?? text("Wake Type"))
  }
}
