import SwiftUI

@MainActor struct OverviewSettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "RIGHT NOW") {
        SettingsRow(
          verbatim: model.engine.holds.isEmpty
            ? String(localized: "Dilated is idle") : model.statusText,
          detail: model.engine.automationPaused
            ? "You can start a new manual timer."
            : "Agents and scripts can request awake holds."
        ) {
          Button(
            model.engine.holds.isEmpty
              ? String(localized: "Keep Awake") : ShortcutAction.stop.label
          ) {
            model.toggle()
          }.buttonStyle(
            .borderedProminent
          ).controlSize(.large)
        }
        if model.engine.automationPaused {
          SettingsRow(
            title: "Automation paused", detail: "This stays paused across relaunch and reboot."
          ) {
            Button("Resume automation") { model.resumeAutomation() }
          }
        }
      }
      if !model.engine.holds.isEmpty {
        SettingsGroup(eyebrow: "AWAKE REASONS") {
          ForEach(model.engine.holds) { hold in
            let left =
              hold.expiry.map {
                let remaining = AppModel.remaining(until: $0, now: model.now)
                return String(localized: "\(remaining) left")
              } ?? String(localized: "Indefinite")
            SettingsRow(
              verbatim: hold.displayLabel, verbatimDetail: "\(hold.source.displayName) · \(left)"
            ) {
              let name = hold.displayLabel
              Button("End") { model.stop(id: hold.id) }.accessibilityLabel("End \(name)")
            }
          }
        }
      }
      Button("Why is my Mac awake?") { navigation.show(.inspector) }.controlSize(.large)
      SettingsRow(verbatim: model.closedLidOverview) {
        Button("Closed Lid…") { navigation.show(.closedLid) }
      }
      .padding(.horizontal, SettingsTheme.rowPaddingHorizontal)
      .padding(.vertical, SettingsTheme.rowPaddingVertical)
      .settingsSurface()
    }
  }
}
