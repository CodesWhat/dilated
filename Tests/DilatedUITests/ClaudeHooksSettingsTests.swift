import AppKit
import DilatedControl
import Foundation
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

@MainActor struct ClaudeHooksSettingsTests {
  @Test func controlsRenderWithoutTouchingUserSettings() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "hooks-render-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let installation = ClaudeHookInstallation(
      settingsURL: directory.appendingPathComponent("settings.json"),
      executable: URL(fileURLWithPath: "/usr/bin/true"))
    let host = NSHostingView(
      rootView: ClaudeHooksSettings(report: { _ in }, installation: installation)
        .padding(28).frame(width: 620).background(DesignPalette.bg).foregroundStyle(
          DesignPalette.ink
        ).font(DesignFont.sans(13)))
    host.setFrameSize(host.fittingSize)
    host.layoutSubtreeIfNeeded()
    let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: bitmap)
    #expect(bitmap.pixelsWide >= 620)
    #expect(!FileManager.default.fileExists(atPath: installation.settingsURL.path))
    if let output = ProcessInfo.processInfo.environment["DILATED_SETTINGS_PREVIEWS"] {
      let destination = URL(fileURLWithPath: output)
      try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
      try #require(bitmap.representation(using: .png, properties: [:])).write(
        to: destination.appendingPathComponent("claude-hooks.png"))
    }
  }

  @Test(arguments: [AgentHookTool.gemini, .copilot, .cursor, .grok])
  func additionalAgentSetup(_ tool: AgentHookTool) throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let executable = URL(fileURLWithPath: "/usr/bin/true")
    var setup = FirstRunAgentSetup(home: home, executable: executable)
    setup.isOnReadOnlyVolume = { _ in false }
    let path = try #require(tool.settingsPath)
    var hooks = AgentHookInstallation(
      settingsURL: home.appendingPathComponent(path), executable: executable, tool: tool)
    hooks.isOnReadOnlyVolume = { _ in false }
    let view = AgentHooksSettings(report: { _ in }, installation: hooks)
    try view.inspect().find(button: "Set up").tap()
    #expect(try hooks.health() == .installed)
    #expect(setup.detected() == [tool])
    AppModel.removeAgentIntegrations(home: home, executable: executable)
    #expect(try hooks.health() == .missing)
    #expect(setup.install(setup.detected()).contains(tool.title))
    #expect(try hooks.health() == .installed)
  }

  @Test func antigravitySetupIsSuggestedRemovedAndShownOff() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let executable = URL(fileURLWithPath: "/usr/bin/true")
    var setup = FirstRunAgentSetup(home: home, executable: executable)
    setup.isOnReadOnlyVolume = { _ in false }
    let config = home.appendingPathComponent(".gemini/config")
    var hooks = AgentHookInstallation(
      settingsURL: config.appendingPathComponent("hooks.json"), executable: executable,
      tool: .antigravity)
    hooks.isOnReadOnlyVolume = { _ in false }
    try FileManager.default.createDirectory(at: config, withIntermediateDirectories: true)
    // The folder sits inside Gemini CLI's, so both are suggested.
    #expect(setup.detected() == [.gemini, .antigravity])
    var message = ""
    let view = AgentHooksSettings(report: { message = $0 }, installation: hooks)
    try view.inspect().find(button: "Set up").tap()
    #expect(try hooks.health() == .installed)
    #expect(message == "Installed Antigravity hooks. Restart Antigravity to load them.")
    AppModel.removeAgentIntegrations(home: home, executable: executable)
    #expect(try hooks.health() == .missing)
    #expect(setup.install([.antigravity]).contains("Antigravity"))
    #expect(try hooks.health() == .installed)
    let running = AgentHooksSettings(report: { _ in }, installation: hooks, active: true)
    let panel = try running.inspect().find(AgentIntegrationPanel.self).actualView()
    #expect(panel.status(.installed) == "Keeping your Mac awake")
    #expect(panel.status(.off) == "Off. Turn on Dilated's entry in Antigravity's hooks.json.")
  }

  @Test(arguments: ["config", "antigravity", "antigravity-cli", "antigravity-ide"])
  func antigravityIsSuggestedFromAnyOfItsFolders(_ name: String) throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let gemini = home.appendingPathComponent(".gemini")
    var setup = FirstRunAgentSetup(home: home, executable: URL(fileURLWithPath: "/usr/bin/true"))
    setup.isOnReadOnlyVolume = { _ in false }
    try FileManager.default.createDirectory(at: gemini, withIntermediateDirectories: true)
    #expect(setup.detected() == [.gemini])
    // A file of that name isn't the agent's folder.
    try Data().write(to: gemini.appendingPathComponent(name))
    #expect(setup.detected() == [.gemini])
    try FileManager.default.removeItem(at: gemini.appendingPathComponent(name))
    try FileManager.default.createDirectory(
      at: gemini.appendingPathComponent(name), withIntermediateDirectories: false)
    #expect(setup.detected() == [.gemini, .antigravity])
    #expect(setup.install([.antigravity]).contains("Antigravity"))
    #expect(FileManager.default.fileExists(atPath: gemini.path + "/config/hooks.json"))
  }

  @Test func codexAndOpenCodeButtonsWriteOnlyFixtureConfiguration() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "adapter-ui-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    var codex = AgentHookInstallation(
      settingsURL: directory.appendingPathComponent("hooks.json"),
      executable: URL(fileURLWithPath: "/usr/bin/true"), tool: .codex)
    codex.isOnReadOnlyVolume = { _ in false }
    var message = ""
    let view = AgentHooksSettings(report: { message = $0 }, installation: codex, tool: .codex)
    try view.inspect().find(button: "Set up").tap()
    #expect(try codex.health() == .installed)
    #expect(message.contains("trust"))
    var plugin = OpenCodePluginInstallation(
      file: directory.appendingPathComponent("dilated.js"),
      executable: URL(fileURLWithPath: "/usr/bin/true"))
    plugin.isOnReadOnlyVolume = { _ in false }
    let pluginView = OpenCodeHooksSettings(report: { message = $0 }, installation: plugin)
    try pluginView.inspect().find(button: "Set up").tap()
    #expect(try plugin.health() == .installed)
    #expect(message.contains("Restart OpenCode"))
  }

  @Test func aReadOnlyCopyShowsTheMessageOnceAndSetsNothingUp() throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let message = "Move Dilated to Applications and open it from there first."
    var setup = FirstRunAgentSetup(home: home, executable: URL(fileURLWithPath: "/usr/bin/true"))
    setup.isOnReadOnlyVolume = { _ in true }
    #expect(setup.install([.claude, .codex, .opencode]) == message)
    #expect(!FileManager.default.fileExists(atPath: home.path))

    var hooks = AgentHookInstallation(
      settingsURL: home.appendingPathComponent("settings.json"),
      executable: URL(fileURLWithPath: "/usr/bin/true"))
    hooks.isOnReadOnlyVolume = { _ in true }
    var reported = ""
    let view = AgentHooksSettings(report: { reported = $0 }, installation: hooks)
    try view.inspect().find(button: "Set up").tap()
    #expect(reported == message)
    #expect(!FileManager.default.fileExists(atPath: home.path))
  }

  @Test func installButtonWritesOnlyTheSelectedClaudeSettings() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "hooks-ui-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    var installation = ClaudeHookInstallation(
      settingsURL: directory.appendingPathComponent("settings.json"),
      executable: URL(fileURLWithPath: "/usr/bin/true"))
    installation.isOnReadOnlyVolume = { _ in false }
    var message = ""
    let view = ClaudeHooksSettings(report: { message = $0 }, installation: installation)
    try view.inspect().find(button: "Set up").tap()
    #expect(try installation.health() == .installed)
    #expect(message.contains("Restart existing Claude sessions"))
  }
}
