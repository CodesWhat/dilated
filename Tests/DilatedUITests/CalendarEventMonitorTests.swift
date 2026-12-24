import AppKit
import DilatedCore
import EventKit
import Foundation
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

@MainActor private final class FakeCalendarAuthorization: CalendarAuthorizationSource {
  var permission: CalendarPermission = .allowed
  var changed: (@MainActor () -> Void)?
  var requests = 0
  func request() { requests += 1 }
}

@MainActor private final class FakeCalendarReader: CalendarEventReading {
  private(set) var ranges: [(start: Date, end: Date)] = []
  private var result: [CalendarEventSnapshot]? = []
  private var held = false
  private var waiting: [CheckedContinuation<Void, Never>] = []

  func set(_ result: [CalendarEventSnapshot]?) { self.result = result }
  func hold() { held = true }
  func release() {
    held = false
    for continuation in waiting { continuation.resume() }
    waiting = []
  }
  func events(from start: Date, to end: Date) async -> [CalendarEventSnapshot]? {
    ranges.append((start, end))
    let answer = result
    if held { await withCheckedContinuation { waiting.append($0) } }
    return answer
  }
}

@MainActor private final class CalendarFixture {
  let source = FakeCalendarAuthorization()
  let reader = FakeCalendarReader()
  var time = Date(timeIntervalSince1970: 2_000_000_000)
  var sources = 0
  var readers = 0
  var changes = 0
  lazy var access = CalendarAccess {
    self.sources += 1
    return self.source
  }
  lazy var monitor = TriggerMonitor(
    readPower: { .init() }, calendarAccess: access,
    makeCalendarReader: {
      self.readers += 1
      return self.reader
    },
    calendarClock: { self.time }, calendarNotifications: store, workspaceNotifications: workspace,
    installPollTimer: { _ in },
    // The host's own network changes, like Wi-Fi link quality, would add to `changes`.
    installNetworkCallback: { _ in },
    changed: { self.changes += 1 })
  let workspace = NotificationCenter()
  let store = NotificationCenter()

  var event: CalendarEventSnapshot {
    .init(start: time, end: time.addingTimeInterval(3_600), isAllDay: false)
  }

  func finished(_ count: Int) async throws -> Bool {
    try await stallTolerantWait { self.monitor.calendarEvents.fetchesFinished == count }
  }
}

@MainActor struct CalendarEventMonitorTests {
  private let rule = TriggerRule(
    name: "Meetings",
    criteria: [.calendarEvent(leadMinutes: 5, trailMinutes: 10, includeAllDay: false)])

  @Test func nothingIsCreatedOrReadWithoutAnActiveRule() async {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    var disabled = rule
    disabled.enabled = false
    var paused = rule
    paused.pausedUntil = Date().addingTimeInterval(3_600)
    for rules in [[], [disabled], [paused]] {
      fixture.monitor.configure(rules: rules)
      #expect(fixture.monitor.read().calendarEvents == nil)
      #expect(fixture.monitor.pollingInterval == nil)
    }
    #expect(fixture.sources == 0 && fixture.readers == 0 && fixture.source.requests == 0)
  }

  @Test(arguments: [
    CalendarPermission.notDetermined, .denied, .restricted, .writeOnly,
  ])
  func withoutFullAccessTheInputIsNilAndNothingPrompts(permission: CalendarPermission) {
    let fixture = CalendarFixture()
    fixture.source.permission = permission
    defer { fixture.monitor.stop() }
    fixture.monitor.configure(rules: [rule])
    #expect(fixture.monitor.read().calendarEvents == nil)
    #expect(fixture.monitor.pollingInterval == 5)
    #expect(fixture.readers == 0 && fixture.source.requests == 0)
  }

  @Test func onlyTheExplicitRequestPromptsAndOnlyOnce() {
    let fixture = CalendarFixture()
    fixture.source.permission = .notDetermined
    fixture.access.refresh()
    #expect(fixture.source.requests == 0)
    fixture.access.request()
    fixture.access.request()
    #expect(fixture.source.requests == 1)
  }

