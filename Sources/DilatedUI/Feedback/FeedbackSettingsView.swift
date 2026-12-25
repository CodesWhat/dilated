import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension FeedbackCue {
  var title: LocalizedStringResource {
    switch self {
    case .start: "Start"
    case .end: "End"
    case .extend: "Extend"
    }
  }
}

@MainActor struct FeedbackSettingsView: View {
  @Bindable var model: AppModel
  @State private var importing = false
  @State private var importIssue: String?
  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(
        eyebrow: "NOTIFICATIONS",
        footer:
          "Banners follow your macOS notification and Focus settings. Enabling notifications asks macOS for permission; starting a hold never prompts."
      ) {
        SettingsRow(
          title: "Show notifications", verbatimDetail: model.feedback.permission.title
        ) {
          Toggle(
            "Show notifications",
            isOn: Binding(
              get: { model.settings.feedback.notifications },
              set: { enabled in
                if enabled {
                  Task { await model.enableFeedbackNotifications() }
                } else {
                  model.settings.feedback.notifications = false
                }
              })
          ).labelsHidden().disabled(model.feedback.requestingPermission)
        }
        HStack {
          Button("Refresh permission") { Task { await model.feedback.refreshPermission() } }
          Button("macOS notification settings") {
            NSWorkspace.shared.open(
              URL(fileURLWithPath: "/System/Applications/System Settings.app"))
          }.help("Open System Settings, then Notifications → Dilated.")
          Spacer()
          Button("Test notification") { model.feedback.testNotification() }
            .disabled(
              !model.settings.feedback.notifications || model.feedback.permission != .allowed)
        }
      }
      SettingsGroup(eyebrow: "BANNERS") {
        SettingsRow(title: "Session starts") {
          Toggle("Session starts", isOn: $model.settings.feedback.sessionStarts).labelsHidden()
        }
        SettingsRow(title: "Session ends") {
          Toggle("Session ends", isOn: $model.settings.feedback.sessionEnds).labelsHidden()
        }
        SettingsRow(title: "Trigger starts") {
          Toggle("Trigger starts", isOn: $model.settings.feedback.triggerStarts).labelsHidden()
        }
        SettingsRow(title: "Trigger ends") {
          Toggle("Trigger ends", isOn: $model.settings.feedback.triggerEnds).labelsHidden()
        }
        SettingsRow(
          title: "Safety stops",
          detail:
            "Battery, heat, Low Power Mode and closed-lid safety stops can send banners even when session and trigger end alerts are off."
        ) {
          Toggle("Safety stops", isOn: $model.settings.feedback.guardStops).labelsHidden()
        }
        SettingsRow(
          title: "Include agent and script activity",
          detail: "Starts, ends and extension sounds. Lease renewals stay quiet."
        ) {
          Toggle(
            "Include agent and script activity", isOn: $model.settings.feedback.includeAutomation
          ).labelsHidden()
        }
        SettingsRow(
          title: "Remind me while awake", detail: "For any active hold. Off means no reminders."
        ) {
          Stepper(value: $model.settings.feedback.reminderMinutes, in: 0...1440, step: 1) {
            Text(
              model.settings.feedback.reminderMinutes == 0
                ? "Off" : "Every \(model.settings.feedback.reminderMinutes) min"
            )
            .monospacedDigit()
          }.frame(width: 190, alignment: .trailing)
        }
        SettingsRow(
          title: "Warn before a timed hold ends",
          detail: "The banner lets you extend that hold by 15 minutes or 1 hour, or end it."
        ) {
          Toggle("Warn before a timed hold ends", isOn: $model.settings.feedback.expiryWarnings)
            .labelsHidden()
        }
        SettingsRow(title: "Warning lead time") {
          Stepper(
            value: $model.settings.feedback.expiryMinutes, in: FeedbackSettings.expiryMinuteRange
          ) {
            Text("\(model.settings.feedback.expiryMinutes) min").monospacedDigit()
          }
          .accessibilityLabel("Time before the hold ends")
          .frame(width: 190, alignment: .trailing)
          .disabled(!model.settings.feedback.expiryWarnings)
        }
      }
      SettingsGroup(
        eyebrow: "SOUNDS",
        footer:
          "Sounds are separate from notification banners and respect system volume. Custom audio is copied locally, up to 2 MB and 10 seconds. Preview plays only when you click it."
      ) {
        ForEach(FeedbackCue.allCases) { cue in soundRow(cue) }
      }
      if let issue = model.feedback.issue {
        SettingsNote(verbatim: issue, tone: DesignPalette.danger)
      }
      if let importIssue {
        SettingsNote(verbatim: importIssue, tone: DesignPalette.danger)
      }
    }.task { await model.feedback.refreshPermission() }
  }

  private func soundRow(_ cue: FeedbackCue) -> some View {
    let name = String(localized: cue.title)
    return SettingsRow(verbatim: name) {
      HStack(spacing: 8) {
        Toggle(
          "Play on \(name)",
          isOn: Binding(
            get: { model.settings.feedback[keyPath: cue.enabled] },
            set: { model.settings.feedback[keyPath: cue.enabled] = $0 })
        ).labelsHidden()
        Picker(
          "\(name) sound",
          selection: Binding(
            get: { model.settings.feedback[keyPath: cue.choice] },
            set: { choice in
              do {
                try model.setFeedbackSound(choice, for: cue)
                importIssue = nil
              } catch { importIssue = error.localizedDescription }
            })
        ) {
          ForEach([FeedbackSound.awake, .rest, .extended], id: \.self) {
            Text(verbatim: $0.title).tag($0)
          }
          let selected = model.settings.feedback[keyPath: cue.choice]
          if selected.customID != nil { Text(verbatim: selected.title).tag(selected) }
        }.labelsHidden().frame(width: 145)
        Button("Import…") { chooseSound(for: cue) }.disabled(importing)
          .accessibilityLabel("Import \(name) sound")
        Button("Preview") { model.feedback.preview(model.settings.feedback[keyPath: cue.choice]) }
          .accessibilityLabel("Preview \(name) sound")
      }
    }
  }
  private func chooseSound(for cue: FeedbackCue) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.audio]
    panel.allowsMultipleSelection = false
    panel.canChooseDirectories = false
    panel.prompt = String(localized: "Use sound")
    panel.begin { response in
      guard response == .OK, let file = panel.url else { return }
      importing = true
      Task {
        defer { importing = false }
        do {
          try await model.importFeedbackSound(from: file, for: cue)
          importIssue = nil
        } catch { importIssue = error.localizedDescription }
      }
    }
  }
}
