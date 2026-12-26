import Foundation
import Testing

@testable import DilatedCore

struct TimerDurationTests {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)

  private func started(_ duration: TimeInterval?) throws -> (WakeEngine, Hold) {
    var engine = WakeEngine(now: now)
    let hold = try engine.start(
      source: .manual, label: Hold.timerLabel(timed: duration != nil), duration: duration,
      displayAwake: true, lowPowerOverride: true, batteryOverride: true, closedLid: true, now: now)
    _ = engine.takeHistoryEvents()
    return (engine, hold)
  }

  @Test(
    arguments: [
      (900, 3600, HoldEventKind.extended), (3600, 900, .retimed), (900, nil, .extended),
      (nil, 1800, .retimed), (nil, nil, .retimed),
    ] as [(Double?, Double?, HoldEventKind)])
  func aNewLengthKeepsTheSameHold(
    first: TimeInterval?, second: TimeInterval?, kind: HoldEventKind
  ) throws {
    var (engine, old) = try started(first)
    let later = now.addingTimeInterval(60)
    try engine.setDuration(id: old.id, to: second, now: later)
    var expected = old
    expected.expiry = second.map { later.addingTimeInterval($0) }
    expected.timedFrom = later
    expected.label = second == nil ? "Keep awake" : "Manual timer"
    #expect(engine.holds == [expected])
    let events = engine.takeHistoryEvents()
    #expect(events.map(\.kind) == [kind])
    #expect(events.first?.hold == expected && events.first?.endReason == nil)
    #expect(expected.createdAt == now && expected.lengthStart == later)
  }

  @Test(arguments: [0, -1, .infinity, .nan, 315_576_001] as [TimeInterval])
  func aBadLengthChangesNothing(duration: TimeInterval) throws {
    var (engine, old) = try started(900)
    #expect(throws: WakeError.invalidDuration) {
      try engine.setDuration(id: old.id, to: duration, now: now)
    }
    #expect(engine.holds == [old])
    #expect(engine.takeHistoryEvents().isEmpty)
  }

  @Test(arguments: [
    (HoldSource.manual, "Download: a.zip"), (.manual, "Widget"), (.cli, "Manual timer"),
    (.lease, "Keep awake"),
  ])
  func onlyATimerTakesANewLength(source: HoldSource, label: String) throws {
    var engine = WakeEngine(now: now)
    let hold = try engine.start(source: source, label: label, duration: 900, now: now)
    #expect(throws: WakeError.holdNotFound) {
      try engine.setDuration(id: hold.id, to: 60, now: now)
    }
    #expect(engine.holds == [hold])
  }

  @Test func aTimerThatAlreadyEndedStaysEnded() throws {
    var (engine, old) = try started(900)
    #expect(throws: WakeError.holdNotFound) {
      try engine.setDuration(id: old.id, to: 3600, now: now.addingTimeInterval(900))
    }
    #expect(engine.holds.isEmpty)
    #expect(engine.takeHistoryEvents().map(\.endReason) == [.expired])
  }

  @Test func aRetimedHoldStaysOneHistorySession() throws {
    var engine = WakeEngine(now: now)
    var history = SessionHistory()
    let hold = try engine.start(source: .manual, label: "Manual timer", duration: 900, now: now)
    history.receive(engine.takeHistoryEvents(), now: now)
    let record = try #require(history.active.first)
    for (offset, duration) in [(60.0, 60.0), (90, 3600), (120, nil)] as [(Double, Double?)] {
      let at = now.addingTimeInterval(offset)
      try engine.setDuration(id: hold.id, to: duration, now: at)
      history.receive(engine.takeHistoryEvents(), now: at)
    }
    #expect(history.records.isEmpty)
    #expect(history.active.map(\.id) == [record.id])
    #expect(history.active.first?.label == "Keep awake")
    #expect(history.active.first?.startedAt == now)
    engine.stop(id: hold.id, now: now.addingTimeInterval(600))
    history.receive(engine.takeHistoryEvents(), now: now.addingTimeInterval(600))
    #expect(history.records.map(\.id) == [record.id])
    #expect(history.records.first?.label == "Keep awake")
    #expect(history.records.first?.duration == 600)
  }

  /// `Hold` as released builds decode it, without `timedFrom`.
  private struct ReleasedShape: Codable {
    struct Entry: Codable {
      var id: UUID
      var source: HoldSource
      var label: String
      var createdAt: Date
      var expiry: Date?
      var displayAwake: Bool
      var lowPowerOverride: Bool
      var batteryOverride: Bool?
      var closedLid: Bool?
      var automatic: Bool?
    }
    var holds: [Entry]
    var automationPaused: Bool
  }

  @Test func savedTimersReadInBothDirections() throws {
    var (engine, old) = try started(900)
    let untouched = try JSONEncoder().encode(engine.snapshot)
    #expect(!String(decoding: untouched, as: UTF8.self).contains("timedFrom"))
    try engine.setDuration(id: old.id, to: 3600, now: now.addingTimeInterval(60))
    let data = try JSONEncoder().encode(engine.snapshot)
    let restored = try JSONDecoder().decode(EngineSnapshot.self, from: data)
    #expect(restored.holds == engine.holds)
    let released = try JSONDecoder().decode(ReleasedShape.self, from: data)
    #expect(released.holds.map(\.id) == [old.id])
    #expect(released.holds.first?.expiry == engine.holds.first?.expiry)
    #expect(released.holds.first?.createdAt == now)
    // A file from a released build has no key, so the length is measured from the start.
    let back = try JSONDecoder().decode(
      EngineSnapshot.self, from: JSONEncoder().encode(released))
    #expect(back.holds.first?.timedFrom == nil)
    #expect(back.holds.first?.lengthStart == now)
  }
}
