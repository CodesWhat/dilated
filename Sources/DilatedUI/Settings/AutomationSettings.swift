import AppKit
import SwiftUI

#if !MAS_CHANNEL
  import DilatedControl
#endif

@MainActor struct AutomationSettings: View {
  @Bindable var model: AppModel
  #if !MAS_CHANNEL
    @State private var cliRefresh = 0
    private let cliInstallation = CommandLineInstallation()
  #endif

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
        #if !MAS_CHANNEL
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
        #endif
      }
      EventActionSettings(model: model)
    }
  }
  #if !MAS_CHANNEL
    private func changeCLIInstallation() {
      do {
        model.message =
          try cliInstallation.isInstalled
          ? cliInstallation.remove() : cliInstallation.install()
      } catch { model.message = error.localizedDescription }
      cliRefresh += 1
    }
  #endif
}

#if !MAS_CHANNEL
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

    private var waitChoices: [DesignChoice<Int>] {
      Set([0, 2, 5, 10, 15, 30, 60, 120, 240, 480, 1440, model.settings.agentWaitMinutes]).sorted()
        .map { .init($0 == 0 ? String(localized: "Off") : minutesTitle($0), $0) }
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
            [AgentHookTool.claude, .codex, .opencode, .gemini, .cursor, .copilot, .grok], id: \.self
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
        SettingsGroup(eyebrow: "When an agent waits for you") {
          SettingsRow(.releaseWhileWaiting) {
            DesignPopup(
              title: String(localized: "Minutes waiting before release"),
              selection: $model.settings.agentWaitMinutes, choices: waitChoices)
          }
        }
      }
    }
  }
#endif
