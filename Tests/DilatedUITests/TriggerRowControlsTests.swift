import AppKit
import DilatedControl
import DilatedCore
import Foundation
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor struct TriggerRowControlsTests {
    /// The Triggers page mounted in a real hosting view, which `Group(subviews:)` needs before
    /// ViewInspector can see the row controls.
    @MainActor private final class Page {
      private final class Box { var value: SettingsContent? }
      let model: AppModel
      let directory: URL
      private let host: NSHostingView<SettingsContent>
      private let box = Box()

      init(rules: [TriggerRule]) throws {
        _ = NSApplication.shared
        FontRegistry.registerBundledFonts()
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(
          UUID().uuidString)
        model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
        for rule in rules { try model.saveTrigger(rule) }
        var content = SettingsContent(model: model)
        let box = box
        content.didAppear = { box.value = $0 }
        host = NSHostingView(rootView: content)
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
        try render()
        try live().inspect().find(ViewType.Button.self) {
          try $0.accessibilityLabel().string() == "Triggers"
        }.tap()
        try render()
      }
      func live() throws -> SettingsContent { try #require(box.value) }
      func render() throws {
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
      }
      func toggle() throws -> InspectableView<ViewType.Toggle> {
        try live().inspect().find(ViewType.Toggle.self) {
          try $0.labelView().text().string() == "Enable Studio"
        }
      }
      func pause(_ title: String) throws {
        try live().inspect().find(ViewType.Menu.self) {
          try $0.accessibilityLabel().string() == "Pause Studio"
        }.find(button: title).tap()
        try render()
      }
      func close() {
        model.shutdown()
        try? FileManager.default.removeItem(at: directory)
      }
    }
    private func rule(enabled: Bool) -> TriggerRule {
      var rule = TriggerRule(name: "Studio", criteria: [.power(onBattery: false)])
      rule.enabled = enabled
      return rule
    }

    @Test(arguments: [false, true])
    func rowToggleStoresTheNewEnabledValue(initial: Bool) throws {
      let page = try Page(rules: [rule(enabled: initial)])
      defer { page.close() }
      try page.toggle().tap()
      #expect(page.model.triggerRules.first?.enabled == !initial)
    }

    @Test func rowToggleKeepsAFocusClaimTakenAfterTheRowRendered() throws {
      let stored = rule(enabled: false)
      let page = try Page(rules: [stored])
      defer { page.close() }
      let toggle = try page.toggle()
      try page.model.applyFocusRule(id: stored.id)
      try toggle.tap()
      #expect(page.model.triggerRules.first?.focusControlled == true)
    }

    @Test(arguments: [("5 minutes", 300.0), ("1 hour", 3600.0)])
    func pauseMenuStoresAPauseWindow(title: String, seconds: Double) throws {
      let page = try Page(rules: [rule(enabled: true)])
      defer { page.close() }
      let before = Date()
      try page.pause(title)
      let until = try #require(page.model.triggerRules.first?.pausedUntil)
      let offset = until.timeIntervalSince(before)
      #expect(offset >= seconds - 1 && offset <= seconds + 30)
      #expect(page.model.triggerRules.first?.enabled == true)
    }

    @Test func pauseUntilTomorrowStoresTheNextMidnight() throws {
      let page = try Page(rules: [rule(enabled: true)])
      defer { page.close() }
      try page.pause("Until tomorrow")
      let until = try #require(page.model.triggerRules.first?.pausedUntil)
      #expect(until > Date())
      #expect(until == Calendar.current.startOfDay(for: until))
    }

    @Test func pauseMenuTurnOffDisablesTheRule() throws {
      let page = try Page(rules: [rule(enabled: true)])
      defer { page.close() }
      try page.pause("Turn off")
      #expect(page.model.triggerRules.first?.enabled == false)
    }

    @Test func pauseMenuResumeClearsAnActivePause() throws {
      let page = try Page(rules: [rule(enabled: true)])
      defer { page.close() }
      try page.pause("1 hour")
      #expect(page.model.triggerRules.first?.pausedUntil != nil)
      try page.pause("Resume this trigger")
      #expect(page.model.triggerRules.first?.pausedUntil == nil)
    }

    @Test func rowControlsForARemovedRuleSaveNothing() throws {
      let stored = rule(enabled: true)
      let page = try Page(rules: [stored])
      defer { page.close() }
      let turnOff = try page.live().inspect().find(ViewType.Menu.self) {
        try $0.accessibilityLabel().string() == "Pause Studio"
      }.find(button: "Turn off")
      page.model.removeTrigger(id: stored.id)
      try turnOff.tap()
      #expect(page.model.triggerRules.isEmpty)
    }
  }
#endif
