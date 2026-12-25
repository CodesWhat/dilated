import AppKit
import SwiftUI

@MainActor struct AutomationSettings: View {
  @Bindable var model: AppModel
  #if !MAS_CHANNEL
    @State private var cliRefresh = 0
    private let cliInstallation = CommandLineInstallation()
  #endif

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "Control") {
        SettingsRow(.automationLinks) {
          Toggle("Allow automation links", isOn: $model.settings.urlAutomation).labelsHidden()
            .accessibilityHint("Allows dilated://awake, dilated://stop and dilated://toggle links.")
        }
        if model.engine.automationPaused {
          SettingsRow(.automationPaused) {
            Button("Resume automation") { model.resumeAutomation() }.designColumnControl()
          }
        }
        #if !MAS_CHANNEL
          SettingsRow(.commandLineTool) {
            Button(
              cliInstallation.isInstalled
                ? "Remove command line tool" : "Install command line tool",
              action: changeCLIInstallation
            ).id(cliRefresh).designColumnControl()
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

    var body: some View {
      SettingsGroup(
        eyebrow: "Coding agents",
        footer:
          "Check Agent activity in the menu bar. For banners, turn on Show notifications and Include agent and script activity in Notifications."
      ) {
        SettingsRow(.releaseWhileWaiting) {
          Stepper(value: $model.settings.agentWaitMinutes, in: 0...1440) {
            Text(
              model.settings.agentWaitMinutes == 0
                ? "Off" : "\(model.settings.agentWaitMinutes) min"
            )
            .monospacedDigit()
          }.accessibilityLabel("Minutes waiting before release").frame(
            width: 150, alignment: .trailing)
        }
        ClaudeHooksSettings { model.message = $0 }
        AgentHooksSettings(report: { model.message = $0 }, tool: .codex)
        OpenCodeHooksSettings { model.message = $0 }
        AgentHooksSettings(report: { model.message = $0 }, tool: .gemini)
        AgentHooksSettings(report: { model.message = $0 }, tool: .cursor)
        AgentHooksSettings(report: { model.message = $0 }, tool: .copilot)
        AgentHooksSettings(report: { model.message = $0 }, tool: .grok)
      }
    }
  }
#endif
