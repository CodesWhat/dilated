import SwiftUI

@MainActor struct SafetySettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation

  private func toggle(_ row: SettingRow, _ isOn: Binding<Bool>) -> some View {
    Toggle(row.title, isOn: isOn).labelsHidden().accessibilityHint(row.detail ?? "")
  }

  /// On means Low Power Mode lets the Mac sleep, so it reads the stored override the other way.
  private var lowPowerSleeps: Binding<Bool> {
    Binding(
      get: { !model.settings.overrideLowPower },
      set: { model.settings.overrideLowPower = !$0 })
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(
        eyebrow: "Let the Mac sleep when",
        footer:
          "The last four also stop everything and pause automation. Resume it yourself, unless you switched users with “Resume when you return” on."
      ) {
        SettingsRow(.batteryFloor) {
          DesignPopup(
            title: SettingRow.batteryFloor.title, selection: $model.settings.batteryFloor,
            choices: [.init(String(localized: "Never"), 0)]
              + [10, 15, 20, 25, 30, 40, 50].map { .init(String(localized: "Below \($0)%"), $0) })
        }
        SettingsRow(.heatStop) { toggle(.heatStop, $model.settings.heatStop) }
        SettingsRow(.overrideLowPower) { toggle(.overrideLowPower, lowPowerSleeps) }
        SettingsRow(.stopOnSleep) { toggle(.stopOnSleep, $model.settings.stopOnSystemSleep) }
        SettingsRow(.stopOnUserSwitch) {
          toggle(.stopOnUserSwitch, $model.settings.stopOnUserSwitch)
        }
        SettingsRow(.stopOnScreenLock) {
          toggle(.stopOnScreenLock, $model.settings.stopOnScreenLock)
        }
        SettingsRow(.stopOnBattery) { toggle(.stopOnBattery, $model.settings.stopOnBattery) }
      }
      SettingsGroup(eyebrow: "Exceptions") {
        SettingsRow(.ignoreFloorOnAC) {
          toggle(.ignoreFloorOnAC, $model.settings.batteryFloorIgnoresAC)
            .disabled(model.settings.batteryFloor == 0)
        }
        SettingsRow(.resumeOnReturn) {
          toggle(.resumeOnReturn, $model.settings.resumeOnUserReturn)
            .disabled(!model.settings.stopOnUserSwitch)
        }
      }
      Button("Closed lid limits…") { navigation.show(.closedLid) }
    }
  }
}
