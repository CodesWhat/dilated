import SwiftUI

@MainActor struct OverviewSettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "Right now") {
        SettingsRow(
          data: model.engine.holds.isEmpty
            ? String(localized: "Dilated is idle") : model.statusText,
          detail: model.engine.automationPaused
            ? String(localized: "You can start a new manual timer.")
            : String(localized: "Agents and scripts can request awake holds.")
        ) {
          Button(
            model.engine.holds.isEmpty
              ? String(localized: "Keep Awake") : ShortcutAction.stop.label
          ) {
            model.toggle()
          }.buttonStyle(.designPrimary).designColumnControl()
        }
        if model.engine.automationPaused {
          SettingsRow(
            data: String(localized: "Automation paused"),
            detail: String(localized: "This stays paused across relaunch and reboot.")
          ) {
            Button("Resume automation") { model.resumeAutomation() }
          }
        }
      }
      if !model.engine.holds.isEmpty {
        SettingsGroup(eyebrow: "Awake reasons") {
          ForEach(model.engine.holds) { hold in
            let left =
              hold.expiry.map {
                let remaining = AppModel.remaining(until: $0, now: model.now)
                return String(localized: "\(remaining) left")
              } ?? String(localized: "Indefinite")
            SettingsRow(
              data: hold.displayLabel, detail: "\(hold.source.displayName) · \(left)"
            ) {
              let name = hold.displayLabel
              Button("End") { model.stop(id: hold.id) }.accessibilityLabel("End \(name)")
            }
          }
        }
      }
      SettingsRow(data: model.closedLidOverview) {
        Button("Closed Lid…") { navigation.show(.closedLid) }.designColumnControl()
      }
    }
  }
}
