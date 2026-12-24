import Foundation
import Testing

@testable import DilatedCore

private let now = Date(timeIntervalSince1970: 2_000_000_000)
private let identity = ProcessIdentity(pid: 7, startedAtMicroseconds: 1)
private let meeting = TriggerCriterion.calendarEvent(
  leadMinutes: 0, trailMinutes: 0, includeAllDay: false)

private enum Reading: CaseIterable {
  case process, processInstance, calendar, plainProcess, plainCalendar

  var criterion: TriggerCriterion {
    switch self {
    case .process: .not(.process(name: "make"))
    case .processInstance: .not(.processInstance(identity))
    case .calendar: .not(meeting)
    case .plainProcess: .process(name: "make")
    case .plainCalendar: meeting
    }
  }

  private var found: Bool { self == .plainProcess || self == .plainCalendar }

  private func input(found: Bool) -> TriggerInputs {
    var input = TriggerInputs()
    input.processesAvailable = true
    input.calendarEvents = []
    guard found else { return input }
    input.processNames = ["make"]
    input.processInstances = [identity]
    input.calendarEvents = [
      .init(
        start: now.addingTimeInterval(-60), end: now.addingTimeInterval(60), isAllDay: false)
    ]
    return input
  }

  /// A finished read that satisfies `criterion`.
  var holds: TriggerInputs { input(found: found) }
  /// A finished read that doesn't.
  var fails: TriggerInputs { input(found: !found) }
  /// A read that finished and failed.
  var failed: TriggerInputs { TriggerInputs() }
  var pending: TriggerInputs {
    var input = TriggerInputs()
    input.processesPending = true
    input.calendarEventsPending = true
    return input
  }
}

private struct Run {
  var rule: TriggerRule
  var evaluator = TriggerEvaluator()
  var engine = WakeEngine(now: now)

  init(_ criteria: [TriggerCriterion], grace: TimeInterval = 0) {
    rule = TriggerRule(name: "Pending", criteria: criteria)
    rule.graceSeconds = grace
  }

  mutating func read(_ input: TriggerInputs, at uptime: TimeInterval) {
    evaluator.reconcile(
      rules: [rule], inputs: input, engine: &engine, now: now, uptime: uptime)
  }
  var holdIDs: [UUID] { engine.holds.map(\.id) }
  var status: String? { evaluator.statuses[rule.id] }
}

struct PendingTriggerTests {
  @Test(arguments: Reading.allCases)
  private func aHeldRuleKeepsItsOneHoldWhileTheReadIsPending(_ reading: Reading) {
    var run = Run([reading.criterion])
    run.read(reading.holds, at: 100)
    let held = run.holdIDs
    #expect(held.count == 1)
    run.read(reading.pending, at: 101)
    #expect(run.holdIDs == held)
    #expect(run.status == "Keeping awake")
    run.read(reading.pending, at: 130)
    run.read(reading.holds, at: 131)
    #expect(run.holdIDs == held)
    #expect(run.engine.takeHistoryEvents().count == 1)
  }

  @Test(arguments: Reading.allCases)
  private func aHeldRuleEndsWhenTheFinishedReadDoesNotMatch(_ reading: Reading) {
    var run = Run([reading.criterion])
    run.read(reading.holds, at: 100)
    run.read(reading.pending, at: 101)
    #expect(run.holdIDs.count == 1)
    run.read(reading.fails, at: 102)
    #expect(run.holdIDs.isEmpty)
  }

  @Test(arguments: Reading.allCases)
  private func aHeldRuleEndsWhenTheReadFails(_ reading: Reading) {
    var run = Run([reading.criterion])
    run.read(reading.holds, at: 100)
    run.read(reading.pending, at: 101)
    #expect(run.holdIDs.count == 1)
    run.read(reading.failed, at: 102)
    #expect(run.holdIDs.isEmpty)
  }

  @Test(arguments: Reading.allCases)
  private func aReadThatNeverFinishesKeepsTheHoldForSixtySeconds(_ reading: Reading) {
    var run = Run([reading.criterion])
    run.read(reading.holds, at: 100)
    run.read(reading.pending, at: 200)
    #expect(run.evaluator.nextEvaluation(now: now, uptime: 200) == now.addingTimeInterval(60))
    run.read(reading.pending, at: 259)
    #expect(run.holdIDs.count == 1)
    #expect(run.evaluator.nextEvaluation(now: now, uptime: 259) == now.addingTimeInterval(1))
    run.read(reading.pending, at: 260)
    #expect(run.holdIDs.isEmpty)
    #expect(run.evaluator.nextEvaluation(now: now, uptime: 260) == nil)
    run.read(reading.pending, at: 261)
    #expect(run.holdIDs.isEmpty)
    #expect(run.engine.takeHistoryEvents().count == 2)
  }

