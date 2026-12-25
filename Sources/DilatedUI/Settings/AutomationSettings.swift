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
      SettingsGroup(eyebrow: "CONTROL") {
        SettingsRow(
          title: "Allow automation links",
          detail: "Allows dilated://awake, dilated://stop and dilated://toggle links."
        ) {
          Toggle("Allow automation links", isOn: $model.settings.urlAutomation).labelsHidden()
            .accessibilityHint("Allows dilated://awake, dilated://stop and dilated://toggle links.")
        }
        if model.engine.automationPaused {
          SettingsRow(
            title: "Automation paused",
            detail:
              "Automation can’t start or renew holds. Enabled Stop and Toggle links can still end active holds."
          ) {
            Button("Resume automation") { model.resumeAutomation() }
          }
        }
        #if !MAS_CHANNEL
          SettingsRow(
            title: "Command line tool",
            detail: "Install into ~/.local/bin. Add that directory to your PATH if needed."
          ) {
            Button(
              cliInstallation.isInstalled
                ? "Remove command line tool" : "Install command line tool",
              action: changeCLIInstallation
            ).id(cliRefresh)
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
        #endif
      }
      #if !MAS_CHANNEL
        SettingsGroup(
          eyebrow: "CODING AGENTS",
          footer:
            "Check Agent activity in the menu bar. For banners, turn on Show notifications and Include agent and script activity in Notifications."
        ) {
          SettingsRow(
            title: "Release while waiting for input",
            detail:
              "End only the waiting agent’s hold. A new prompt starts another hold. Most agents don’t report your answer, so set this longer than your longest command."
          ) {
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
      #endif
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
