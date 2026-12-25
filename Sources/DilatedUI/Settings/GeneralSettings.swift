import AppKit
import SwiftUI

@MainActor struct GeneralSettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  var loginItem = LoginItem()
  /// Bumped after every change so the switch is redrawn from what macOS reports.
  @State private var loginRefresh = 0

  var body: some View {
    VStack(spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "Starting up") {
        SettingsRow(.launchAtLogin, detail: loginDetail) {
          Toggle(
            SettingRow.launchAtLogin.title,
            isOn: Binding(
              get: {
                _ = loginRefresh
                return loginItem.menuState == .on
              },
              set: { _ in
                loginItem.toggle()
                if let error = loginItem.lastError { model.message = error }
                loginRefresh += 1
              })
          ).labelsHidden().id(loginRefresh)
        }
        SettingsRow(.keepAwakeAtLaunch) {
          Toggle(SettingRow.keepAwakeAtLaunch.title, isOn: $model.settings.startAtLaunch)
            .labelsHidden()
        }
        SettingsRow(.keepAwakeAfterWake) {
          Toggle(SettingRow.keepAwakeAfterWake.title, isOn: $model.settings.startAfterWake)
            .labelsHidden()
            .accessibilityHint(SettingRow.keepAwakeAfterWake.detail ?? "")
        }
      }
      SettingsGroup(eyebrow: "Behavior") {
        SettingsRow(.showInDock) {
          DesignPopup(
            title: String(localized: "Show in Dock"), selection: $model.settings.dockMode,
            choices: DockIconMode.allCases.map { .init($0.label, $0.rawValue) })
        }
        SettingsRow(.menuClicks) { ClickBehaviorPicker(model: model) }
        SettingsRow(.globalShortcut, keys: model.settings.shortcuts[.toggle]?.displayName) {
          Button("Change…") { navigation.show(.hotKeys) }
            .accessibilityLabel("Change shortcuts").designColumnControl()
        }
      }
      SettingsTransferSection(model: model)
      #if !MAS_CHANNEL
        SettingsGroup(eyebrow: "Updates") {
          SettingsRow(.appUpdates, detail: model.updater.statusText) {
            Button("Check for Updates…") { model.updater.checkForUpdates() }
              .disabled(!model.updater.canCheckForUpdates).designColumnControl()
          }
          if model.updater.isAvailable {
            SettingsRow(.checkAutomatically) {
              Toggle(
                "Check automatically",
                isOn: Binding(
                  get: { model.updater.automaticallyChecksForUpdates },
                  set: { model.updater.setAutomaticChecks($0) }
                )
              ).labelsHidden()
            }
          }
        }
      #endif
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    {
      _ in loginRefresh += 1
    }
  }
  private var loginDetail: String? {
    _ = loginRefresh
    if let error = loginItem.lastError { return error }
    return loginItem.menuState == .mixed
      ? String(localized: "Waiting for approval in System Settings → Login Items.") : nil
  }
}
