import AppKit
import DilatedCore
import SwiftUI

@MainActor struct ClosedLidSettings: View {
  @Bindable var model: AppModel
  #if !MAS_CHANNEL
    var readLockDelay: @MainActor () async -> ScreenLockDelay = { await ScreenLockDelay.read() }
    @State private var lockDelay: ScreenLockDelay?
  #endif
  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      PageHeader(page: .closedLid)
      // A permission that needs attention comes before the settings it blocks.
      if permissionNeedsAttention { permissionGroup }
      SettingsGroup(eyebrow: "Limits") {
        SettingsRow(.closedLidFloor) {
          DesignPopup(
            title: String(localized: "Closed-lid battery floor"),
            selection: $model.settings.closedLidBatteryFloor,
            choices: Set([
              10, 15, 20, 25, 30, 40, 50, 75, 100, model.settings.closedLidBatteryFloor,
            ])
            .sorted().map { .init(String(localized: "\($0)%"), $0) })
        }
        SettingsRow(.closedLidMinutes) {
          DesignPopup(
            title: String(localized: "Maximum time closed on battery"),
            selection: $model.settings.closedLidBatteryMinutes,
            choices: Set([
              1, 30, 60, 120, 240, 480, 720, 1440, model.settings.closedLidBatteryMinutes,
            ])
            .sorted().map { .init(Self.batteryLimitTitle($0), $0) })
        }
        SettingsRow(.closedLidACOnly) {
          Toggle("Require a power adapter", isOn: $model.settings.closedLidACOnly).labelsHidden()
        }
        SettingsRow(.closedLidSound) {
          Toggle("Play a sound when closed-lid stops", isOn: $model.settings.closedLidWarningSound)
            .labelsHidden()
        }
        SettingsNote(
          text:
            "Dilated stops closed-lid when macOS reports serious thermal pressure. Low Power Mode stops it unless you've enabled the override in Battery & Safety. Changing these limits stops active closed-lid requests."
        )
      }
      SettingsNote(
        text:
          "Keep your Mac ventilated. Don't put it in a bag while it works. Dilated checks battery, temperature and its 90-second lease on its own. If Dilated quits or crashes, it restores normal sleep the next time it opens."
      )
      if !model.engine.holds.isEmpty {
        SettingsNote(
          text: model.closedLid.busy || model.closedLidPermission.busy
            ? "Wait for the current closed-lid change to finish."
            : "Choose which holds can keep working with the lid closed. Arm them again after relaunch."
        )
        SettingsGroup(eyebrow: "What's keeping it awake") {
          ForEach(model.engine.holds) { hold in
            let name = AgentHold.tool(label: hold.label)?.title ?? hold.displayLabel
            SettingsRow(
              data: name, detail: String(localized: "Keep working with the lid closed")
            ) {
              Toggle(
                "Work with lid closed for \(name)",
                isOn: Binding(
                  get: { hold.closedLid == true },
                  set: { enabled in
                    Task {
                      do { try await model.setClosedLid(id: hold.id, enabled: enabled) } catch {
                        model.message = error.localizedDescription
                        model.onChange?()
                      }
                    }
                  }
                )
              ).labelsHidden().accessibilityHint("Keep working with the lid closed")
                .disabled(
                  model.closedLid.busy || model.closedLidPermission.busy)
            }
          }
        }
      }
      #if !MAS_CHANNEL
        screenSaverGroup
      #endif
      SettingsGroup(eyebrow: "Automation") {
        SettingsRow(.lidLinks) {
          Toggle("Allow closed-lid automation links", isOn: $model.settings.closedLidURLAutomation)
            .labelsHidden().accessibilityHint(
              "Allows lid=closed in dilated:// links. Any website can open these links. Stop still pauses all automation."
            )
        }
      }
      if !permissionNeedsAttention { permissionGroup }
    }
    .task { await model.closedLidPermission.refresh() }
  }

  private var permissionNeedsAttention: Bool {
    #if !MAS_CHANNEL
      if model.helperMigration.record?.needsAttention == true { return true }
    #endif
    return model.closedLidPermission.recoveryTitle != nil
  }

  static func batteryLimitTitle(_ minutes: Int) -> String {
    guard minutes < 60 else { return String(localized: "\(minutes / 60)h \(minutes % 60)m") }
    return minutesTitle(minutes)
  }

  #if !MAS_CHANNEL
    private var screenSaverGroup: some View {
      SettingsGroup(eyebrow: "When the lid closes") {
        SettingsRow(.lidScreenSaver) {
          Toggle(
            "Start screen saver when the lid closes",
            isOn: $model.settings.closedLidScreenSaver
          ).labelsHidden()
        }
        SettingsRow(
          .lockDelay, detail: lockDelay?.detail ?? String(localized: "Checking the lock delay…")
        ) {
          Button("Open Lock Screen settings") {
            if let url = URL(string: ScreenSaverController.lockScreenSettingsURL) {
              NSWorkspace.shared.open(url)
            }
          }
        }
        if model.settings.closedLidScreenSaver && model.settings.stopOnScreenLock {
          SettingsNote(
            text:
              "Stop when the screen locks is on, so locking ends your holds and your Mac can sleep. Turn it off in Battery & Safety to keep working."
          )
        }
      }
      .task { lockDelay = await readLockDelay() }
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in
        Task { lockDelay = await readLockDelay() }
      }
    }
  #endif

  @ViewBuilder private var permissionGroup: some View {
    let permission = model.closedLidPermission
    SettingsGroup(eyebrow: "Permission") {
      SettingsRow(
        .closedLidPermission,
        title: model.closedLid.active
          ? String(localized: "Closed-lid armed") : permission.title,
        detail: permission.lastError ?? model.closedLid.lastError
          ?? model.closedLid.state?.message ?? permission.detail
      ) {
        HStack {
          if let title = permission.setUpTitle {
            Button(title) { Task { await model.setUpClosedLidPermission() } }
              .disabled(permission.busy || model.closedLid.busy)
          }
          if permission.canRemove {
            Button("Remove") { Task { await model.removeClosedLidPermission() } }
              .disabled(permission.busy || model.closedLid.busy)
          }
        }
      }
      SettingsRow(.checkPermission) {
        Button("Refresh") { Task { await permission.refresh() } }
          .disabled(permission.busy || model.closedLid.busy)
      }
      if let title = permission.recoveryTitle {
        SettingsRow(.sleepRecovery, title: title, detail: permission.recoveryDetail) {
          if permission.canRestoreNormalSleep {
            Button("Restore normal sleep") { Task { await model.restoreNormalSleep() } }
              .disabled(permission.busy || model.closedLid.busy)
          }
        }
      }
      #if !MAS_CHANNEL
        if let record = model.helperMigration.record {
          SettingsRow(
            .oldHelper,
            title: record.needsAttention
              ? String(localized: "Old helper needs attention")
              : String(localized: "Old helper removed"),
            detail: record.displayText
          ) {
            HStack {
              if record.outcome == .needsRestore {
                Button("Restore normal sleep") { Task { await model.restoreNormalSleep() } }
                  .disabled(permission.busy || model.closedLid.busy)
              }
              Button("Dismiss") { model.helperMigration.dismiss() }
            }
          }
        }
      #endif
      if let state = model.closedLid.state {
        SettingsRow(.powerSetting, detail: state.stopReason?.localizedDescription) {
          Text(
            state.readback.confirmedDisabled
              ? "Off, confirmed" : state.enabled ? "On, confirmed" : "Needs attention")
        }
        SettingsRow(.lid) {
          Text(
            verbatim: state.environment.lidClosed.map {
              $0 ? String(localized: "Closed") : String(localized: "Open")
            } ?? String(localized: "Unavailable"))
        }
      }
    }
  }
}