  @Test func graceStartsWhenTheSixtySecondsRunOut() {
    var run = Run([Reading.process.criterion], grace: 10)
    run.read(Reading.process.holds, at: 100)
    run.read(Reading.process.pending, at: 200)
    run.read(Reading.process.pending, at: 260)
    #expect(run.holdIDs.count == 1)
    #expect(run.status == "Ending after grace period")
    #expect(run.evaluator.nextEvaluation(now: now, uptime: 260) == now.addingTimeInterval(10))
    run.read(Reading.process.pending, at: 269)
    #expect(run.holdIDs.count == 1)
    run.read(Reading.process.pending, at: 270)
    #expect(run.holdIDs.isEmpty)
  }

  @Test func aPendingReadDuringGraceKeepsTheHoldWithoutRestartingGrace() {
    var run = Run([Reading.process.criterion], grace: 10)
    run.read(Reading.process.holds, at: 100)
    let held = run.holdIDs
    run.read(Reading.process.fails, at: 101)
    run.read(Reading.process.pending, at: 105)
    run.read(Reading.process.pending, at: 120)
    #expect(run.holdIDs == held)
    #expect(run.evaluator.nextEvaluation(now: now, uptime: 120) == now.addingTimeInterval(45))
    run.read(Reading.process.fails, at: 121)
    #expect(run.holdIDs.isEmpty)
  }

  @Test func eachStretchGetsItsOwnSixtySeconds() {
    var run = Run([Reading.process.criterion])
    run.read(Reading.process.holds, at: 100)
    let held = run.holdIDs
    run.read(Reading.process.pending, at: 101)
    run.read(Reading.process.holds, at: 150)
    run.read(Reading.process.pending, at: 500)
    run.read(Reading.process.pending, at: 559)
    #expect(run.holdIDs == held)
  }

  @Test(arguments: Reading.allCases)
  private func aRuleThatIsNotHoldingDoesNotStartFromAPendingReading(_ reading: Reading) {
    var run = Run([reading.criterion])
    run.read(reading.pending, at: 100)
    #expect(run.holdIDs.isEmpty)
    #expect(run.status == "Waiting for conditions")
    #expect(run.evaluator.nextEvaluation(now: now, uptime: 100) == nil)
  }

  @Test func aConditionKnownToBeFalseEndsTheHoldEvenWhilePending() {
    var run = Run([Reading.process.criterion, .power(onBattery: false)])
    run.read(Reading.process.holds, at: 100)
    #expect(run.holdIDs.count == 1)
    var input = Reading.process.pending
    input.power.onBattery = true
    run.read(input, at: 101)
    #expect(run.holdIDs.isEmpty)
  }

  @Test func anotherUnreadableConditionEndsTheHoldAsBefore() {
    var run = Run([Reading.process.criterion, .battery(minimum: 0, maximum: 100)])
    var known = Reading.process.holds
    known.power.batteryPercent = 50
    run.read(known, at: 100)
    #expect(run.holdIDs.count == 1)
    run.read(Reading.process.pending, at: 101)
    #expect(run.holdIDs.isEmpty)
  }

  @Test func aPendingCalendarDoesNotCoverAFailedProcessRead() {
    var run = Run([Reading.process.criterion])
    run.read(Reading.process.holds, at: 100)
    var input = TriggerInputs()
    input.calendarEventsPending = true
    run.read(input, at: 101)
    #expect(run.holdIDs.isEmpty)
  }

  @Test func aHoldStoppedWhilePendingDoesNotComeBack() throws {
    var run = Run([Reading.process.criterion])
    run.read(Reading.process.holds, at: 100)
    run.read(Reading.process.pending, at: 101)
    run.engine.stop(id: try #require(run.holdIDs.first), now: now)
    run.read(Reading.process.pending, at: 102)
    run.read(Reading.process.pending, at: 103)
    run.read(Reading.process.holds, at: 104)
    #expect(run.holdIDs.isEmpty)
    #expect(run.status == "Stopped until conditions change")
  }
}
