import AppKit
import DilatedCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct HistorySettings: View {
  @Bindable var model: AppModel
  @State private var source = "all"
  @State private var visibleCount = 50
  @State private var visiblePowerCount = 25
  @State private var confirmingClear = false
  @State private var confirmingPowerClear = false
  @State private var powerClearIssue: String?
  @State private var exportIssue: String?

  private var reasons: [SessionRecord] {
    (model.history.active.reversed() + model.history.records.reversed())
      .filter { source == "all" || $0.source.rawValue == source }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      if let issue = model.historyIssue {
        Text(verbatim: issue).foregroundStyle(DesignPalette.danger).fixedSize(
          horizontal: false, vertical: true)
      }
      HStack {
        Picker("Source", selection: $source) {
          Text("All sources").tag("all")
          ForEach(
            ["manual", "cli", "lease", "runner", "url", "trigger", "shortcut", "appleScript"],
            id: \.self
          ) {
            Text(verbatim: sourceName($0)).tag($0)
          }
        }.frame(maxWidth: 240, alignment: .leading)
        Spacer()
        Button("Export JSON…", action: export).controlSize(.large)
        Button("Clear history…") { confirmingClear = true }.controlSize(.large)
      }
      if let exportIssue { Text(verbatim: exportIssue).foregroundStyle(DesignPalette.danger) }
      SettingsGroup(eyebrow: "RECENT REASONS") {
        if reasons.isEmpty {
          Text("No recorded reasons yet.").foregroundStyle(DesignPalette.ink2)
        } else {
          ForEach(Array(reasons.prefix(visibleCount))) { record in
            let started = record.startedAt.formatted(date: .abbreviated, time: .standard)
            let ended = record.endReason?.title ?? String(localized: "Active")
            SettingsRow(
              verbatim: record.displayLabel,
              verbatimDetail: "\(sourceName(record.source.rawValue)) · \(started)\n\(ended)"
            ) {
              Text(
                verbatim: duration(
                  max(0, (record.endedAt ?? model.now).timeIntervalSince(record.startedAt)))
              )
              .font(DesignFont.mono(SettingsFont.detail)).monospacedDigit()
            }
          }
          if reasons.count > visibleCount {
            Button("Show more") { visibleCount += 50 }
          }
        }
      }
      SettingsGroup(eyebrow: "SLEEP AND WAKE") {
        if let issue = model.history.powerIssue {
          VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: issue).foregroundStyle(DesignPalette.danger)
            Text(
              "Clear the damaged sleep and wake log to resume recording. You can still use and export awake history."
            )
            .foregroundStyle(DesignPalette.ink2)
            if let powerClearIssue {
              Text(verbatim: powerClearIssue).foregroundStyle(DesignPalette.danger)
            }
            Button("Clear damaged sleep and wake log…") { confirmingPowerClear = true }
          }.fixedSize(horizontal: false, vertical: true)
        } else if model.history.powerEvents.isEmpty {
          Text(
            model.settings.historyEnabled && model.settings.powerHistoryEnabled
              ? "No sleep or wake events recorded yet."
              : "Turn on sleep and wake recording to add events here."
          ).foregroundStyle(DesignPalette.ink2)
        } else {
          ForEach(Array(model.history.powerEvents.reversed().prefix(visiblePowerCount))) { event in
            SettingsRow(
              title: event.kind == .sleep ? "Sleep" : "Wake", verbatimDetail: powerDetail(event)
            ) {
              EmptyView()
            }
          }
          if model.history.powerEvents.count > visiblePowerCount {
            Button("Show more events") { visiblePowerCount += 25 }
          }
        }
      }
      let totals = model.history.statistics(now: model.now)
      SettingsGroup(eyebrow: "RETAINED TOTALS") {
        HStack(alignment: .top, spacing: 24) {
          total("Hold time", value: duration(totals.awakeSeconds))
          total("Completed reasons", value: String(totals.completed))
          total("Active reasons", value: String(model.history.active.count))
        }
        Text(
          "Time requested by Dilated, with overlapping reasons counted once. Commands running without the app have separate holds and aren't recorded."
        ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
          .fixedSize(horizontal: false, vertical: true)
      }
      SettingsGroup(eyebrow: "LOCAL HISTORY") {
        SettingsRow(
          title: "Save awake history", detail: "Stored only on this Mac. No analytics or uploads."
        ) {
          Toggle("Save awake history", isOn: $model.settings.historyEnabled).labelsHidden()
            .accessibilityHint("Stored only on this Mac. No analytics or uploads.")
        }
        SettingsRow(
          title: "Record sleep and wake",
          detail:
            "Saves events while Dilated is running, with its holds and any cause macOS reports."
        ) {
          Toggle("Record sleep and wake", isOn: $model.settings.powerHistoryEnabled)
            .labelsHidden().disabled(
              !model.settings.historyEnabled || model.history.powerIssue != nil
            )
            .accessibilityHint("Requires Save awake history.")
        }
        SettingsRow(
          title: "Keep recent history",
          detail:
            "Up to 2,000 completed reasons (2 MB), 1,024 active reasons and 2,000 sleep and wake events (2 MB)."
        ) {
          Picker("Retention", selection: $model.settings.historyRetentionDays) {
            Text("7 days").tag(7)
            Text("30 days").tag(30)
            Text("90 days").tag(90)
          }.labelsHidden().frame(width: 120, alignment: .trailing)
        }
      }
      Text(
        "Active history checkpoints every 20 seconds. After an interruption, the old segment ends at its last checkpoint; restored timers start a new segment. Changing the system clock can affect wall-clock durations."
      ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }
    .confirmationDialog("Clear saved history?", isPresented: $confirmingClear) {
      Button("Clear history", role: .destructive) { model.clearHistory() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        model.history.powerIssue == nil
          ? "Completed reasons and sleep and wake events are removed. Active reasons keep running and their history starts again now."
          : "Completed reasons are removed. Active reasons keep running and their history starts again now. Use the sleep and wake controls to clear the damaged log."
      )
    }
    .confirmationDialog("Clear damaged sleep and wake log?", isPresented: $confirmingPowerClear) {
      Button("Clear sleep and wake log", role: .destructive) {
        do {
          try model.clearDamagedPowerHistory()
          powerClearIssue = nil
        } catch {
          powerClearIssue = String(
            localized: "Couldn't clear the sleep and wake log: \(error.localizedDescription)")
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This deletes the saved sleep and wake log. Your awake history stays available.")
    }
  }
  private func powerDetail(_ event: PowerHistoryRecord) -> String {
    let timestamp = event.at.formatted(date: .abbreviated, time: .standard)
    let cause =
      event.cause.map { String(localized: "Cause: \($0)") }
      ?? String(localized: "Cause unavailable")
    let labels = event.holdLabels.map { HoldName.display($0, source: nil) }.joined(
      separator: ", ")
    let holds =
      event.holdLabels.isEmpty
      ? String(localized: "No Dilated holds") : String(localized: "Holds: \(labels)")
    let requests = event.assertionTypes.map { AwakeInspectorModel.Row.explanation(for: $0) }
    let assertions =
      requests.isEmpty
      ? String(localized: "No active power requests") : requests.joined(separator: " · ")
    return [timestamp, cause, holds, assertions].joined(separator: "\n")
  }
  private func total(_ title: LocalizedStringResource, value: String) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(verbatim: value).font(DesignFont.heading(SettingsFont.stat)).monospacedDigit()
      Text(verbatim: String(localized: title)).font(DesignFont.sans(SettingsFont.detail))
        .foregroundStyle(
          DesignPalette.ink2)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private func sourceName(_ source: String) -> String {
    HoldSource(rawValue: source)?.displayName ?? source
  }
  private func duration(_ seconds: TimeInterval) -> String {
    let seconds = Int(max(0, min(seconds, Double(Int.max / 2))))
    // Numbers go in as strings so a long total isn't digit grouped.
    let (hours, minutes, rest) = (
      String(seconds / 3600), String(seconds % 3600 / 60), String(seconds % 60)
    )
    return seconds >= 3600
      ? String(localized: "\(hours)h \(minutes)m")
      : seconds >= 60
        ? String(localized: "\(minutes)m \(rest)s") : String(localized: "\(rest)s")
  }
  private func export() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.json]
    panel.nameFieldStringValue = "dilated-history.json"
    panel.begin { response in
      guard response == .OK, let destination = panel.url else { return }
      do {
        try model.exportHistory().write(to: destination, options: .atomic)
        try FileManager.default.setAttributes(
          [.posixPermissions: 0o600], ofItemAtPath: destination.path)
        exportIssue = nil
      } catch {
        exportIssue = String(
          localized: "Couldn't export history: \(error.localizedDescription)")
      }
    }
  }
}
