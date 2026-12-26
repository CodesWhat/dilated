import AppKit
import DilatedControl
import DilatedCore
import ServiceManagement
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

@MainActor private final class FirstRunLoginService: LoginItemService {
  var state = SMAppService.Status.notRegistered
  var status: SMAppService.Status { state }
  var registers = 0
  var unregisters = 0
  var openedSettings = 0
  var registerFails = false
  func register() throws {
    registers += 1
    if registerFails { throw CocoaError(.fileWriteUnknown) }
    state = .enabled
  }
  func unregister() throws {
    unregisters += 1
    state = .notRegistered
  }
  func openSystemSettings() { openedSettings += 1 }
}

#if DEBUG
  @MainActor struct FirstRunCardTests {
    private func directory() -> URL {
      FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    private func shownStrings(_ view: some View) throws -> [String] {
      try view.inspect().findAll(ViewType.Text.self).compactMap { try? $0.string() }
    }

    private func render(_ view: NSView, size: NSSize = NSSize(width: 760, height: 700)) throws {
      view.setFrameSize(size)
      view.layoutSubtreeIfNeeded()
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
    }

    private struct Mounted {
      var card: FirstRunCard
      var host: NSHostingView<FirstRunCard>
    }

    /// Mounts the card against a fresh model and returns it with everything a test needs to watch.
    private func mount(
      model: AppModel, navigation: SettingsNavigation = SettingsNavigation(),
      login: FirstRunLoginService = FirstRunLoginService(), home: URL? = nil,
      executable: URL? = nil
    ) throws -> Mounted {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      var live: FirstRunCard?
      var card = FirstRunCard(
        model: model, navigation: navigation, loginItem: LoginItem(service: login))
      #if !MAS_CHANNEL
        card.agentSetup = FirstRunAgentSetup(
          home: home ?? directory(),
          executable: executable ?? URL(fileURLWithPath: "/nonexistent/dilated"))
      #endif
      card.didAppear = { live = $0 }
      let host = NSHostingView(rootView: card)
      try render(host)
      return Mounted(card: try #require(live), host: host)
    }

    private func freshModel(_ directory: URL) -> AppModel {
      AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    }

    @Test func cardHasGlyphClicksLoginAndClosedLidRowsAndWritesSettings() throws {
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      let navigation = SettingsNavigation()
      let mounted = try mount(model: model, navigation: navigation)
      let inspected = try mounted.card.inspect()

      for glyph in Glyph.allCases {
        _ = try inspected.find(ViewType.Button.self) {
          try $0.accessibilityLabel().string() == glyph.label
        }
      }
      let other = try #require(Glyph.allCases.first { $0 != model.settings.glyph })
      try inspected.find(ViewType.Button.self) {
        try $0.accessibilityLabel().string() == other.label
      }.tap()
      #expect(model.settings.glyph == other && !model.settings.useCustomGlyph)

      let before = model.settings.swapClicks
      try inspected.find(ViewType.Picker.self).select(value: !before)
      #expect(model.settings.swapClicks == !before)

      _ = try inspected.find(ViewType.Toggle.self)
      try inspected.find(button: "Set up closed-lid…").tap()
      #expect(navigation.page == .closedLid)

      #expect(!model.settings.onboardingComplete)
      try inspected.find(button: "Look around").tap()
      #expect(model.settings.onboardingComplete && model.engine.holds.isEmpty)
    }

    @Test func tryingItStartsOneHourAndFinishesFirstLaunch() throws {
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      try mount(model: model).card.inspect().find(button: "Try it for 1 hour").tap()
      #expect(model.settings.onboardingComplete)
      let hold = try #require(model.engine.holds.first)
      let length = try #require(hold.expiry).timeIntervalSince(hold.createdAt)
      #expect(abs(length - 3600) < 1)
    }

    @Test func showingTheCardRequestsNoPermissionAndTouchesNothing() throws {
      let directory = directory()
      let home = directory.appendingPathComponent("home")
      defer { try? FileManager.default.removeItem(at: directory) }
      try FileManager.default.createDirectory(
        at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
      let model = freshModel(directory)
      defer { model.shutdown() }
      let login = FirstRunLoginService()
      let navigation = SettingsNavigation()
      let mounted = try mount(model: model, navigation: navigation, login: login, home: home)
      _ = try shownStrings(mounted.card)
      #expect(login.registers == 0 && login.unregisters == 0 && login.openedSettings == 0)
      #expect(navigation.page == .overview && navigation.pane == nil)
      #expect(!model.closedLidPermission.busy && !model.closedLid.busy)
      #expect(
        !FileManager.default.fileExists(
          atPath: home.appendingPathComponent(".claude/settings.json").path))
      #expect(!model.settings.onboardingComplete)
    }

    @Test func launchAtLoginToggleRegistersOnlyWhenFlipped() throws {
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      let login = FirstRunLoginService()
      let mounted = try mount(model: model, login: login)
      try mounted.card.inspect().find(ViewType.Toggle.self).tap()
      #expect(login.registers == 1 && login.openedSettings == 0)
    }

    @Test func launchAtLoginSwitchStaysOffWhenRegisterFails() throws {
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      let login = FirstRunLoginService()
      login.registerFails = true
      let mounted = try mount(model: model, login: login)
      try mounted.card.inspect().find(ViewType.Toggle.self).tap()
      #expect(login.registers == 1)
      #expect(try !mounted.card.inspect().find(ViewType.Toggle.self).isOn())
      #expect(model.message?.hasPrefix("Couldn’t update Open at login") == true)
    }

    @Test(arguments: Glyph.allCases) func introClickInstructionsFollowTheClickPicker(glyph: Glyph)
      throws
    {
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      model.settings.glyph = glyph
      let mounted = try mount(model: model)
      let inspected = try mounted.card.inspect()
      let left = try shownStrings(mounted.card).joined(separator: "\n")
      #expect(
        left.contains(
          "Click the Dilated icon in the menu bar to open Dilated. Right-click to start"))
      try inspected.find(ViewType.Picker.self).select(value: true)
      let right = try shownStrings(mounted.card).joined(separator: "\n")
      #expect(
        right.contains(
          "Click the Dilated icon in the menu bar to start or stop. Right-click to open"))
    }

    @Test func loginDetailRefreshesWhenTheAppBecomesActive() throws {
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      let login = FirstRunLoginService()
      login.state = .requiresApproval
      let mounted = try mount(model: model, login: login)
      #expect(try shownStrings(mounted.card).contains { $0.hasPrefix("Waiting for approval") })
      login.state = .enabled
      #expect(try shownStrings(mounted.card).contains { $0.hasPrefix("Waiting for approval") })
      NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
      try render(mounted.host)
      let after = try shownStrings(mounted.card)
      #expect(!after.contains { $0.hasPrefix("Waiting for approval") })
      #expect(after.contains { $0.hasPrefix("Dilated starts when you log in") })
    }

    @Test func closedLidRowCopyMatchesTheChannel() throws {
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      let strings = try shownStrings(try mount(model: model).card)
      #expect(strings.contains("Keep working with the lid closed"))
      #if MAS_CHANNEL
        #expect(strings.contains { $0.contains("Dilated Closed-Lid Setup companion") })
        #expect(strings.contains { $0.contains("doesn't install anything itself") })
        #expect(!strings.contains("Using coding agents?"))
        #expect(!strings.contains { $0.localizedCaseInsensitiveContains("hook") })
        #expect(throws: (any Error).self) {
          _ = try (try mount(model: model)).card.inspect().find(button: "Install hooks")
        }
      #else
        #expect(strings.contains("Using coding agents?"))
        #expect(!strings.contains { $0.contains("companion") })
      #endif
    }

    #if !MAS_CHANNEL
      @Test func detectedAgentsGetHooksOnlyAfterInstallHooksIsTapped() throws {
        let directory = directory()
        let home = directory.appendingPathComponent("home")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
          at: home.appendingPathComponent(".claude"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(
          at: home.appendingPathComponent(".config/opencode"), withIntermediateDirectories: true)
        let executable = directory.appendingPathComponent("dilated")
        try Data("#!/bin/sh\n".utf8).write(to: executable)
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o755], ofItemAtPath: executable.path)
        let model = freshModel(directory)
        defer { model.shutdown() }
        let mounted = try mount(model: model, home: home, executable: executable)
        let strings = try shownStrings(mounted.card)
        #expect(strings.contains { $0.contains("Found Claude Code and OpenCode") })
        let settings = home.appendingPathComponent(".claude/settings.json")
        let plugin = home.appendingPathComponent(".config/opencode/plugins/dilated.js")
        #expect(!FileManager.default.fileExists(atPath: settings.path))

        try mounted.card.inspect().find(button: "Install hooks").tap()
        let claude = AgentHookInstallation(
          settingsURL: settings, executable: executable, tool: .claude)
        #expect(try claude.health() == .installed)
        #expect(FileManager.default.fileExists(atPath: plugin.path))
        #expect(model.message?.contains("Installed hooks for Claude Code, OpenCode") == true)
        #expect(!FileManager.default.fileExists(atPath: home.appendingPathComponent(".codex").path))
      }

      @Test func installHooksIsDisabledWhenNoAgentIsFound() throws {
        let directory = directory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = freshModel(directory)
        defer { model.shutdown() }
        let mounted = try mount(model: model, home: directory.appendingPathComponent("empty"))
        let button = try mounted.card.inspect().find(button: "Install hooks")
        #expect(button.isDisabled())
        #expect(
          try shownStrings(mounted.card).contains { $0.hasPrefix("No coding agents found") })
      }

      @Test func missingCommandLineToolIsReportedNotInstalled() throws {
        let directory = directory()
        let home = directory.appendingPathComponent("home")
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(
          at: home.appendingPathComponent(".codex"), withIntermediateDirectories: true)
        let setup = FirstRunAgentSetup(
          home: home, executable: directory.appendingPathComponent("missing"))
        let result = setup.install(setup.detected())
        #expect(result.contains("command line tool isn't available"))
        #expect(
          !FileManager.default.fileExists(
            atPath: home.appendingPathComponent(".codex/hooks.json").path))
      }
    #endif

    @Test func settingsShowsTheCardOnlyOnOverviewUntilOnboardingCompletes() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      #expect(!model.settings.onboardingComplete)
      let shown = try settingsStrings(on: .overview, model: model)
      #expect(shown.contains("Keep your Mac awake while it works"))
      #expect(shown.contains("Look around"))
      let elsewhere = try settingsStrings(on: .statistics, model: model)
      #expect(!elsewhere.contains("Keep your Mac awake while it works"))
      model.settings.onboardingComplete = true
      let done = try settingsStrings(on: .overview, model: model)
      #expect(!done.contains("Keep your Mac awake while it works"))
    }

    @Test func askingWhyTheMacIsAwakeShowsTheAwakePageBeforeOnboardingIsDone() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      let answered = try settingsStrings(on: .inspector, model: model)
      #expect(!answered.contains("Keep your Mac awake while it works"))
      #expect(answered.contains("Your Mac sleeps as usual"))

      let controller = SettingsWindow(model: model)
      defer { controller.close() }
      let navigation = controller.navigation
      #expect(!navigation.askedWhyAwake)
      controller.navigate(to: .inspector)
      #expect(navigation.page == .overview && navigation.askedWhyAwake)
      // A pane over the page doesn't bring the card up behind it.
      controller.navigate(to: .general)
      navigation.closePanel()
      #expect(navigation.askedWhyAwake)
      controller.navigate(to: .overview)
      #expect(!navigation.askedWhyAwake)
      #expect(!model.settings.onboardingComplete)
    }

    @Test func cardStaysHiddenWhileSettingsNeedRecovery() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("broken".utf8).write(to: directory.appendingPathComponent("settings.json"))
      let model = freshModel(directory)
      defer { model.shutdown() }
      try #require(model.settingsRecoveryIssue != nil)
      let strings = try settingsStrings(on: .overview, model: model)
      #expect(strings.contains("Settings couldn't be read"))
      #expect(!strings.contains("Keep your Mac awake while it works"))
    }

    @Test func closingTheWindowCompletesOnboardingSoTheCardNeverReturns() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      let directory = directory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = freshModel(directory)
      defer { model.shutdown() }
      let controller = SettingsWindow(model: model)
      defer {
        controller.close()
      }
      #expect(!model.settings.onboardingComplete)
      controller.windowWillClose(Notification(name: NSWindow.willCloseNotification))
      #expect(model.settings.onboardingComplete)
      let strings = try settingsStrings(on: .overview, model: model)
      #expect(!strings.contains("Keep your Mac awake while it works"))
    }

    private func settingsStrings(on page: SettingsPage, model: AppModel) throws -> [String] {
      let navigation = SettingsNavigation()
      navigation.show(page)
      var mounted: SettingsContent?
      defer { mounted = nil }
      var content = SettingsContent(model: model, navigation: navigation)
      content.didAppear = { mounted = $0 }
      let host = NSHostingView(rootView: content)
      try render(host, size: SettingsTheme.minimumSize)
      let live = try #require(mounted)
      return try shownStrings(live)
    }
  }
#endif
