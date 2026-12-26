import Foundation
import Testing

@testable import DilatedCore

struct HistoryDayTests {
  private var berlin: Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "Europe/Berlin")!
    return calendar
  }

  private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, month: Int = 6) -> Date {
    berlin.date(
      from: DateComponents(year: 2026, month: month, day: day, hour: hour, minute: minute))!
  }

  private func history(
    _ spans: [(Date, Date)], source: HoldSource = .manual, running: Date? = nil
  ) -> SessionHistory {
    var history = SessionHistory()
    for (start, stop) in spans {
      let hold = hold(source, at: start)
      history.receive(
        [.init(hold: hold, at: start), .init(hold: hold, at: stop, endReason: .stopped)], now: stop)
    }
    if let running {
      history.receive([.init(hold: hold(.trigger, at: running), at: running)], now: running)
    }
    return history
  }

  private func hold(_ source: HoldSource, at: Date) -> Hold {
    Hold(
      id: UUID(), source: source, label: "Build", createdAt: at, expiry: nil, displayAwake: false,
      lowPowerOverride: false)
  }

  @Test func aHoldPastMidnightIsSplitBetweenItsDays() {
    let saved = history([(date(10, 23), date(11, 2))])
    let days = saved.days(3, now: date(11, 12), calendar: berlin)
    #expect(days.map(\.seconds) == [0, 3600, 7200])
    #expect(days.map(\.start) == [date(9, 0), date(10, 0), date(11, 0)])
  }

  @Test func overlappingHoldsCountOnceAndRunningOnesEndNow() {
    let saved = history(
      [(date(11, 8), date(11, 10)), (date(11, 9), date(11, 11))], running: date(11, 10, 30))
    #expect(saved.days(1, now: date(11, 12), calendar: berlin).map(\.seconds) == [4 * 3600])
  }

  @Test(arguments: [(3, 29, 23.0), (10, 25, 25.0)])
  func daylightSavingDaysKeepTheirRealLength(month: Int, day: Int, hours: Double) {
    let start = date(day - 1, 12, month: month)
    let end = date(day + 1, 12, month: month)
    let days = history([(start, end)]).days(3, now: end, calendar: berlin)
    let expected: [TimeInterval] = [43200, hours * 3600, 43200]
    #expect(days.map(\.seconds) == expected)
  }

  @Test func theSourceFilterAndRangeLimitWhatCounts() {
    let saved = history([(date(11, 8), date(11, 9))], source: .lease, running: date(11, 10))
    let today = DateInterval(start: date(11, 0), end: date(11, 12))
    #expect(saved.records(overlapping: today, now: date(11, 12), source: .lease).count == 1)
    #expect(saved.awakeSeconds(in: today, now: date(11, 12), source: .trigger) == 2 * 3600)
    let yesterday = DateInterval(start: date(10, 0), end: date(11, 0))
    #expect(saved.records(overlapping: yesterday, now: date(11, 12)).isEmpty)
  }
}
