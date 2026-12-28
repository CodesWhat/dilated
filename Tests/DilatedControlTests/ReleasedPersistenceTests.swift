import DilatedCore
import Foundation
import Testing

struct ReleasedPersistenceTests {
  private func release(_ engine: inout WakeEngine, at now: Date) throws -> UUID {
    let hold = try engine.start(source: .runner, label: "r", duration: 600, now: now)
    engine.stop(id: hold.id, now: now)
    return hold.id
  }

  @Test func releasedIDsSurviveARestart() throws {
    let now = Date()
    var engine = WakeEngine(now: now)
    let id = try release(&engine, at: now)
    let data = try JSONEncoder().encode(engine.snapshot)
    let restored = WakeEngine(
      snapshot: try JSONDecoder().decode(EngineSnapshot.self, from: data), now: now)
    #expect(restored.wasReleased(id: id, now: now))
    #expect(!restored.wasReleased(id: UUID(), now: now))
  }

  @Test func releasedIDsRoundTripThroughTheStateStore() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "released-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let now = Date()
    var engine = WakeEngine(now: now)
    let id = try release(&engine, at: now)
    let store = StateStore(directory: dir)
    try store.save(engine.snapshot)
    let restored = WakeEngine(snapshot: try store.load(), now: now)
    #expect(restored.wasReleased(id: id, now: now))
  }

  @Test func theListKeepsOnlyTheNewest64() throws {
    let now = Date()
    var engine = WakeEngine(now: now)
    var ids: [UUID] = []
    for _ in 0..<70 { ids.append(try release(&engine, at: now)) }
    #expect(engine.snapshot.released.count == 64)
    #expect(!engine.wasReleased(id: ids[5], now: now))
    #expect(engine.wasReleased(id: ids[6], now: now))
    #expect(engine.wasReleased(id: ids[69], now: now))
  }

  @Test func entriesExpireAfterADay() throws {
    let now = Date()
    var engine = WakeEngine(now: now)
    let id = try release(&engine, at: now)
    let later = now.addingTimeInterval(24 * 3600 + 1)
    #expect(!engine.wasReleased(id: id, now: later))
    let restored = WakeEngine(snapshot: engine.snapshot, now: later)
    #expect(restored.snapshot.released.isEmpty)
  }

  @Test func oldSnapshotsWithoutTheKeyStillDecode() throws {
    let json = Data(#"{"holds":[],"automationPaused":false}"#.utf8)
    let snap = try JSONDecoder().decode(EngineSnapshot.self, from: json)
    #expect(snap.released.isEmpty)
    let out = try JSONEncoder().encode(snap)
    #expect(!String(decoding: out, as: UTF8.self).contains("released"))
  }

  private func lease(
    _ engine: inout WakeEngine, source: HoldSource = .lease, seconds: TimeInterval = 600,
    at now: Date
  ) throws -> UUID {
    try engine.start(source: source, label: "a", duration: seconds, now: now).id
  }

  @Test func onlyLiveLeasesAreSavedAsQuitOn() throws {
    let now = Date()
    var engine = WakeEngine(now: now)
    let live = try lease(&engine, at: now)
    _ = try lease(&engine, seconds: 30, at: now)
    _ = try lease(&engine, source: .runner, at: now)
    _ = try lease(&engine, source: .manual, at: now)
    engine.quit(now: now.addingTimeInterval(60))
    #expect(engine.snapshot.quitHolds.map(\.id) == [live])
    #expect(engine.snapshot.released.isEmpty)
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent(
      "quit-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: dir) }
    let store = StateStore(directory: dir)
    try store.save(engine.snapshot)
    let restored = WakeEngine(snapshot: try store.load(), now: now.addingTimeInterval(120))
    #expect(restored.wasStopped(id: live))
    #expect(!restored.wasReleased(id: live, now: now))
    #expect(restored.snapshot.quitHolds.map(\.id) == [live])
  }

  @Test(arguments: [HoldEndReason.update, .packageRemoval])
  func otherShutdownsSaveNoQuitHolds(_ reason: HoldEndReason) throws {
    let now = Date()
    var engine = WakeEngine(now: now)
    let id = try lease(&engine, at: now)
    engine.quit(reason: reason, now: now)
    #expect(engine.snapshot.quitHolds.isEmpty)
    #expect(!engine.wasStopped(id: id))
  }

  @Test func quitHoldsKeepTheNewest64ForADay() throws {
    let now = Date()
    var engine = WakeEngine(now: now)
    var ids: [UUID] = []
    for _ in 0..<70 { ids.append(try lease(&engine, at: now)) }
    engine.quit(now: now)
    #expect(engine.snapshot.quitHolds.map(\.id) == Array(ids.suffix(64)))
    let later = now.addingTimeInterval(WakeEngine.releasedMaxAge + 1)
    #expect(WakeEngine(snapshot: engine.snapshot, now: later).snapshot.quitHolds.isEmpty)
  }

  /// The older app's reader: it asks only for the keys it knows.
  private struct OlderSnapshot: Decodable {
    var holds: [Hold]
    var automationPaused: Bool
    var released: [ReleasedHold]?
  }

  @Test func savedStateWithQuitHoldsReadsBothWays() throws {
    let old = Data(#"{"holds":[],"automationPaused":false,"released":[]}"#.utf8)
    let snapshot = try JSONDecoder().decode(EngineSnapshot.self, from: old)
    #expect(snapshot.quitHolds.isEmpty)
    let plain = try JSONEncoder().encode(snapshot)
    #expect(!String(decoding: plain, as: UTF8.self).contains("quitHolds"))
    let id = UUID()
    let new = try JSONEncoder().encode(
      EngineSnapshot(automationPaused: true, quitHolds: [ReleasedHold(id: id, at: Date())]))
    #expect(
      try JSONDecoder().decode(EngineSnapshot.self, from: new).quitHolds.map(\.id) == [id])
    let older = try JSONDecoder().decode(OlderSnapshot.self, from: new)
    #expect(older.automationPaused && older.holds.isEmpty)
  }
}
