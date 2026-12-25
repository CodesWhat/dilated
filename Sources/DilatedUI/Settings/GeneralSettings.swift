import ServiceManagement
import SwiftUI

@MainActor struct GeneralSettings: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  @State private var loginRefresh = 0
  private let loginItem = LoginItem()

  var body: some View {
    VStack(spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "STARTUP") {
        SettingsRow(title: "Launch at login", verbatimDetail: loginDescription) {
          Button(
            loginItem.menuState == .on
              ? "Turn off" : loginItem.menuState == .mixed ? "Open Login Items" : "Turn on"
          ) {
            loginItem.toggle()
            if let error = loginItem.lastError { model.message = error }
            loginRefresh += 1
          }.id(loginRefresh)
        }
        SettingsRow(title: "Keep awake at launch") {
          Toggle("Keep awake at launch", isOn: $model.settings.startAtLaunch).labelsHidden()
        }
        SettingsRow(
          title: "Keep awake after wake",
          detail: "Respects your automation pause and safety limits."
        ) {
          Toggle("Keep awake after wake", isOn: $model.settings.startAfterWake).labelsHidden()
            .accessibilityHint("Respects your automation pause and safety limits.")
        }
      }
      SettingsGroup(eyebrow: "BEHAVIOR") {
        SettingsRow(title: "Show in Dock") {
          Picker("Show in Dock", selection: $model.settings.dockMode) {
            ForEach(DockIconMode.allCases, id: \.rawValue) {
              Text(verbatim: $0.label).tag($0.rawValue)
            }
          }.labelsHidden().fixedSize()
        }
        SettingsRow(title: "Menu bar clicks") { ClickBehaviorPicker(model: model) }
        SettingsRow(
          title: "Global shortcut",
          detail:
            "Starts with your default duration, or stops all app-managed holds. Stopping also pauses automation."
        ) {
          Text(
            verbatim: model.settings.shortcuts[.toggle]?.displayName
              ?? String(localized: "Not assigned")
          ).font(DesignFont.mono(SettingsFont.detail))
          Button("Edit shortcut…") { navigation.show(.hotKeys) }
        }
      }
      SettingsTransferSection(model: model)
      #if !MAS_CHANNEL
        SettingsGroup(eyebrow: "UPDATES") {
          SettingsRow(title: "App updates", verbatimDetail: model.updater.statusText) {
            Button("Check for Updates…") { model.updater.checkForUpdates() }
              .disabled(!model.updater.canCheckForUpdates)
          }
          if model.updater.isAvailable {
            SettingsRow(
              title: "Check automatically", detail: "Downloading and installing always asks first."
            ) {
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
