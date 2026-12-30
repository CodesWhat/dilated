import AppKit
import DilatedControl
import SwiftUI

@MainActor struct AutomationSettings: View {
  @Bindable var model: AppModel
  @State private var cliRefresh = 0
  private let cliInstallation = CommandLineInstallation()

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "Links and command line") {
        SettingsRow(.automationLinks) {
          Toggle(SettingRow.automationLinks.title, isOn: $model.settings.urlAutomation)
            .labelsHidden().accessibilityHint(SettingRow.automationLinks.detail ?? "")
        }
        if model.engine.automationPaused {
          SettingsRow(.automationPaused) {
            Button("Resume automation") { model.resumeAutomation() }.designColumnControl()
          }
        }
        SettingsRow(.commandLineTool) {
          Button(
            cliInstallation.isInstalled ? "Remove" : "Install", action: changeCLIInstallation
          )
          .accessibilityLabel(
            cliInstallation.isInstalled
              ? "Remove command line tool" : "Install command line tool"
          )
          .id(cliRefresh).designColumnControl()
        }
        DisclosureGroup("Command line examples") {
          ForEach(
            [
              "dilated on --for 2h", "dilated hold --label build --ttl 10m",
              "dilated hold --id ID --ttl 10m", "dilated release --id ID",
              "dilated run -- make test", "dilated status --json",
            ], id: \.self
          ) { command in
            HStack {
              Text(verbatim: command).font(DesignFont.mono(SettingsFont.detail)).textSelection(
                .enabled)
              Spacer()
              Button("Copy") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(command, forType: .string)
              }.accessibilityLabel("Copy \(command)")
            }
          }
          SettingsNote(text: "Replace ID with the hold ID returned by the first hold command.")
        }
        .settingAnchor(.commandLineExamples)
      }
      EventActionSettings(model: model)
    }
  }
  private func changeCLIInstallation() {
    do {
      model.message =
        try cliInstallation.isInstalled
        ? cliInstallation.remove() : cliInstallation.install()
    } catch { model.message = error.localizedDescription }
    cliRefresh += 1
  }
}

/// The Agents page.
@MainActor struct AgentSettings: View {
  @Bindable var model: AppModel
  var home = FileManager.default.homeDirectoryForCurrentUser

  static var executable: URL {
    Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/dilated")
  }
  private static func hooks(_ tool: AgentHookTool, home: URL) -> AgentHookInstallation? {
    tool.settingsPath.map {
      AgentHookInstallation(
        settingsURL: home.appendingPathComponent($0), executable: executable, tool: tool)
    }
  }
  private static func plugin(home: URL) -> OpenCodePluginInstallation {
    OpenCodePluginInstallation(
      file: home.appendingPathComponent(".config/opencode/plugins/dilated.js"),
      executable: executable)
  }
  /// Only reads. A config that can't be read counts as set up, so nothing is suggested over it.
  static func anySetUp(home: URL) -> Bool {
    AgentHookTool.allCases.contains { tool in
      do {
        let health =
          if let hooks = hooks(tool, home: home) { try hooks.health() } else {
            try plugin(home: home).health()
          }
        return health != .missing
      } catch { return true }
    }
  }

  var waitChoices: [DesignChoice<Int>] {
    Set([0, 2, 5, 10, 15, 30, 60, 120, 240, 480, 1440, model.settings.agentWaitMinutes]).sorted()
      .map { .init($0 == 0 ? String(localized: "Off") : AwakeMenu.durationTitle($0), $0) }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      PageHeader(page: .agents)
      SettingsGroup(
        eyebrow: "Your agents",
        footer:
          "Check Agent activity in the menu bar. For banners, turn on Show notifications and Include agent and script activity in Notifications."
      ) {
        ForEach(
          [
            AgentHookTool.claude, .codex, .opencode, .gemini, .antigravity, .cursor, .copilot,
            .grok,
          ], id: \.self
        ) { tool in
          let active = model.engine.holds.contains {
            $0.source == .lease && AgentHold.tool(label: $0.label) == tool
          }
          if let hooks = Self.hooks(tool, home: home) {
            AgentHooksSettings(
              report: { model.message = $0 }, installation: hooks, tool: tool, active: active)
          } else {
            OpenCodeHooksSettings(
              report: { model.message = $0 }, installation: Self.plugin(home: home),
              active: active)
          }
        }
      }
      SettingsGroup(eyebrow: "When the lid closes") {
        AgentClosedLidControls(model: model)
      }
      SettingsGroup(eyebrow: "When an agent waits for you") {
        SettingsRow(.releaseWhileWaiting) {
          DesignPopup(
            title: String(localized: "Time waiting before release"),
            selection: $model.settings.agentWaitMinutes, choices: waitChoices)
        }
      }
    }
  }
}

/// The switch that lets agent runs hold closed lid, on the Agents page and in the menu.
@MainActor struct AgentClosedLidControls: View {
  @Bindable var model: AppModel
  private var armed: Bool { model.closedLidFollowsAgents }
  var blocked: Bool {
    !armed
      && (model.engine.automationPaused || model.armingClosedLidTrigger != nil
        || model.armingClosedLidForAgents || model.closedLid.busy
        || model.closedLidPermission.busy)
  }
  /// The click for the switch as it's drawn now. A safety stop can turn it off while it still shows
  /// on, and that click mustn't turn it back on.
  func click() -> () -> Void {
    let disarm = armed
    let model = model
    return {
      Task {
        do {
          if disarm {
            try await model.disarmClosedLidForAgents()
          } else {
            try await model.armClosedLidForAgents()
          }
        } catch {
          model.message = error.localizedDescription
          model.onChange?()
        }
        model.onAgentClosedLidClickDone?()
      }
    }
  }
  var body: some View {
    SettingsRow(
      .agentClosedLid,
      title: armed
        ? String(localized: "Closed lid is on for agents")
        : String(localized: "Closed lid is off for agents")
    ) {
      Button(
        armed
          ? String(localized: "Turn off closed lid") : String(localized: "Turn on closed lid"),
        action: click()
      ).disabled(blocked).designColumnControl()
    }
  }
}
