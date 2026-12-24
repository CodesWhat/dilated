import Foundation
import Testing

@testable import DilatedCore

struct CalendarEventTriggerTests {
  private let start = Date(timeIntervalSince1970: 2_000_000_000)
  private var end: Date { start.addingTimeInterval(3_600) }

  private func rule(lead: Int = 0, trail: Int = 0, allDay: Bool = false) -> TriggerRule {
    TriggerRule(
      name: "Meetings",
      criteria: [.calendarEvent(leadMinutes: lead, trailMinutes: trail, includeAllDay: allDay)])
  }

  private func input(_ events: [CalendarEventSnapshot]?) -> TriggerInputs {
    var input = TriggerInputs()
    input.calendarEvents = events
    return input
  }

  private var event: CalendarEventSnapshot { .init(start: start, end: end, isAllDay: false) }

  @Test(arguments: [
    (0, 0, -0.001, false), (0, 0, 0, true), (0, 0, 3_599.999, true), (0, 0, 3_600, false),
    (5, 0, -300.001, false), (5, 0, -300, true), (0, 10, 4_199.999, true), (0, 10, 4_200, false),
    (120, 120, -7_200, true), (120, 120, 10_800, false),
  ])
  func leadAndTrailEdgesAreHalfOpen(lead: Int, trail: Int, offset: Double, expected: Bool) {
    #expect(
      rule(lead: lead, trail: trail).matches(input([event]), now: start.addingTimeInterval(offset))
        == expected)
  }

  @Test func allDayEventsNeedTheOption() {
    let day = CalendarEventSnapshot(start: start, end: end, isAllDay: true)
    #expect(!rule().matches(input([day]), now: start))
    #expect(rule(allDay: true).matches(input([day]), now: start))
    #expect(rule().matches(input([day, event]), now: start))
  }

  @Test func unavailableEmptyAndBackwardsEventsNeverMatch() {
    #expect(!rule().matches(input(nil), now: start))
    #expect(!rule().matches(input([]), now: start))
    let backwards = CalendarEventSnapshot(
      start: start, end: start.addingTimeInterval(-60), isAllDay: false)
    #expect(!rule(lead: 120, trail: 120).matches(input([backwards]), now: start))
  }

  @Test func overlappingEventsKeepMatchingUntilTheLastEnds() {
    let later = CalendarEventSnapshot(
      start: start.addingTimeInterval(1_800), end: start.addingTimeInterval(5_400), isAllDay: false)
    let events = input([event, later])
    #expect(rule().matches(events, now: end))
    #expect(!rule().matches(events, now: start.addingTimeInterval(5_400)))
  }

  @Test(arguments: [(-1, 0), (0, -1), (121, 0), (0, 121)])
  func rangesOutsideTwoHoursAreRejected(lead: Int, trail: Int) {
    #expect(rule(lead: lead, trail: trail).validationMessage != nil)
    #expect(!rule(lead: lead, trail: trail).matches(input([event]), now: start))
  }

  @Test func ruleCodecRoundTrips() throws {
    let rule = rule(lead: 120, trail: 15, allDay: true)
    #expect(rule.validationMessage == nil)
    #expect(try JSONDecoder().decode(TriggerRule.self, from: JSONEncoder().encode(rule)) == rule)
  }

  @Test func olderReaderProjectionOmitsCalendarRulesButKeepsTheRest() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TriggerStore(directory: directory)
    let plain = TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
    let calendar = rule(lead: 5)
    try store.save([plain, calendar])
    #expect(try store.load() == [plain, calendar])
    let projection = try JSONDecoder().decode(
      [TriggerRule].self,
      from: Data(contentsOf: directory.appendingPathComponent("triggers.json")))
    #expect(projection == [plain])
  }
}
