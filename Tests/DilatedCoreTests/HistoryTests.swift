import Foundation
import Testing

@testable import DilatedCore

struct HistoryTests {
  private let origin = Date(timeIntervalSince1970: 1_790_000_000)

  @Test func enginePreservesTheActualEndCauseForEachHold() throws {
    var engine = WakeEngine()
    let first = try engine.start(source: .manual, label: "Timer", duration: 10, now: origin)
    engine.tick(now: origin.addingTimeInterval(12))
    let second = try engine.start(source: .cli, label: "Build", now: origin.addingTimeInterval(12))
    engine.updatePower(.init(lowPowerMode: true), now: origin.addingTimeInterval(15))
    let events = engine.takeHistoryEvents()
    #expect(events.count == 4)
    #expect(events[1].hold.id == first.id && events[1].endReason == .expired)
    #expect(events[1].at == origin.addingTimeInterval(10))
    #expect(events[3].hold.id == second.id && events[3].endReason == .lowPowerMode)
    #expect(engine.takeHistoryEvents().isEmpty)
  }

  @Test func overlappingHoldsCountTheirUnionOnce() throws {
    var engine = WakeEngine()
    var history = SessionHistory()
    let first = try engine.start(source: .manual, label: "A", now: origin)
    history.receive(engine.takeHistoryEvents(), now: origin)
    let second = try engine.start(source: .cli, label: "B", now: origin.addingTimeInterval(10))
    history.receive(engine.takeHistoryEvents(), now: origin.addingTimeInterval(10))
    engine.stop(id: first.id, now: origin.addingTimeInterval(20))
    history.receive(engine.takeHistoryEvents(), now: origin.addingTimeInterval(20))
    engine.stop(id: second.id, now: origin.addingTimeInterval(30))
    history.receive(engine.takeHistoryEvents(), now: origin.addingTimeInterval(30))
    #expect(history.records.count == 2)
    #expect(history.statistics(now: origin.addingTimeInterval(40)).awakeSeconds == 30)
    #expect(history.records.reduce(0) { $0 + $1.duration } == 40)
    #expect(history.records.allSatisfy { $0.endReason == .stopped })
  }