  @Test func statusesMapAndWriteOnlyIsNotAllowed() {
    #expect(CalendarPermission(status: .fullAccess) == .allowed)
    #expect(CalendarPermission(status: .writeOnly) == .writeOnly)
    #expect(CalendarPermission(status: .denied) == .denied)
    #expect(CalendarPermission(status: .restricted) == .restricted)
    #expect(CalendarPermission(status: .notDetermined) == .notDetermined)
  }

  @Test func cancelledAndDeclinedEventsAreDropped() {
    let now = Date()
    let kept = CalendarEventSnapshot(start: now, end: now, isAllDay: true)
    #expect(
      NativeCalendarEvents.snapshot(
        start: now, end: now, isAllDay: true, cancelled: false, declined: false) == kept)
    for (cancelled, declined) in [(true, false), (false, true)] {
      #expect(
        NativeCalendarEvents.snapshot(
          start: now, end: now, isAllDay: false, cancelled: cancelled, declined: declined) == nil)
    }
  }

  @Test func pollsReuseTheCacheUntilItIsStaleOrTheStoreChanges() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.reader.set([fixture.event])
    fixture.monitor.configure(rules: [rule])
    #expect(try await fixture.finished(1))
    #expect(fixture.changes == 1)
    let range = try #require(fixture.reader.ranges.first)
    #expect(range.start == fixture.time.addingTimeInterval(-600))
    #expect(range.end == fixture.time.addingTimeInterval(1_200))
    for _ in 0..<5 {
      fixture.monitor.configure(rules: [rule])
      #expect(fixture.monitor.read().calendarEvents == [fixture.event])
    }
    fixture.time += 300
    _ = fixture.monitor.read()
    #expect(fixture.reader.ranges.count == 1)
    fixture.time += 1
    _ = fixture.monitor.read()
    #expect(try await fixture.finished(2))
    fixture.store.post(name: .EKEventStoreChanged, object: nil)
    #expect(try await stallTolerantWait { fixture.monitor.calendarEvents.fetchesFinished >= 3 })
    let count = fixture.monitor.calendarEvents.fetchesFinished
    fixture.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    #expect(
      try await stallTolerantWait { fixture.monitor.calendarEvents.fetchesFinished > count })
    #expect(fixture.readers == 1)
  }

  @Test func aWiderWindowFetchesAgain() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.monitor.configure(rules: [rule])
    #expect(try await fixture.finished(1))
    let wider = TriggerRule(
      name: "Long",
      criteria: [.calendarEvent(leadMinutes: 60, trailMinutes: 0, includeAllDay: true)])
    fixture.monitor.configure(rules: [rule, wider])
    #expect(try await fixture.finished(2))
    let range = try #require(fixture.reader.ranges.last)
    #expect(range.start == fixture.time.addingTimeInterval(-600))
    #expect(range.end == fixture.time.addingTimeInterval(4_500))
  }

  @Test func cachedEventsStartAndEndTheMatchAsTimePasses() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    let start = fixture.time.addingTimeInterval(600)
    fixture.reader.set([
      .init(start: start, end: start.addingTimeInterval(60), isAllDay: false)
    ])
    fixture.monitor.configure(rules: [rule])
    #expect(try await fixture.finished(1))
    let input = fixture.monitor.read()
    #expect(!rule.matches(input, now: fixture.time))
    #expect(rule.matches(input, now: start.addingTimeInterval(-300)))
    #expect(!rule.matches(input, now: start.addingTimeInterval(660)))
  }

  @Test func anOldOrExpiredCacheCantSayNoEventIsOn() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    let negated = TriggerRule(
      name: "Free",
      criteria: [.not(.calendarEvent(leadMinutes: 5, trailMinutes: 10, includeAllDay: false))])
    fixture.monitor.configure(rules: [negated])
    #expect(!negated.matches(fixture.monitor.read(), now: fixture.time))
    #expect(try await fixture.finished(1))
    #expect(negated.matches(fixture.monitor.read(), now: fixture.time))

    fixture.reader.hold()
    fixture.time += 901
    #expect(!negated.matches(fixture.monitor.read(), now: fixture.time))
    fixture.reader.release()
    #expect(try await stallTolerantWait { fixture.monitor.calendarEvents.isCurrent })
    #expect(negated.matches(fixture.monitor.read(), now: fixture.time))

    fixture.reader.hold()
    fixture.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    #expect(try await stallTolerantWait { !fixture.monitor.calendarEvents.isCurrent })
    #expect(!negated.matches(fixture.monitor.read(), now: fixture.time))
    fixture.reader.release()
    #expect(try await stallTolerantWait { fixture.monitor.calendarEvents.isCurrent })
  }

  @Test func aHeldNegatedRuleSurvivesTheFetchAfterAWake() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    let negated = TriggerRule(
      name: "Free",
      criteria: [.not(.calendarEvent(leadMinutes: 5, trailMinutes: 10, includeAllDay: false))])
    var evaluator = TriggerEvaluator()
    var engine = WakeEngine(now: fixture.time)
    func evaluate() {
      evaluator.reconcile(
        rules: [negated], inputs: fixture.monitor.read(), engine: &engine, now: fixture.time,
        uptime: 100)
    }
    fixture.monitor.configure(rules: [negated])
    #expect(try await fixture.finished(1))
    evaluate()
    let held = engine.holds.map(\.id)
    #expect(held.count == 1)

    fixture.reader.hold()
    fixture.workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
    #expect(try await stallTolerantWait { !fixture.monitor.calendarEvents.isCurrent })
    evaluate()
    #expect(engine.holds.map(\.id) == held)
    fixture.reader.release()
    #expect(try await fixture.finished(2))
    evaluate()
    #expect(engine.holds.map(\.id) == held)
    #expect(engine.takeHistoryEvents().count == 1)
  }

  @Test func aFetchIsPendingUntilItAnswersAndNotAgainAfterAFailure() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.reader.hold()
    fixture.reader.set(nil)
    fixture.monitor.configure(rules: [rule])
    #expect(fixture.monitor.read().calendarEventsPending)
    #expect(try await stallTolerantWait { fixture.reader.ranges.count == 1 })
    fixture.reader.release()
    #expect(try await fixture.finished(1))
    #expect(!fixture.monitor.read().calendarEventsPending)
    fixture.reader.hold()
    fixture.time += 301
    #expect(!fixture.monitor.read().calendarEventsPending)
    #expect(try await stallTolerantWait { fixture.reader.ranges.count == 2 })
    fixture.reader.release()
    #expect(try await fixture.finished(2))
  }

  @Test(arguments: [false, true])
  func aPendingFetchEndsWithStopOrAccessLoss(losesAccess: Bool) async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.reader.hold()
    fixture.monitor.configure(rules: [rule])
    #expect(fixture.monitor.read().calendarEventsPending)
    #expect(try await stallTolerantWait { fixture.reader.ranges.count == 1 })
    if losesAccess {
      fixture.source.permission = .denied
    } else {
      fixture.monitor.configure(rules: [])
    }
    #expect(!fixture.monitor.read().calendarEventsPending)
    #expect(!fixture.monitor.calendarEvents.isPending)
    fixture.reader.release()
    #expect(try await fixture.finished(1))
  }

  @Test func aChangeDuringAFetchDropsItsResult() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.reader.hold()
    fixture.reader.set([fixture.event])
    fixture.monitor.configure(rules: [rule])
    #expect(try await stallTolerantWait { fixture.reader.ranges.count == 1 })
    fixture.reader.set([])
    fixture.monitor.calendarEvents.invalidate()
    fixture.reader.release()
    #expect(try await fixture.finished(2))
    #expect(fixture.monitor.read().calendarEvents == [])
    #expect(fixture.changes == 1)
  }

  @Test(arguments: [false, true])
  func aFetchFinishingAfterStopOrAccessLossIsDropped(losesAccess: Bool) async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.reader.hold()
    fixture.reader.set([fixture.event])
    fixture.monitor.configure(rules: [rule])
    #expect(try await stallTolerantWait { fixture.reader.ranges.count == 1 })
    if losesAccess {
      fixture.source.permission = .denied
      fixture.source.changed?()
    } else {
      fixture.monitor.configure(rules: [])
    }
    fixture.reader.release()
    #expect(try await fixture.finished(1))
    #expect(fixture.monitor.read().calendarEvents == nil)
  }

  @Test func losingAccessClearsAtOnceAndRegainingItFetchesAgain() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.reader.set([fixture.event])
    fixture.monitor.configure(rules: [rule])
    #expect(try await fixture.finished(1))
    fixture.source.permission = .denied
    #expect(fixture.monitor.read().calendarEvents == nil)
    fixture.source.permission = .allowed
    fixture.source.changed?()
    #expect(try await fixture.finished(2))
    #expect(fixture.monitor.read().calendarEvents == [fixture.event])
    #expect(fixture.readers == 2)
  }

  @Test func aFailedReadIsNotRetriedOnEveryPoll() async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.reader.set(nil)
    fixture.monitor.configure(rules: [rule])
    #expect(try await fixture.finished(1))
    for _ in 0..<3 { #expect(fixture.monitor.read().calendarEvents == nil) }
    #expect(fixture.reader.ranges.count == 1)
  }

  @Test(arguments: [false, true])
  func pausingOrDisablingTheRuleStopsTheReader(pause: Bool) async throws {
    let fixture = CalendarFixture()
    defer { fixture.monitor.stop() }
    fixture.monitor.configure(rules: [rule])
    #expect(try await fixture.finished(1))
    var inactive = rule
    if pause {
      inactive.pausedUntil = Date().addingTimeInterval(3_600)
    } else {
      inactive.enabled = false
    }
    fixture.monitor.configure(rules: [inactive])
    fixture.time += 600
    fixture.store.post(name: .EKEventStoreChanged, object: nil)
    #expect(fixture.monitor.read().calendarEvents == nil)
    #expect(fixture.monitor.pollingInterval == nil)
    #expect(fixture.reader.ranges.count == 1)
  }

  @Test(arguments: [
    (0, 0, "During a calendar event"), (5, 0, "During a calendar event (5 min before)"),
    (5, 10, "During a calendar event (5 min before, 10 min after)"),
  ])
  func summaryNamesNonZeroMinutes(lead: Int, trail: Int, summary: String) {
    #expect(
      TriggerCriterion.calendarEvent(leadMinutes: lead, trailMinutes: trail, includeAllDay: false)
        .summary == summary)
  }

  #if DEBUG
    @Test(arguments: [
      CalendarPermission.notDetermined, .allowed, .denied, .restricted, .writeOnly,
    ])
    func editorRendersEachStatusWithoutPrompting(permission: CalendarPermission) throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let fixture = CalendarFixture()
      fixture.source.permission = permission
      fixture.access.refresh()
      var criterion = TriggerCriterion.calendarEvent(
        leadMinutes: 5, trailMinutes: 0, includeAllDay: false)
      let editor = CalendarConditionEditor(
        criterion: Binding(get: { criterion }, set: { criterion = $0 }), lead: 5, trail: 0,
        all: false, access: fixture.access)
      let host = NSHostingView(rootView: editor)
      host.setFrameSize(host.fittingSize)
      host.layoutSubtreeIfNeeded()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      #expect(bitmap.pixelsHigh > 0)
      #expect(fixture.source.requests == 0 && fixture.readers == 0)
      if permission == .notDetermined {
        try editor.inspect().find(button: "Allow Calendar access").tap()
        #expect(fixture.source.requests == 1 && fixture.readers == 0)
      }
    }
  #endif
}
