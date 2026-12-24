import AppKit
import DilatedCore
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

@MainActor struct NegatedTriggerUITests {
  private func rule(_ criterion: TriggerCriterion) -> TriggerRule {
    TriggerRule(name: "Test", criteria: [criterion])
  }

  @Test func requirementsAreTheSameForAConditionAndItsNegation() {
    let conditions: [TriggerCriterion] = [
      .application(bundleID: "a", frontmostOnly: false), .cpu(percent: 1, atLeast: true),
      .networkThroughput(kilobytesPerSecond: 1, atLeast: true),
      .diskThroughput(kilobytesPerSecond: 1, atLeast: true), .idle(seconds: 1, atLeast: true),
      .volume(path: "/"), .audioOutput(uid: "a", name: "A"),
      .usb(device: .init(vendorID: 1, productID: 1), name: "D"), .wifi(ssid: Data([1])),
      .bluetooth(device: nil, name: ""), .mediaInUse(source: .either),
      .audioPlaying, .remoteSession(kind: .either),
      .calendarEvent(leadMinutes: 5, trailMinutes: 6, includeAllDay: false),
    ]
    for condition in conditions {
      #expect(
        TriggerRequirements(criteria: [.not(condition)])
          == TriggerRequirements(criteria: [condition]))
      #expect(TriggerRequirements(criteria: [condition]) != TriggerRequirements())
    }
  }

  @Test func aNegatedScheduleHasTheSameBoundaries() throws {
    let schedule = TriggerCriterion.schedule(
      .init(weekdays: [2, 4], startMinute: 540, endMinute: 1020))
    let now = Date(timeIntervalSince1970: 2_000_000_000)
    let plain = try #require(AppModel.triggerBoundary(for: [rule(schedule)], after: now))
    #expect(AppModel.triggerBoundary(for: [rule(.not(schedule))], after: now) == plain)
  }

  @Test func negatedSummariesSayNot() {
    #expect(TriggerCriterion.not(.power(onBattery: true)).summary == "Not: On battery")
  }

  @Test func theToggleStateSurvivesReplacingTheInnerCondition() {
    var criterion = TriggerCriterion.power(onBattery: true)
    criterion.negated = true
    #expect(criterion == .not(.power(onBattery: true)))
    criterion.inner = .mirrored(true)
    #expect(criterion == .not(.mirrored(true)))
    criterion.negated = false
    criterion.inner = .mirrored(false)
    #expect(criterion == .mirrored(false))
  }

  #if MAS_CHANNEL
    @Test func negatedProcessRulesNeverMatchInTheAppStoreEdition() {
      let monitor = TriggerMonitor(readPower: { .init() }, changed: {})
      defer { monitor.stop() }
      let negated = rule(.not(.process(name: "not-a-real-process")))
      monitor.configure(rules: [negated])
      let input = monitor.read()
      #expect(!input.processesAvailable)
      #expect(!negated.matches(input, now: Date()))
    }
  #else
    private final class Gate: @unchecked Sendable {
      private let semaphore = DispatchSemaphore(value: 0)
      func release() { semaphore.signal() }
      func scan() -> [NativeProcess] {
        semaphore.wait()
        return [
          NativeProcess(
            id: getpid(), name: "other", path: "/bin/other",
            identity: ProcessIdentity(pid: 900_100, startedAtMicroseconds: 1))
        ]
      }
    }

    @Test func aNegatedProcessRuleWaitsForACurrentScan() async throws {
      let gate = Gate()
      let workspace = NotificationCenter()
      let monitor = TriggerMonitor(
        readPower: { .init() }, readProcesses: { gate.scan() },
        workspaceNotifications: workspace, changed: {})
      // Enough permits that no scan stays blocked after the test.
      defer {
        monitor.stop()
        for _ in 0..<50 { gate.release() }
      }
      let make = rule(.not(.process(name: "make")))
      let ninja = rule(.not(.process(name: "ninja")))
      func matches(_ rule: TriggerRule) -> Bool { rule.matches(monitor.read(), now: Date()) }
      func scanApplied() async throws {
        let before = monitor.scansApplied
        _ = monitor.read()
        gate.release()
        #expect(try await stallTolerantWait { monitor.scansApplied > before })
      }

      monitor.configure(rules: [make])
      #expect(!matches(make))
      try await scanApplied()
      #expect(matches(make))

      // A newly watched process waits for a scan that starts after the change.
      monitor.configure(rules: [make, ninja])
      #expect(!matches(ninja))
      // The first of these can be a scan that was already running.
      try await scanApplied()
      try await scanApplied()
      #expect(matches(ninja))

      workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
      #expect(try await stallTolerantWait { !matches(make) })
      try await scanApplied()
      try await scanApplied()
      #expect(matches(make))

      monitor.stop()
      #expect(!matches(make))
      monitor.configure(rules: [make])
      #expect(!matches(make))
    }

    @Test func anUnreadableProcessKeepsItsNegationFromMatching() async throws {
      let monitor = TriggerMonitor(
        readPower: { .init() },
        readProcesses: {
          [
            NativeProcess(
              id: getpid(), name: "other", path: "/bin/other",
              identity: ProcessIdentity(pid: 900_101, startedAtMicroseconds: 1))
          ]
        }, readUnreadableNames: { ["rootd"] }, workspaceNotifications: NotificationCenter(),
        changed: {})
      defer { monitor.stop() }
      let hidden = rule(.not(.process(name: "rootd")))
      let absent = rule(.not(.process(name: "make")))
      monitor.configure(rules: [hidden, absent])
      #expect(try await stallTolerantWait { absent.matches(monitor.read(), now: Date()) })
      #expect(!hidden.matches(monitor.read(), now: Date()))
    }

    @Test func launchdIsListedAsUnreadable() {
      #expect(ProcessCatalog.unreadableNames().contains("launchd") || getuid() == 0)
    }
  #endif

  #if DEBUG
    @Test func theEditorTogglesNegationAndKeepsItAcrossKindChanges() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      var saved: TriggerRule?
      var mounted: TriggerRuleEditor?
      var criterion: (any View)?
      defer {
        mounted = nil
        criterion = nil
      }
      var editor = TriggerRuleEditor(
        rule: rule(.power(onBattery: true)), save: { saved = $0 }, remove: {})
      editor.didAppear = { mounted = $0 }
      editor.criterionDidAppear = { criterion = $0 }
      let host = NSHostingView(rootView: editor)
      try render(host)
      func toggle() throws -> InspectableView<ViewType.Toggle> {
        try #require(mounted).inspect().find(ViewType.Toggle.self) {
          try $0.labelView().text().string() == "Match when this isn't true"
        }
      }
      func save() throws -> [TriggerCriterion]? {
        try #require(mounted).inspect().find(button: "Save").tap()
        return saved?.criteria
      }
      let caption = "If Dilated can't check this condition, the trigger doesn't match."
      #expect((try? #require(mounted).inspect().find(text: caption)) == nil)
      try toggle().tap()
      try render(host)
      _ = try #require(mounted).inspect().find(text: caption)
      #expect(try save() == [.not(.power(onBattery: true))])

      let picker = try #require(criterion).inspect().find(ViewType.Picker.self) {
        try $0.labelView().text().string() == "Condition"
      }
      try picker.select(value: TriggerKind.mirrored)
      try render(host)
      #expect(try save() == [.not(.mirrored(true))])
      try toggle().tap()
      try render(host)
      #expect(try save() == [.mirrored(true)])
    }

    @Test func conditionCardsHaveEqualWidths() async throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      var widths: [UUID: CGFloat] = [:]
      let rule = TriggerRule(
        name: "Widths",
        criteria: [
          .power(onBattery: true), .not(.mirrored(true)),
          .schedule(.init(weekdays: [2], startMinute: 0, endMinute: 60)),
        ])
      var editor = TriggerRuleEditor(rule: rule, save: { _ in }, remove: {})
      editor.cardDidResize = { widths[$0] = $1 }
      let host = NSHostingView(rootView: editor)
      let window = NSWindow(
        contentRect: NSRect(x: 0, y: 0, width: 560, height: 600), styleMask: [],
        backing: .buffered, defer: false)
      window.isReleasedWhenClosed = false
      window.contentView = host
      defer { window.close() }
      try render(host)
      #expect(try await stallTolerantWait { widths.count == 3 })
      #expect(Set(widths.values).count == 1)
      #expect((widths.values.first ?? 0) > 400)
    }

    private func render(_ view: NSView) throws {
      view.setFrameSize(view.fittingSize)
      view.layoutSubtreeIfNeeded()
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
    }
  #endif
}
