import AppKit
import DilatedCore
import Foundation
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

@MainActor private final class FakeRemoteSessions {
  var usage: RemoteSessionUsage? = RemoteSessionUsage(ssh: false, screenSharing: false)
  var uptime: TimeInterval = 100
  var reads = 0
  func read() -> RemoteSessionUsage? {
    reads += 1
    return usage
  }
}

@MainActor struct RemoteSessionMonitorTests {
  private let rule = TriggerRule(name: "Remote", criteria: [.remoteSession(kind: .either)])

  private func monitor(
    _ fake: FakeRemoteSessions, installPollTimer: @escaping (Timer) -> Void = { _ in }
  ) -> TriggerMonitor {
    TriggerMonitor(
      readPower: { .init() }, readUptime: { fake.uptime }, readRemoteSessions: fake.read,
      workspaceNotifications: NotificationCenter(), installPollTimer: installPollTimer,
      changed: {})
  }

  @Test func readsAndPollsOnlyWhileAnEnabledUnpausedRuleNeedsIt() {
    let fake = FakeRemoteSessions()
    let monitor = monitor(fake)
    defer { monitor.stop() }
    #expect(monitor.read().remoteSessions == nil && fake.reads == 0)
    #expect(monitor.pollingInterval == nil)
    monitor.configure(rules: [rule])
    #expect(monitor.pollingInterval == 5)
    #expect(monitor.read().remoteSessions == fake.usage && fake.reads == 1)
    var disabled = rule
    disabled.enabled = false
    var paused = rule
    paused.pausedUntil = Date().addingTimeInterval(3_600)
    for inactive in [disabled, paused] {
      monitor.configure(rules: [inactive])
      #expect(monitor.pollingInterval == nil)
      #expect(monitor.read().remoteSessions == nil && fake.reads == 1)
    }
    // The cached reading was dropped, so the same instant reads again.
    monitor.configure(rules: [rule])
    #expect(monitor.read().remoteSessions != nil && fake.reads == 2)
  }

  @Test func readingsUnderFourSecondsOldAreReused() {
    let fake = FakeRemoteSessions()
    let monitor = monitor(fake)
    defer { monitor.stop() }
    monitor.configure(rules: [rule])
    #expect(!rule.matches(monitor.read(), now: Date()))
    fake.usage = RemoteSessionUsage(ssh: true, screenSharing: false)
    fake.uptime += 3.9
    #expect(!rule.matches(monitor.read(), now: Date()) && fake.reads == 1)
    fake.uptime += 0.1
    #expect(rule.matches(monitor.read(), now: Date()) && fake.reads == 2)
  }

  @Test func thePollEndsTheHoldWhenTheReadFails() throws {
    let fake = FakeRemoteSessions()
    fake.usage = RemoteSessionUsage(ssh: false, screenSharing: true)
    var timer: Timer?
    var evaluator = TriggerEvaluator()
    var engine = WakeEngine()
    let monitor = monitor(fake, installPollTimer: { timer = $0 })
    defer { monitor.stop() }
    monitor.configure(rules: [rule])
    evaluator.reconcile(rules: [rule], inputs: monitor.read(), engine: &engine)
    #expect(engine.holds.map(\.label) == [rule.name])
    #expect(try #require(timer).timeInterval == 5)
    fake.usage = nil
    fake.uptime += 5
    evaluator.reconcile(rules: [rule], inputs: monitor.read(), engine: &engine)
    #expect(engine.holds.isEmpty)
  }

  @Test func nativeReaderReadsTheProcessTable() {
    #expect(RemoteSessionReader.read() != nil)
  }

  #if DEBUG
    @Test(arguments: [
      (RemoteSessionKind.either, "SSH or Screen Sharing session"),
      (.ssh, "SSH session"),
      (.screenSharing, "Screen Sharing session"),
    ])
    func editorAndSummaryCoverEachKind(kind: RemoteSessionKind, summary: String) throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      #expect(TriggerCriterion.remoteSession(kind: kind).summary == summary)
      let original = TriggerRule(name: "Remote", criteria: [.remoteSession(kind: .either)])
      var saved: TriggerRule?
      var mounted: TriggerRuleEditor?
      var criterion: (any View)?
      defer {
        mounted = nil
        criterion = nil
      }
      var editor = TriggerRuleEditor(rule: original, save: { saved = $0 }, remove: {})
      editor.didAppear = { mounted = $0 }
      editor.criterionDidAppear = { criterion = $0 }
      let host = NSHostingView(rootView: editor)
      try render(host)
      let live = try #require(criterion)
      let condition = try live.inspect().find(ViewType.Picker.self) {
        try $0.labelView().text().string() == "Condition"
      }
      let options = condition.findAll(ViewType.Text.self).compactMap { try? $0.string() }
      #expect(options.contains("Remote session"))
      let watch = try live.inspect().find(ViewType.Picker.self) {
        try $0.labelView().text().string() == "Watch"
      }
      let watched = watch.findAll(ViewType.Text.self).compactMap { try? $0.string() }
      for title in ["SSH or Screen Sharing", "SSH", "Screen Sharing"] {
        #expect(watched.contains(title))
      }
      try watch.select(value: kind)
      try render(host)
      try #require(mounted).inspect().find(button: "Save").tap()
      #expect(saved?.criteria == [.remoteSession(kind: kind)])
    }

    private func render(_ view: NSView) throws {
      view.setFrameSize(view.fittingSize)
      view.layoutSubtreeIfNeeded()
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
    }
  #endif
}
