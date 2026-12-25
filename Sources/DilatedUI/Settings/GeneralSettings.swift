import ServiceManagement
import SwiftUI

@MainActor struct GeneralSettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  @State private var loginRefresh = 0
  private let loginItem = LoginItem()

  var body: some View {
    VStack(spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "Startup") {
        SettingsRow(.launchAtLogin, detail: loginDescription) {
          Button(
            loginItem.menuState == .on
              ? "Turn off" : loginItem.menuState == .mixed ? "Open Login Items" : "Turn on"
          ) {
            loginItem.toggle()
            if let error = loginItem.lastError { model.message = error }
            loginRefresh += 1
          }.id(loginRefresh).designColumnControl()
        }
        SettingsRow(.keepAwakeAtLaunch) {
          Toggle("Keep awake at launch", isOn: $model.settings.startAtLaunch).labelsHidden()
        }
        SettingsRow(.keepAwakeAfterWake) {
          Toggle("Keep awake after wake", isOn: $model.settings.startAfterWake).labelsHidden()
            .accessibilityHint("Respects your automation pause and safety limits.")
        }
      }
      SettingsGroup(eyebrow: "Behavior") {
        SettingsRow(.showInDock) {
          DesignPopup(
            title: String(localized: "Show in Dock"), selection: $model.settings.dockMode,
            choices: DockIconMode.allCases.map { .init($0.label, $0.rawValue) })
        }
        SettingsRow(.menuClicks) { ClickBehaviorPicker(model: model) }
        SettingsRow(.globalShortcut) {
          Text(
            verbatim: model.settings.shortcuts[.toggle]?.displayName
              ?? String(localized: "Not assigned")
          ).font(DesignFont.mono(SettingsFont.detail))
          Button("Edit shortcut…") { navigation.show(.hotKeys) }.designColumnControl()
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
  }
  private var loginDescription: String {
    _ = loginRefresh
    switch SMAppService.mainApp.status {
    case .enabled: return String(localized: "Enabled.")
    case .requiresApproval:
      return String(localized: "Waiting for approval in System Settings → Login Items.")
    case .notFound: return String(localized: "Off.")
    default: return String(localized: "Off.")
    }
  }
}