  @Test func interruptedHistoryEndsAtTheLastCheckpointAndRestorationStartsANewSegment() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    var engine = WakeEngine()
    var history = SessionHistory()
    let hold = try engine.start(source: .manual, label: "Timer", duration: 120, now: origin)
    history.receive(engine.takeHistoryEvents(), now: origin)
    history.checkpoint(at: origin.addingTimeInterval(20))
    try store.save(history, now: origin.addingTimeInterval(20))
    var loaded = try store.load(now: origin.addingTimeInterval(100))
    #expect(loaded.active.isEmpty)
    #expect(loaded.records.count == 1)
    #expect(loaded.records[0].endReason == .interrupted)
    #expect(loaded.records[0].duration == 20)
    var restored = WakeEngine(snapshot: engine.snapshot, now: origin.addingTimeInterval(100))
    loaded.receive(restored.takeHistoryEvents(), now: origin.addingTimeInterval(100))
    #expect(loaded.active.count == 1)
    #expect(loaded.active[0].holdID == hold.id)
    #expect(loaded.active[0].startedAt == origin.addingTimeInterval(100))
    #expect(loaded.statistics(now: origin.addingTimeInterval(110)).awakeSeconds == 30)
  }

  @Test func retentionAndFileSizeStayBoundedWithoutTruncatingJson() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory, maximumRecords: 3, maximumBytes: 1600)
    var engine = WakeEngine()
    var history = SessionHistory()
    for index in 0..<12 {
      let now = origin.addingTimeInterval(Double(index * 10))
      try engine.start(source: .manual, label: String(repeating: "a", count: 200), now: now)
      engine.stopAll(now: now.addingTimeInterval(5))
      history.receive(engine.takeHistoryEvents(), now: now.addingTimeInterval(5))
    }
    try store.save(history, now: origin.addingTimeInterval(200))
    let file = directory.appendingPathComponent("history.jsonl")
    #expect(try Data(contentsOf: file).count <= 1600)
    let loaded = try store.load(now: origin.addingTimeInterval(200))
    #expect(loaded.records.count <= 3 && !loaded.records.isEmpty)
    #expect(loaded.records.last?.label == String(repeating: "a", count: 200))
    #expect(
      try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        == 0o600)
    let expired = try store.load(now: origin.addingTimeInterval(31 * 86400))
    #expect(expired.records.isEmpty)
  }

  @Test func activeCheckpointsStayBoundedDuringUnusualConcurrentUse() throws {
    var engine = WakeEngine()
    var history = SessionHistory()
    for index in 0..<1030 {
      try engine.start(source: .manual, label: "Reason \(index)", now: origin)
      history.receive(engine.takeHistoryEvents(), now: origin)
    }
    #expect(history.active.count == 1024)
    #expect(engine.holds.count == 1030)
  }

  @Test func recoveryKeepsOneRecordWhenTwoUnfinishedEntriesShareAnID() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var engine = WakeEngine()
    var history = SessionHistory()
    try engine.start(source: .manual, label: "A", now: origin)
    history.receive(engine.takeHistoryEvents(), now: origin)
    var older = history.active[0]
    var newer = older
    older.lastObservedAt = origin.addingTimeInterval(10)
    newer.lastObservedAt = origin.addingTimeInterval(50)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try JSONEncoder().encode([newer, older]).write(
      to: directory.appendingPathComponent("history-active.json"))
    let store = HistoryStore(directory: directory)
    let loaded = try store.load(now: origin.addingTimeInterval(60))
    #expect(loaded.records.count == 1)
    #expect(loaded.records[0].lastObservedAt == origin.addingTimeInterval(50))
    #expect(loaded.records[0].endReason == .interrupted)
    try store.save(loaded, now: origin.addingTimeInterval(60))
    #expect(try store.load(now: origin.addingTimeInterval(60)).records.count == 1)
  }

  @Test func completedFileCannotContainAnUnfinishedRecord() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var engine = WakeEngine()
    var history = SessionHistory()
    try engine.start(source: .manual, label: "A", now: origin)
    history.receive(engine.takeHistoryEvents(), now: origin)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var data = try JSONEncoder().encode(history.active[0])
    data.append(10)
    try data.write(to: directory.appendingPathComponent("history.jsonl"))
    #expect(throws: (any Error).self) { try HistoryStore(directory: directory).load(now: origin) }
  }

  /// A newer build can write an end reason this one doesn't know, then be downgraded.
  @Test func anUnknownEndReasonLoadsAndSurvivesASave() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    let file = directory.appendingPathComponent("history.jsonl")
    try writeHistory(endReason: #""fromALaterBuild""#, to: store)

    let loaded = try store.load(now: origin)
    #expect(loaded.records.count == 1)
    #expect(loaded.records.first?.endReason?.title == "Ended")

    try store.save(loaded, now: origin)
    let saved = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    #expect(saved.contains(#""endReason":"fromALaterBuild""#))
    #expect(try store.load(now: origin).records == loaded.records)
    let export = String(decoding: try store.export(loaded, now: origin), as: UTF8.self)
    #expect(export.contains(#""endReason" : "fromALaterBuild""#))
  }

  @Test(arguments: ["7", "true", #"["stopped"]"#, "null"])
  func anEndReasonThatIsNotAStringStillFails(value: String) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    // `null` is a finished record with no reason, which was never valid.
    try writeHistory(endReason: value, to: store)
    #expect(throws: (any Error).self) { try store.load(now: origin) }
  }

  /// Saves one stopped hold, then puts `endReason` where the file says `"stopped"`.
  private func writeHistory(endReason: String, to store: HistoryStore) throws {
    var engine = WakeEngine()
    var history = SessionHistory()
    let hold = try engine.start(source: .manual, label: "A", now: origin)
    engine.stop(id: hold.id, now: origin)
    history.receive(engine.takeHistoryEvents(), now: origin)
    try store.save(history, now: origin)
    let file = store.directory.appendingPathComponent("history.jsonl")
    let text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    let known = #""endReason":"stopped""#
    try #require(text.contains(known))
    try Data(text.replacingOccurrences(of: known, with: #""endReason":\#(endReason)"#).utf8)
      .write(to: file)
  }

  @Test(
    .timeLimit(.minutes(1)),
    arguments: ["history.jsonl", "history-active.json", "history-power.jsonl"])
  func aFifoAtAHistoryPathIsReportedWithoutBlocking(name: String) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    #expect(
      (try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true))
        != nil)
    #expect(mkfifo(directory.appendingPathComponent(name).path, 0o600) == 0)
    // A blocked open would never return, so the load runs on a dedicated thread (not the shared pool) and is waited on.
    let finished = DispatchSemaphore(value: 0)
    let reported = LoadFailure()
    let loader = Thread {
      do {
        let history = try HistoryStore(directory: directory).load(now: Date())
        // A power log failure gets reported on History itself.
        if name == "history-power.jsonl", history.powerIssue != nil { reported.set() }
      } catch {
        if name != "history-power.jsonl" { reported.set() }
      }
      finished.signal()
    }
    loader.start()
    #expect(finished.wait(timeout: .now() + 30) == .success, "The load blocked on a FIFO.")
    #expect(reported.value)
  }

  @Test func exportIncludesReasonsAndClearDoesNotFabricateNewStarts() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    var engine = WakeEngine()
    var history = SessionHistory()
    let hold = try engine.start(source: .trigger, label: "Editor", now: origin)
    history.receive(engine.takeHistoryEvents(), now: origin)
    history.clear(at: origin.addingTimeInterval(10))
    #expect(history.records.isEmpty)
    #expect(history.statistics(now: origin.addingTimeInterval(12)).awakeSeconds == 2)
    engine.stop(id: hold.id, reason: .conditionEnded, now: origin.addingTimeInterval(20))
    history.receive(engine.takeHistoryEvents(), now: origin.addingTimeInterval(20))
    let data = try store.export(history, now: origin.addingTimeInterval(20))
    let document = try JSONSerialization.jsonObject(with: data) as? [String: Any]
    #expect(document?["scope"] as? String == "App-managed awake reasons")
    #expect(String(decoding: data, as: UTF8.self).contains("conditionEnded"))
    #expect(history.records[0].duration == 10)
  }

  @Test func sleepAndWakeFixtureRetainsCausesAndAssertionSnapshots() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let store = HistoryStore(directory: directory)
    #expect(try store.load(now: origin).powerEvents.isEmpty)

    let powerFile = directory.appendingPathComponent("history-power.jsonl")
    let fixture = """
      {"id":"00000000-0000-4000-8000-000000000001","kind":"sleep","at":811692800,"assertionTypes":["PreventUserIdleSystemSleep"],"holdLabels":["Build"]}
      {"id":"00000000-0000-4000-8000-000000000002","kind":"wake","at":811692810,"cause":"LidOpen","assertionTypes":[],"holdLabels":[]}
      """
    try Data(fixture.utf8).write(to: powerFile)
    let now = origin.addingTimeInterval(20)
    var history = try store.load(now: now)
    let sleep = try #require(history.powerEvents.first)
    #expect(history.powerEvents.map(\.kind) == [.sleep, .wake])
    #expect(history.powerEvents.last?.cause == "LidOpen")
    #expect(sleep.at == origin)
    #expect(sleep.assertionTypes == ["PreventUserIdleSystemSleep"] && sleep.holdLabels == ["Build"])
    #expect(sleep.cause == nil)
    let wrongTime = history.setSleepCause(at: origin.addingTimeInterval(10), cause: "Lid Close")
    let updated = history.setSleepCause(at: origin, cause: "Lid Close")
    let duplicate = history.setSleepCause(at: origin, cause: "Lid Close")
    #expect(!wrongTime && updated && !duplicate)
    history.recordPowerEvent(sleep)
    try store.save(history, now: now)

    let reloaded = try store.load(now: now)
    #expect(reloaded.powerEvents == history.powerEvents)
    #expect(reloaded.powerEvents.count == 2 && reloaded.powerEvents.first?.cause == "Lid Close")
    #expect(reloaded.statistics(now: now).awakeSeconds == 0)
    let export =
      try JSONSerialization.jsonObject(with: store.export(reloaded, now: now))
      as? [String: Any]
    let exportedPower = try #require(export?["powerEvents"] as? [[String: Any]])
    #expect(exportedPower.first?["cause"] as? String == "Lid Close")
    #expect(exportedPower.first?["assertionTypes"] as? [String] == ["PreventUserIdleSystemSleep"])
    #expect(try store.load(now: now.addingTimeInterval(31 * 86400)).powerEvents.isEmpty)
    history.clear(at: now)
    try store.save(history, now: now)
    #expect(try store.load(now: now).powerEvents.isEmpty)
  }

  @Test func powerHistoryCompactionKeepsTheNewestCompleteRecords() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory, maximumRecords: 3, maximumBytes: 1024)
    var history = SessionHistory()
    for index in 0..<12 {
      history.recordPowerEvent(
        .init(
          kind: .wake, at: origin.addingTimeInterval(Double(index)),
          cause: String(repeating: "a", count: 200), assertionTypes: ["PreventUserIdleSystemSleep"],
          holdLabels: [String(repeating: "b", count: 200)]))
    }
    let now = origin.addingTimeInterval(20)
    let saved = try store.save(history, now: now)
    #expect(saved.powerEvents.count == 1)
    #expect(saved.powerEvents.last?.at == origin.addingTimeInterval(11))
    #expect(try store.load(now: now).powerEvents == saved.powerEvents)
  }

  @Test func failedPowerWriteStillCheckpointsActiveHoldsAndCanRetry() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    let powerFile = directory.appendingPathComponent("history-power.jsonl")
    var history = try store.load(now: origin)
    var engine = WakeEngine()
    try engine.start(source: .manual, label: "Build", now: origin)
    history.receive(engine.takeHistoryEvents(), now: origin)
    history.recordPowerEvent(.init(kind: .sleep, at: origin, cause: nil, assertionTypes: []))
    try FileManager.default.createDirectory(at: powerFile, withIntermediateDirectories: true)
    #expect(throws: (any Error).self) { try store.save(history, now: origin) }
    let recovered = try store.load(now: origin)
    #expect(recovered.records.first?.label == "Build")
    #expect(recovered.powerIssue != nil)
    try FileManager.default.removeItem(at: powerFile)
    try store.save(history, now: origin)
    #expect(try store.load(now: origin).powerEvents == history.powerEvents)
  }

  @Test(arguments: [Data("malformed log\n".utf8), Data(repeating: 0x20, count: 2049)])
  func aDamagedPowerLogLeavesAwakeHistoryUsable(unreadable: Data) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory, maximumBytes: 2048)
    let now = origin.addingTimeInterval(20)
    var engine = WakeEngine()
    var healthy = SessionHistory()
    try engine.start(source: .manual, label: "Build", now: origin)
    healthy.receive(engine.takeHistoryEvents(), now: origin)
    engine.stopAll(now: now)
    healthy.receive(engine.takeHistoryEvents(), now: now)
    try store.save(healthy, now: now)

    let powerFile = directory.appendingPathComponent("history-power.jsonl")
    try unreadable.write(to: powerFile)
    var loaded = try store.load(now: now)
    #expect(loaded.records == healthy.records)
    #expect(loaded.powerEvents.isEmpty && loaded.powerIssue != nil)
    let event = PowerHistoryRecord(kind: .wake, at: now, cause: "LidOpen", assertionTypes: [])
    loaded.recordPowerEvent(event)
    #expect(loaded.powerEvents.isEmpty)
    let updated = loaded.setSleepCause(at: now, cause: "Lid Close")
    #expect(!updated)

    engine.resumeAutomation()
    try engine.start(source: .cli, label: "Tests", now: now)
    loaded.receive(engine.takeHistoryEvents(), now: now)
    loaded = try store.save(loaded, now: now)
    #expect(try Data(contentsOf: powerFile) == unreadable)
    #expect(loaded.active.first?.label == "Tests")
    let document =
      try JSONSerialization.jsonObject(with: store.export(loaded, now: now))
      as? [String: Any]
    #expect(document?["powerHistoryUnreadable"] as? Bool == true)
    #expect((document?["completed"] as? [[String: Any]])?.first?["label"] as? String == "Build")

    try store.clearPowerHistory(&loaded)
    #expect(loaded.powerIssue == nil)
    #expect(loaded.records == healthy.records && loaded.powerEvents.isEmpty)
    #expect(try Data(contentsOf: powerFile).isEmpty)
    loaded.recordPowerEvent(event)
    try store.save(loaded, now: now)
    #expect(try store.load(now: now).powerEvents == [event])
  }

  @Test(arguments: [
    // Two events sharing one ID.
    [
      #"{"id":"00000000-0000-4000-8000-000000000001","kind":"wake","at":811692800,"assertionTypes":[],"holdLabels":[]}"#,
      #"{"id":"00000000-0000-4000-8000-000000000001","kind":"sleep","at":811692810,"assertionTypes":[],"holdLabels":[]}"#,
    ],
    // A field that decodes but breaks the record's limits.
    [
      #"{"id":"00000000-0000-4000-8000-000000000001","kind":"wake","at":811692800,"assertionTypes":[""],"holdLabels":[]}"#
    ],
  ])
  func wellFormedButInvalidPowerEventsAreReportedWithoutLosingAwakeHistory(
    lines: [String]
  ) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = HistoryStore(directory: directory)
    var engine = WakeEngine()
    var healthy = SessionHistory()
    try engine.start(source: .manual, label: "Build", now: origin)
    healthy.receive(engine.takeHistoryEvents(), now: origin)
    engine.stopAll(now: origin.addingTimeInterval(10))
    healthy.receive(engine.takeHistoryEvents(), now: origin.addingTimeInterval(10))
    try store.save(healthy, now: origin.addingTimeInterval(10))
    try Data(lines.joined(separator: "\n").utf8).write(
      to: directory.appendingPathComponent("history-power.jsonl"))

    let loaded = try store.load(now: origin.addingTimeInterval(20))
    #expect(loaded.powerEvents.isEmpty)
    #expect(loaded.powerIssue?.contains("contains invalid events") == true)
    #expect(loaded.records == healthy.records && loaded.records.first?.label == "Build")
  }
}

private final class LoadFailure: @unchecked Sendable {
  private let lock = NSLock()
  private var flag = false
  var value: Bool { lock.withLock { flag } }
  func set() { lock.withLock { flag = true } }
}
