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
    VStack(alignment: .leading, spacing: 18) {
      permissionGroup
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
        SettingsGroup(eyebrow: "AWAKE REASONS") {
          ForEach(model.engine.holds) { hold in
            SettingsRow(verbatim: hold.label, detail: "Keep working with the lid closed") {
              Toggle(
                "Work with lid closed for \(hold.label)",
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
      SettingsGroup(eyebrow: "LIMITS") {
        SettingsRow(
          title: "Closed-lid battery floor",
          detail: "Always applies. Minimum 10%, even with other overrides."
        ) {
          Picker("Closed-lid battery floor", selection: $model.settings.closedLidBatteryFloor) {
            ForEach(
              Array(
                Set([10, 15, 20, 25, 30, 40, 50, 75, 100, model.settings.closedLidBatteryFloor])
              ).sorted(), id: \.self
            ) {
              Text("\($0)%").tag($0)
            }
          }.labelsHidden().fixedSize()
        }
        SettingsRow(
          title: "Maximum time closed on battery",
          detail:
            "Counts while the lid is closed on battery. Reopening the lid or connecting power resets this limit."
        ) {
          Picker(
            "Maximum time closed on battery", selection: $model.settings.closedLidBatteryMinutes
          ) {
            ForEach(
              Array(
                Set([1, 30, 60, 120, 240, 480, 720, 1440, model.settings.closedLidBatteryMinutes])
              ).sorted(), id: \.self
            ) {
              Text(Self.batteryLimitTitle($0)).tag($0)
            }
          }.labelsHidden().fixedSize()
        }
        SettingsRow(title: "Require a power adapter") {
          Toggle("Require a power adapter", isOn: $model.settings.closedLidACOnly).labelsHidden()
        }
        SettingsRow(title: "Play a sound when closed-lid stops") {
          Toggle("Play a sound when closed-lid stops", isOn: $model.settings.closedLidWarningSound)
            .labelsHidden()
        }
        SettingsNote(
          text:
            "Dilated stops closed-lid when macOS reports serious thermal pressure. Low Power Mode stops it unless you've enabled the override in Battery & Safety. Changing these limits stops active closed-lid requests."
        )
      }
      #if !MAS_CHANNEL
        screenSaverGroup
      #endif
      SettingsGroup(eyebrow: "AUTOMATION") {
        SettingsRow(
          title: "Allow closed-lid automation links",
          detail:
            "Allows lid=closed in dilated:// links. Any website can open these links. Stop still pauses all automation."
        ) {
          Toggle("Allow closed-lid automation links", isOn: $model.settings.closedLidURLAutomation)
            .labelsHidden().accessibilityHint(
              "Allows lid=closed in dilated:// links. Any website can open these links. Stop still pauses all automation."
            )
        }
      }
    }
  }

  static func batteryLimitTitle(_ minutes: Int) -> String {
    guard minutes < 60 else { return String(localized: "\(minutes / 60)h \(minutes % 60)m") }
    let count = String(minutes)
    return minutes == 1
      ? String(localized: "\(count) minute") : String(localized: "\(count) minutes")
  }

  #if !MAS_CHANNEL
    private var screenSaverGroup: some View {
      SettingsGroup(eyebrow: "WHEN THE LID CLOSES") {
        SettingsRow(
          title: "Start screen saver when the lid closes",
          detail: "Only while closed-lid is armed. Your Mac keeps working."
        ) {
          Toggle(
            "Start screen saver when the lid closes",
            isOn: $model.settings.closedLidScreenSaver
          ).labelsHidden()
        }
        SettingsRow(
          title: "Lock delay",
          verbatimDetail: lockDelay?.detail ?? String(localized: "Checking the lock delay…")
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
    SettingsGroup(eyebrow: "PERMISSION") {
      SettingsRow(
        verbatim: model.closedLid.active
          ? String(localized: "Closed-lid armed") : permission.title,
        verbatimDetail: permission.lastError ?? model.closedLid.lastError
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
      SettingsRow(title: "Check permission") {
        Button("Refresh") { Task { await permission.refresh() } }
          .disabled(permission.busy || model.closedLid.busy)
      }
      if let title = permission.recoveryTitle {
        SettingsRow(verbatim: title, verbatimDetail: permission.recoveryDetail) {
          if permission.canRestoreNormalSleep {
            Button("Restore normal sleep") { Task { await model.restoreNormalSleep() } }
              .disabled(permission.busy || model.closedLid.busy)
          }
        }
      }
      #if !MAS_CHANNEL
        if let record = model.helperMigration.record {
          SettingsRow(
            title: record.needsAttention ? "Old helper needs attention" : "Old helper removed",
            verbatimDetail: record.message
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
        SettingsRow(
          title: "Power setting", verbatimDetail: state.stopReason?.localizedDescription
        ) {
          Text(
            state.readback.confirmedDisabled
              ? "Off, confirmed" : state.enabled ? "On, confirmed" : "Needs attention")
        }
        SettingsRow(title: "Lid") {
          Text(
            verbatim: state.environment.lidClosed.map {
              $0 ? String(localized: "Closed") : String(localized: "Open")
            } ?? String(localized: "Unavailable"))
        }
      }
    }
    .task { await permission.refresh() }
  }
}
