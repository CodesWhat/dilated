import SwiftUI

@MainActor struct OverviewSettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      SettingsGroup(eyebrow: "RIGHT NOW") {
        SettingsRow(
          title: model.engine.holds.isEmpty ? "Dilated is idle" : model.statusText,
          detail: model.engine.automationPaused
            ? "You can start a new manual timer."
            : "Agents and scripts can request awake holds."
        ) {
          Button(model.engine.holds.isEmpty ? "Keep Awake" : ShortcutAction.stop.label) {
            model.toggle()
          }.buttonStyle(
            .borderedProminent)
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
            SettingsRow(
              title: hold.label,
              detail:
                "\(hold.source.displayName) · \(hold.expiry.map { AppModel.remaining(until: $0, now: model.now) + " left" } ?? "Indefinite")"
            ) {
              Button("End") { model.stop(id: hold.id) }.accessibilityLabel("End \(hold.label)")
            }
          }
        }
      }
      Button("Why is my Mac awake?") { navigation.show(.inspector) }
      SettingsRow(title: model.closedLidOverview) {
        Button("Closed Lid…") { navigation.show(.closedLid) }
      }
    }
  }
}
