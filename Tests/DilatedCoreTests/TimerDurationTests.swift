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
    // Nothing is blocking, so neither override outlives the pick.
    expected.lowPowerOverride = false
    expected.batteryOverride = nil
    expected.expiry = second.map { later.addingTimeInterval($0) }
    expected.timedFrom = later
    expected.label = second == nil ? "Keep awake" : "Manual timer"
    #expect(engine.holds == [expected])
    let events = engine.takeHistoryEvents()
    #expect(events.map(\.kind) == [kind])
    #expect(events.first?.hold == expected && events.first?.endReason == nil)
    #expect(expected.createdAt == now && expected.lengthStart == later)
  }

  private let low = PowerState(onBattery: true, batteryPercent: 15)

  /// A closed-lid timer started with Start Anyway on a low battery.
  private func startedLow(_ duration: TimeInterval?) throws -> (WakeEngine, Hold) {
    var engine = WakeEngine(now: now, power: low, batteryFloor: 30)
    let hold = try engine.start(
      source: .manual, label: Hold.timerLabel(timed: duration != nil), duration: duration,
      batteryOverride: true, closedLid: true, now: now)
    _ = engine.takeHistoryEvents()
    return (engine, hold)
  }

  @Test(arguments: [(900, 3600), (900, nil), (900, 901)] as [(Double, Double?)])
  func aLongerPickOnALowBatteryNeedsTheOverrideAgain(
    first: TimeInterval, second: TimeInterval?
  ) throws {
    var (engine, old) = try startedLow(first)
    #expect(throws: WakeError.lowBattery) {
      try engine.setDuration(id: old.id, to: second, now: now)
    }
    #expect(engine.holds == [old])
    #expect(engine.takeHistoryEvents().isEmpty)
    try engine.setDuration(id: old.id, to: second, batteryOverride: true, now: now)
    let changed = try #require(engine.holds.first)
    #expect(engine.holds.count == 1 && changed.id == old.id)
    #expect(changed.expiry == second.map { now.addingTimeInterval($0) })
    #expect(changed.batteryOverride == true && changed.closedLid == true)
  }

  @Test(
    arguments: [(3600, 900), (900, 900), (nil, 900), (nil, nil)] as [(Double?, Double?)])
  func aPickThatIsNoLongerIsNeverRefused(first: TimeInterval?, second: TimeInterval?) throws {
    var (engine, old) = try startedLow(first)
    try engine.setDuration(id: old.id, to: second, now: now)
    let changed = try #require(engine.holds.first)
    #expect(changed.id == old.id && changed.expiry == second.map { now.addingTimeInterval($0) })
    #expect(changed.batteryOverride == true && changed.closedLid == true)
  }

  @Test(arguments: [(900, false), (7200, false), (900, true)] as [(Double, Bool)])
  func theBatteryOverrideIsDroppedOnceTheLimitStopsBlocking(
    duration: TimeInterval, onAC: Bool
  ) throws {
    var (engine, old) = try startedLow(3600)
    engine.updatePower(
      .init(onBattery: !onAC, batteryPercent: onAC ? 15 : 80), now: now)
    try engine.setDuration(id: old.id, to: duration, now: now)
    #expect(engine.holds.first?.batteryOverride == nil)
    #expect(engine.holds.first?.closedLid == true)
    #expect(engine.updatePower(low, now: now) == [old.id])
  }

  @Test(arguments: [
    (false, true, false), (false, false, true), (true, true, false), (true, true, true),
  ])
  func theLowPowerModeSettingAppliesUnlessTheModeIsBlocking(
    modeOn: Bool, had: Bool, setting: Bool
  ) throws {
    for (duration, longer) in [(900, false), (7200, true)] as [(Double, Bool)] {
      var engine = WakeEngine(now: now)
      let old = try engine.start(
        source: .manual, label: "Manual timer", duration: 3600, lowPowerOverride: had,
        closedLid: true, now: now)
      engine.updatePower(.init(lowPowerMode: modeOn), now: now)
      if longer && modeOn && !setting {
        #expect(throws: WakeError.lowPowerMode) {
          try engine.setDuration(
            id: old.id, to: duration, lowPowerOverride: setting, now: now)
        }
        #expect(engine.holds == [old])
      } else {
        try engine.setDuration(id: old.id, to: duration, lowPowerOverride: setting, now: now)
        #expect(engine.holds.first?.lowPowerOverride == (modeOn && !longer ? had : setting))
        #expect(engine.holds.first?.closedLid == true)
      }
    }
  }

  /// The ends of the other timer, the kept one and the pick. The pick is later than the kept
  /// timer's end each time, and only the last two are later than both.
  @Test(
    arguments: [
      (28_800, 900, 3600, false), (nil, 900, 3600, false), (nil, 900, nil, false),
      (3600, 900, 3600, false), (1800, 900, 3600, true), (28_800, 900, nil, true),
    ] as [(Double?, Double?, Double?, Bool)])
  func aPickIsJudgedAgainstEveryTimerItReplaces(
    other: TimeInterval?, kept: TimeInterval?, pick: TimeInterval?, longer: Bool
  ) throws {
    for lowPower in [false, true] {
      var engine = WakeEngine(now: now, batteryFloor: 30)
      var timers: [Hold] = []
      for duration in [other, kept] {
        timers.append(
          try engine.start(
            source: .manual, label: Hold.timerLabel(timed: duration != nil), duration: duration,
            lowPowerOverride: lowPower, batteryOverride: !lowPower, closedLid: true, now: now))
      }
      engine.updatePower(lowPower ? .init(lowPowerMode: true) : low, now: now)
      _ = engine.takeHistoryEvents()
      let ids = Set(timers.map(\.id))
      if longer {
        #expect(throws: lowPower ? WakeError.lowPowerMode : .lowBattery) {
          try engine.setDuration(id: timers[1].id, to: pick, replacing: ids, now: now)
        }
        #expect(engine.holds == timers)
        #expect(engine.takeHistoryEvents().isEmpty)
      } else {
        try engine.setDuration(id: timers[1].id, to: pick, replacing: ids, now: now)
        let changed = try #require(engine.holds.first)
        #expect(engine.holds.map(\.id) == [timers[1].id])
        #expect(changed.expiry == pick.map { now.addingTimeInterval($0) })
        #expect(changed.lowPowerOverride == lowPower && changed.closedLid == true)
        #expect(changed.batteryOverride == (lowPower ? nil : true))
        let events = engine.takeHistoryEvents()
        #expect(events.map(\.kind) == [.retimed, .ended])
        #expect(events.map(\.hold.id) == [timers[1].id, timers[0].id])
      }
    }
  }

  @Test func theKeptTimerTakesABlockingOverrideFromAReplacedOne() throws {
    var engine = WakeEngine(now: now)
    let kept = try engine.start(
      source: .manual, label: "Manual timer", duration: 900, now: now)
    let other = try engine.start(
      source: .manual, label: "Manual timer", duration: 7200, lowPowerOverride: true,
      batteryOverride: true, now: now)
    // A power update would end a blocked timer, so raise the limit after it.
    engine.batteryFloor = 30
    engine.updatePower(.init(onBattery: true, batteryPercent: 80), now: now)
    #expect(engine.holds.count == 2)
    engine.batteryFloor = 90
    try engine.setDuration(id: kept.id, to: 3600, replacing: [other.id], now: now)
    #expect(engine.holds.map(\.id) == [kept.id])
    #expect(engine.holds.first?.batteryOverride == true)
    #expect(engine.holds.first?.lowPowerOverride == false)
  }

  @Test(arguments: [900, 7200, nil] as [Double?])
  func anActionForWhenHoldsFinishStaysSet(duration: TimeInterval?) throws {
    var (engine, old) = try started(3600)
    engine.leaveWhenIdle(.lock)
    try engine.setDuration(id: old.id, to: duration, now: now)
    #expect(engine.leavingAction == .lock)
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
