import Foundation
import Testing

@testable import DilatedCore

struct AwakeWidgetTimelineTests {
  private let now = Date(timeIntervalSince1970: 1_000)

  private func state(_ durations: [TimeInterval?], paused: Bool = false) throws -> AwakeControlState
  {
    var engine = WakeEngine(now: now)
    for duration in durations {
      // An open-ended hold you stop yourself carries the timer's saved label.
      _ = try engine.start(
        source: .manual, label: duration == nil ? "Keep awake" : "Private", duration: duration,
        now: now)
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

struct AwakeWhileNeededTests {
  private let now = Date(timeIntervalSince1970: 1_000)
  private let agent = Hold.agentHookLabel("claude")

  private func state(_ holds: [(HoldSource, String, TimeInterval?)]) throws -> AwakeControlState {
    var engine = WakeEngine(now: now)
    for (source, label, duration) in holds {
      _ = try engine.start(source: source, label: label, duration: duration, now: now)
    }
    return AwakeControlState(snapshot: engine.snapshot, appPID: 42)
  }

  @Test(arguments: [true, false])
  func aRenewedDeadlineShowsNoEndAndStillLapses(runner: Bool) throws {
    let state = try state([runner ? (.runner, "build", 30) : (.lease, agent, 30)])
    let end = now.addingTimeInterval(30)
    #expect(state.whileNeeded == true && state.latestExpiry == end)
    let result = AwakeWidgetTimeline(state: state, hostIsRunning: true, now: now)
    #expect(
      result.entries == [
        .init(date: now, status: .awakeWhileNeeded), .init(date: end, status: .off),
      ])
    #expect(result.refresh == end)
    // After a crash nothing renews it.
    let later = AwakeWidgetTimeline(state: state, hostIsRunning: true, now: end)
    #expect(later.entries == [.init(date: end, status: .off)])
  }

  @Test func theEndShowsOnlyWhenSomethingReallyEndsThen() throws {
    #expect(try state([(.runner, "build", 30), (.manual, "Manual timer", 60)]).whileNeeded == nil)
    #expect(try state([(.lease, "build", 30)]).whileNeeded == nil)
    #expect(try state([(.manual, "Keep awake", nil)]).whileNeeded == nil)
    #expect(try state([]).whileNeeded == nil)
    let trigger = try state([(.trigger, "AC", nil)])
    #expect(trigger.whileNeeded == true && trigger.latestExpiry == nil)
    #expect(
      AwakeWidgetTimeline(state: trigger, hostIsRunning: true, now: now).entries
        == [.init(date: now, status: .awakeWhileNeeded)])
  }

  private func lease(_ label: String, source: HoldSource = .lease) -> Hold {
    Hold(
      id: UUID(), source: source, label: label, createdAt: now, expiry: now, displayAwake: false,
      lowPowerOverride: false)
  }

  @Test(arguments: [
    Hold.agentLabel("claude"), Hold.agentHookLabel("claude"), Hold.agentLabel("My_agent-2"),
    Hold.agentHookLabel(String(repeating: "a", count: 32)),
  ])
  func bothAgentLabelsAreRenewals(label: String) {
    #expect(lease(label).deadlineRenews)
    #expect(!lease(label, source: .cli).deadlineRenews)
  }

  @Test(arguments: [
    "Agent run overnight", "Agent ", "Agent claude ", "Agent café", "agent claude", "Agentclaude",
    Hold.agentLabel(String(repeating: "a", count: 33)), Hold.agentHookLabel("two words"),
    Hold.agentHookLabel(""), "build",
  ])
  func aPersonsLeaseLabelIsNotARenewal(label: String) {
    #expect(!lease(label).deadlineRenews)
  }

  /// The state as released widgets decode it.
  private struct ReleasedState: Codable {
    let schemaVersion: Int
    let appPID: Int32
    let automationPaused: Bool
    let hasIndefiniteHold: Bool
    let latestExpiry: Date?
  }

  @Test func oldAndNewStateFilesReadInBothDirections() throws {
    let state = try state([(.runner, "build", 30)])
    let data = try JSONEncoder().encode(state)
    let released = try JSONDecoder().decode(ReleasedState.self, from: data)
    #expect(released.schemaVersion == 1 && released.latestExpiry == state.latestExpiry)
    let old = try JSONDecoder().decode(
      AwakeControlState.self, from: JSONEncoder().encode(released))
    #expect(old.whileNeeded == nil)
    #expect(
      AwakeWidgetTimeline(state: old, hostIsRunning: true, now: now).entries.first?.status
        == .awake(until: state.latestExpiry))
    let plain = try JSONEncoder().encode(try self.state([(.manual, "Manual timer", 60)]))
    #expect(!String(decoding: plain, as: UTF8.self).contains("whileNeeded"))
  }

  @Test func theEndTextNamesTheDayOnlyWhenItIsNotTheEntrysDay() throws {
    let locale = Locale(identifier: "en_US")
    var calendar = Calendar(identifier: .gregorian)
    calendar.locale = locale
    calendar.timeZone = try #require(TimeZone(identifier: "America/New_York"))
    func date(_ day: Int, _ hour: Int, _ minute: Int) throws -> Date {
      try #require(
        calendar.date(from: .init(year: 2026, month: 3, day: day, hour: hour, minute: minute)))
    }
    func text(_ end: Date, _ entry: Date) -> String {
      AwakeWidgetTimeline.endText(end, from: entry, locale: locale, calendar: calendar)
        // The system puts narrow no-break spaces before AM and PM.
        .replacingOccurrences(of: "\u{202F}", with: " ")
    }
    let entry = try date(10, 9, 0)
    #expect(text(try date(10, 19, 32), entry) == "7:32 PM")
    #expect(text(try date(11, 19, 32), entry) == "Mar 11, 2026 at 7:32 PM")
    #expect(text(try date(11, 0, 5), try date(10, 23, 55)) == "Mar 11, 2026 at 12:05 AM")
  }
}
