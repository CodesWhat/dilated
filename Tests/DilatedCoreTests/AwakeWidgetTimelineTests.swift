import Foundation
import Testing

@testable import DilatedCore

struct AwakeWidgetTimelineTests {
  private let now = Date(timeIntervalSince1970: 1_000)

  private func state(_ durations: [TimeInterval?], paused: Bool = false) throws -> AwakeControlState
  {
    var engine = WakeEngine(now: now)
    for duration in durations {
      _ = try engine.start(source: .manual, label: "Private", duration: duration, now: now)
    }
    var snapshot = engine.snapshot
    snapshot.automationPaused = paused
    return AwakeControlState(snapshot: snapshot, appPID: 42)
  }

  private func timeline(_ state: AwakeControlState?, running: Bool = true) -> AwakeWidgetTimeline {
    AwakeWidgetTimeline(state: state, hostIsRunning: running, now: now)
  }

  @Test func unreadableStateAndAStoppedHostShowOffWithoutARefresh() throws {
    let off = [AwakeWidgetEntry(date: now, status: .off)]
    for result in [
      timeline(nil), timeline(try state([nil]), running: false),
      timeline(try state([], paused: true), running: false), timeline(try state([])),
    ] {
      #expect(result.entries == off)
      #expect(result.refresh == nil)
    }
  }

  @Test func pausedIsRecheckedSoACrashedAppDoesNotKeepIt() throws {
    let result = timeline(try state([], paused: true))
    #expect(result.entries == [.init(date: now, status: .paused)])
    #expect(result.refresh == now.addingTimeInterval(900))
  }

  @Test(arguments: [false, true]) func timedHoldEndsOffOrPaused(paused: Bool) throws {
    let end = now.addingTimeInterval(60)
    let result = timeline(try state([60], paused: paused))
    #expect(
      result.entries == [
        .init(date: now, status: .awake(until: end)),
        .init(date: end, status: paused ? .paused : .off),
      ])
    #expect(result.refresh == end)
  }

  @Test func awakeRefreshIsCappedAndUsesTheLatestHold() throws {
    let end = now.addingTimeInterval(7_200)
    let result = timeline(try state([60, 7_200, 600]))
    #expect(result.entries.map(\.date) == [now, end])
    #expect(result.entries.first?.status == .awake(until: end))
    #expect(result.refresh == now.addingTimeInterval(900))
  }

  @Test func anIndefiniteHoldWins() throws {
    let result = timeline(try state([60, nil]))
    #expect(result.entries == [.init(date: now, status: .awake(until: nil))])
    #expect(result.refresh == now.addingTimeInterval(900))
  }

  @Test func anExpiredHoldIsNotAwake() throws {
    let state = try state([60])
    let later = now.addingTimeInterval(60)
    let result = AwakeWidgetTimeline(state: state, hostIsRunning: true, now: later)
    #expect(result.entries == [.init(date: later, status: .off)])
    #expect(result.refresh == nil)
  }
}
