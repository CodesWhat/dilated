import SwiftUI

@MainActor struct SafetySettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "POWER") {
        SettingsRow(
          title: "Battery floor",
          detail: "Ends awake holds below this level. Start Anyway overrides it for one hold."
        ) {
          Picker("Battery floor", selection: $model.settings.batteryFloor) {
            Text("Off").tag(0)
            ForEach([10, 15, 20, 25, 30, 40, 50], id: \.self) { Text("\($0)%").tag($0) }
          }.labelsHidden().fixedSize()
        }
        SettingsRow(
          title: "Ignore battery floor on AC",
          detail:
            "Allows holds below the floor while connected to power. Closed-lid limits are separate."
        ) {
          Toggle("Ignore battery floor on AC", isOn: $model.settings.batteryFloorIgnoresAC)
            .labelsHidden().accessibilityHint(
              "Allows holds below the floor while connected to power. Closed-lid limits are separate."
            )
            .disabled(model.settings.batteryFloor == 0)
        }
        SettingsRow(
          title: "Stop when the Mac gets too hot",
          detail:
            "Ends every hold when macOS reports serious thermal pressure. Closed-lid has its own heat limit, which is always on."
        ) {
          Toggle("Stop when the Mac gets too hot", isOn: $model.settings.heatStop).labelsHidden()
            .accessibilityHint(
              "Ends every hold when macOS reports serious thermal pressure. Closed-lid has its own heat limit, which is always on."
            )
        }
        SettingsRow(
          title: "Override Low Power Mode",
          detail:
            "New holds can continue in Low Power Mode, including agent work. The battery floor still applies."
        ) {
          Toggle("Override Low Power Mode", isOn: $model.settings.overrideLowPower).labelsHidden()
            .accessibilityHint(
              "New holds can continue in Low Power Mode, including agent work. The battery floor still applies."
            )
        }
        SettingsNote(
          text:
            "Low Power Mode ends existing holds unless they were started with an override. Ending a hold doesn't stop the work itself."
        )
      }
      SettingsGroup(
        eyebrow: "STOP WHEN…",
        footer:
          "Each stop ends all app-managed holds and pauses automation. Resume it manually unless you switched users with “Resume when you return” on."
      ) {
        SettingsRow(
          title: "Stop when the Mac sleeps",
          detail:
            "Applies to every system sleep."
        ) {
          Toggle("Stop when the Mac sleeps", isOn: $model.settings.stopOnSystemSleep).labelsHidden()
            .accessibilityHint(
              "Applies to every system sleep.")
        }
        SettingsRow(
          title: "Stop when switching users"
        ) {
          Toggle("Stop when switching users", isOn: $model.settings.stopOnUserSwitch).labelsHidden()
            .accessibilityHint("Ends all app-managed holds and pauses automation.")
        }
        SettingsRow(
          title: "Resume when you return",
          detail:
            "Restores the holds that were running when you switched away, with their original deadlines, and re-checks triggers. Closed-lid is never restored."
        ) {
          Toggle("Resume when you return", isOn: $model.settings.resumeOnUserReturn).labelsHidden()
            .accessibilityHint(
              "Restores the holds that were running when you switched away, with their original deadlines, and re-checks triggers. Closed-lid is never restored."
            )
            .disabled(!model.settings.stopOnUserSwitch)
        }
        SettingsRow(
          title: "Stop when the screen locks"
        ) {
          Toggle("Stop when the screen locks", isOn: $model.settings.stopOnScreenLock)
            .labelsHidden()
            .accessibilityHint("Ends all app-managed holds and pauses automation.")
        }
        SettingsRow(
          title: "Stop when switching to battery",
          detail: "When the Mac disconnects from AC power."
        ) {
          Toggle("Stop when switching to battery", isOn: $model.settings.stopOnBattery)
            .labelsHidden()
            .accessibilityHint(
              "When the Mac disconnects from AC power.")
        }
      }
      Button("Closed-lid battery limits…") { navigation.show(.closedLid) }
    }
  }
}
