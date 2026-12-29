import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor struct SettingsContentInteractionTests {
    @Test(arguments: ["30, ", ""])
    func closingThePanelCommitsTheDurationPresetsLikeLeavingTheField(draft: String) throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      let originalPresets = model.settings.presets
      let controller = SettingsWindow(model: model)
      defer { controller.close() }
      let window = try #require(controller.window)
      let host = try #require(controller.hostingViewForTesting as? NSHostingView<SettingsContent>)
      controller.markPresented()
      controller.navigation.show(.keepAwake)
      try render(host)
      let field = try #require(
        descendants(of: host).compactMap { $0 as? NSTextField }.first {
          $0.placeholderString == "15, 30, 60"
        })
      try #require(window.makeFirstResponder(field))
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.insertText(
        draft, replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      try render(host)
      try #require(field.stringValue == draft)
      #expect(model.settings.presets == originalPresets)
      controller.navigation.closePanel()
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      try render(host)
      #expect(model.settings.presets == originalPresets)
      #expect(!window.isVisible)
    }

    @Test func closingThePanelSavesAValidDurationPresetsDraft() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      let controller = SettingsWindow(model: model)
      defer { controller.close() }
      let window = try #require(controller.window)
      let host = try #require(controller.hostingViewForTesting as? NSHostingView<SettingsContent>)
      controller.markPresented()
      controller.navigation.show(.keepAwake)
      try render(host)
      let field = try #require(
        descendants(of: host).compactMap { $0 as? NSTextField }.first {
          $0.placeholderString == "15, 30, 60"
        })
      try #require(window.makeFirstResponder(field))
      let editor = try #require(field.currentEditor() as? NSTextView)
      editor.insertText(
        "5, 45", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      try render(host)
      controller.navigation.closePanel()
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      try render(host)
      #expect(model.settings.presets == [5, 45])
    }

    @Test func closingTheWindowKeepsAnUnsavedPresetsDraftButNotAStaleField() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      let controller = SettingsWindow(model: model)
      defer { controller.close() }
      let window = try #require(controller.window)
      let host = try #require(controller.hostingViewForTesting as? NSHostingView<SettingsContent>)
      func field() throws -> NSTextField {
        try #require(
          descendants(of: host).compactMap { $0 as? NSTextField }.first {
            $0.placeholderString == "15, 30, 60"
          })
      }
      func reopen() throws {
        controller.windowWillClose(.init(name: NSWindow.willCloseNotification))
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        controller.markPresented()
        controller.navigate(to: .keepAwake)
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        try render(host)
      }
      controller.markPresented()
      controller.navigate(to: .keepAwake)
      try render(host)
      try #require(window.makeFirstResponder(try field()))
      let editor = try #require(try field().currentEditor() as? NSTextView)
      editor.insertText(
        "30, ", replacementRange: NSRange(location: 0, length: editor.string.utf16.count))
      try render(host)
      try reopen()
      #expect(try field().stringValue == "30, ")

      controller.windowWillClose(.init(name: NSWindow.willCloseNotification))
      RunLoop.main.run(until: Date().addingTimeInterval(0.1))
      try #require(model.applyPresets(text: "10, 20"))
      try reopen()
      #expect(try field().stringValue == AppModel.presetsText(model.settings.presets))
    }

    @Test func sidebarSymbolsStayHiddenFromAccessibility() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      model.settings.onboardingComplete = true
      var mounted: SettingsContent?
      defer { mounted = nil }
      var content = SettingsContent(model: model, navigation: .loaded())
      content.didAppear = { mounted = $0 }
      let host = NSHostingView(rootView: content)
      host.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
      try render(host)
      let live = try #require(mounted)
      for page in SettingsPage.mainPages {
        let button = try live.inspect().find(ViewType.Button.self) {
          try $0.accessibilityLabel().string() == String(localized: page.title)
        }
        #expect(try button.labelView().find(ViewType.Image.self).accessibilityHidden())
      }
    }

    @Test func defaultDurationOutsideThePresetsIsAnOptionAndSelected() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      model.settings.presets = [15, 30, 60]
      model.settings.defaultMinutes = 45
      var mounted: SettingsContent?
      defer { mounted = nil }
      var content = SettingsContent(model: model, navigation: .loaded())
      content.didAppear = { mounted = $0 }
      let host = NSHostingView(rootView: content)
      host.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
      try render(host)
      let live = try #require(mounted)
      live.navigation.show(.keepAwake)
      try render(host)
      let picker = try #require(mounted).inspect().find(ViewType.Picker.self) {
        try $0.labelView().text().string() == "Keep awake for"
      }
      #expect(try picker.selectedValue(Int.self) == 45)
      let option = try picker.find(text: "45 minutes")
      #expect(try option.tag() as? Int == 45)
      #expect(model.settings.presets == [15, 30, 60] && model.settings.defaultMinutes == 45)
    }

    @Test func advancedPageResetsAllSettingsOnlyAfterConfirmation() async throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      model.settings.defaultMinutes = 45
      var mounted: SettingsContent?
      defer { mounted = nil }
      var content = SettingsContent(model: model, navigation: .loaded())
      content.didAppear = { mounted = $0 }
      let host = NSHostingView(rootView: content)
      host.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
      try render(host)
      try #require(mounted).navigation.show(.advanced)
      try render(host)
      _ = try #require(mounted).inspect().find(text: "Export diagnostics")
      let reset = try #require(mounted).inspect().find(button: "Reset preferences…")
      try reset.tap()
      try render(host)
      #expect(model.settings.defaultMinutes == 45)
      let alert = try #require(mounted).inspect().find(button: "Reset preferences…").alert()
      _ = try alert.title().string()
      #expect(!(try alert.message().text().string()).contains("Closed-lid mode is on"))
      try alert.actions().find(button: "Reset settings").tap()
      try await settle { model.settings.defaultMinutes == AppSettings().defaultMinutes }
      try render(host)
      #expect(model.settings.defaultMinutes == AppSettings().defaultMinutes)
      let recovery = directory.appendingPathComponent("recovery")
      #expect(try FileManager.default.contentsOfDirectory(atPath: recovery.path).count == 1)
      _ = try #require(mounted).inspect().find(ViewType.Text.self) {
        try $0.string().hasPrefix("Settings reset. Previous settings: ")
      }
    }

    @Test func resetConfirmationNamesClosedLidOnlyWhileItIsOn() async throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let transport = LocalClosedLidTransport(
        power: SettingsLidPower(),
        environment: {
          .init(powerSource: .ac, batteryPercent: 100, thermal: .nominal, lidClosed: false)
        },
        tickInterval: .seconds(3600))
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() },
        closedLid: ClosedLidController(transport: transport),
        closedLidPermission: readyPermissionModel())
      defer { model.shutdown() }
      model.settings.closedLidBatteryFloor = 30
      model.start(duration: 600)
      let holdID = try #require(model.engine.holds.first?.id)
      try await model.setClosedLid(id: holdID, enabled: true)
      #expect(model.resetEndsClosedLid)
      #expect(model.closedLidOverview == "Closed lid is on for this run of Dilated.")
      var mounted: SettingsContent?
      defer { mounted = nil }
      var content = SettingsContent(model: model, navigation: .loaded())
      content.didAppear = { mounted = $0 }
      let host = NSHostingView(rootView: content)
      host.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
      try render(host)
      try #require(mounted).navigation.show(.advanced)
      try render(host)
      try #require(mounted).inspect().find(button: "Reset preferences…").tap()
      try render(host)
      let alert = try #require(mounted).inspect().find(button: "Reset preferences…").alert()
      #expect(try alert.message().text().string().hasPrefix("Closed-lid mode is on. "))
      try alert.actions().find(button: "Reset settings").tap()
      try await settle { model.settings.closedLidBatteryFloor == 20 && !model.resetEndsClosedLid }
      #expect(model.engine.holds.map(\.id) == [holdID])
      #expect(!model.engine.desiredState.closedLid)
    }

    @Test func thePageAndThePanelShareOneRecoveryAlert() async throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("broken".utf8).write(to: directory.appendingPathComponent("settings.json"))
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      try #require(model.settingsRecoveryIssue != nil)
      var mounted: SettingsContent?
      defer { mounted = nil }
      var content = SettingsContent(model: model, navigation: .loaded())
      content.didAppear = { mounted = $0 }
      let host = NSHostingView(rootView: content)
      host.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
      try render(host)
      try #require(mounted).navigation.show(.general)
      try render(host)
      let buttons = try #require(mounted).inspect().findAll(ViewType.Button.self) {
        try $0.labelView().text().string() == "Reset unreadable settings…"
      }
      try #require(buttons.count == 2)
      for button in buttons { #expect(throws: (any Error).self) { try button.alert() } }
      try buttons[1].tap()
      try render(host)
      let alert = try #require(mounted).inspect().find(ViewType.ZStack.self).alert()
      try alert.actions().find(button: "Reset settings").tap()
      try await settle { model.settingsRecoveryIssue == nil }
      #expect(model.settingsRecoveryIssue == nil)
    }

    @Test func overviewNamesHoldSourcesTheSameWayAsStatistics() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
        UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
      defer { model.shutdown() }
      model.settings.onboardingComplete = true
      model.settings.defaultMinutes = 0
      model.automaticStart(label: "After wake")
      try #require(model.engine.holds.count == 1)
      var mounted: SettingsContent?
      defer { mounted = nil }
      var content = SettingsContent(model: model, navigation: .loaded())
      content.didAppear = { mounted = $0 }
      let host = NSHostingView(rootView: content)
      host.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
      try render(host)
      let live = try #require(mounted)
      let texts = try live.inspect().findAll(ViewType.Text.self).compactMap { try? $0.string() }
      #expect(texts.contains { $0.hasPrefix("Command line, since ") })
      #expect(!texts.contains { $0.hasPrefix("cli") })
    }

    @Test func everyHoldSourceHasAFriendlyName() {
      let sources: [HoldSource] = [
        .manual, .cli, .lease, .runner, .url, .trigger, .shortcut, .appleScript,
      ]
      let names = sources.map(\.displayName)
      #expect(
        names == [
          "Manual", "Command line", "Agent session", "Command", "Automation link", "Trigger",
          "Shortcut", "AppleScript",
        ])
      #expect(zip(sources, names).allSatisfy { $0.rawValue != $1 })
    }

    private func descendants(of root: NSView) -> [NSView] {
      [root] + root.subviews.flatMap { descendants(of: $0) }
    }

    private func settle(_ condition: @MainActor () -> Bool) async throws {
      _ = try await stallTolerantWait(poll: .milliseconds(5), condition)
      #expect(condition())
    }

    private func render(_ view: NSView) throws {
      view.layoutSubtreeIfNeeded()
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
    }
  }
  private actor SettingsLidPower: ClosedLidPowerControlling {
    private var disabled = false
    func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
      self.disabled = disabled
      return await readback()
    }
    func readback() async -> ClosedLidReadback {
      .init(effectiveDisabled: disabled, storedDisabled: disabled)
    }
    func sleep() async throws {}
  }
#endif
