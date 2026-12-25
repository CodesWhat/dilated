import SwiftUI

@MainActor struct SafetySettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "Power") {
        SettingsRow(.batteryFloor) {
          DesignPopup(
            title: String(localized: "Battery floor"), selection: $model.settings.batteryFloor,
            choices: [.init(String(localized: "Off"), 0)]
              + [10, 15, 20, 25, 30, 40, 50].map { .init(String(localized: "\($0)%"), $0) })
        }
        SettingsRow(.ignoreFloorOnAC) {
          Toggle("Ignore battery floor on AC", isOn: $model.settings.batteryFloorIgnoresAC)
            .labelsHidden().accessibilityHint(
              "Allows holds below the floor while connected to power. Closed-lid limits are separate."
            )
            .disabled(model.settings.batteryFloor == 0)
        }
        SettingsRow(.heatStop) {
          Toggle("Stop when the Mac gets too hot", isOn: $model.settings.heatStop).labelsHidden()
            .accessibilityHint(
              "Ends every hold when macOS reports serious thermal pressure. Closed-lid has its own heat limit, which is always on."
            )
        }
        SettingsRow(.overrideLowPower) {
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
        eyebrow: "Stop when…",
        footer:
          "Each stop ends all app-managed holds and pauses automation. Resume it manually unless you switched users with “Resume when you return” on."
      ) {
        SettingsRow(.stopOnSleep) {
          Toggle("Stop when the Mac sleeps", isOn: $model.settings.stopOnSystemSleep).labelsHidden()
            .accessibilityHint(
              "Applies to every system sleep.")
        }
        SettingsRow(.stopOnUserSwitch) {
          Toggle("Stop when switching users", isOn: $model.settings.stopOnUserSwitch).labelsHidden()
            .accessibilityHint("Ends all app-managed holds and pauses automation.")
        }
        SettingsRow(.resumeOnReturn) {
          Toggle("Resume when you return", isOn: $model.settings.resumeOnUserReturn).labelsHidden()
            .accessibilityHint(
              "Restores the holds that were running when you switched away, with their original deadlines, and re-checks triggers. Closed-lid is never restored."
            )
            .disabled(!model.settings.stopOnUserSwitch)
        }
        SettingsRow(.stopOnScreenLock) {
          Toggle("Stop when the screen locks", isOn: $model.settings.stopOnScreenLock)
            .labelsHidden()
            .accessibilityHint("Ends all app-managed holds and pauses automation.")
        }
        SettingsRow(.stopOnBattery) {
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
