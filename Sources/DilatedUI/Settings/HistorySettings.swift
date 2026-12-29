import AppKit
import DilatedCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct HistorySettings: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
  #endif
  @Bindable var model: AppModel
  @Environment(\.settingsWindowVisible) private var windowVisible
  @State private var source = "all"
  @State private var visibleCount = 50
  @State private var visiblePowerCount = 25
  @State private var confirmingClear = false
  @State private var confirmingPowerClear = false
  @State private var powerClearIssue: String?
  @State private var exportIssue: String?

  private var filter: HoldSource? { HoldSource(rawValue: source) }
  private var reasons: [SessionRecord] {
    (model.history.active.reversed() + model.history.records.reversed())
      .filter { filter == nil || $0.source == filter }
      .sorted { $0.startedAt > $1.startedAt }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      PageHeader(page: .statistics) {
        HStack(spacing: 8) {
          DesignPopup(
            title: String(localized: "Source"), selection: $source,
            choices: [.init(String(localized: "All sources"), "all")]
              + [
                "manual", "cli", "lease", "runner", "url", "trigger", "shortcut", "appleScript",
              ].map { .init(sourceName($0), $0) })
          Button("Export JSON…", action: export).fixedSize()
        }
      }
      if let issue = model.historyIssue {
        Text(verbatim: issue).foregroundStyle(DesignPalette.danger).fixedSize(
          horizontal: false, vertical: true)
      }
      if let exportIssue { Text(verbatim: exportIssue).foregroundStyle(DesignPalette.danger) }
      if !model.settings.historyEnabled {
        SettingsNote(text: "History saving is off, so nothing new is recorded.")
      }
      if reasons.isEmpty {
        Text(
          filter == nil
            ? "No recorded reasons yet." : "Nothing recorded from this source."
        ).secondaryText()
      } else {
        week
        sessions
      }
      powerGroup
      savingGroup
    }
    #if DEBUG
      .onAppear { didAppear?(self) }
    #endif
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
  private var week: some View {
    TimelineView(PausableSchedule(base: EveryMinuteTimelineSchedule(), paused: !windowVisible)) {
      context in
      let now = max(context.date, Date())
      let calendar = Calendar.current
      let days = model.history.days(7, now: now, calendar: calendar, source: filter)
      let range = DateInterval(
        start: days.first?.start ?? calendar.startOfDay(for: now),
        end: max(now, calendar.startOfDay(for: now)))
      let recent = model.history.records(overlapping: range, now: now, source: filter)
      let longest =
        recent.map {
          min($0.endedAt ?? now, range.end).timeIntervalSince(max($0.startedAt, range.start))
        }
        .max() ?? 0
      VStack(alignment: .leading, spacing: 16) {
        VStack(alignment: .leading, spacing: 8) {
          Text("Last 7 days").secondaryText(SettingsFont.control)
          HStack(alignment: .top, spacing: 28) {
            figure(
              shortDuration(model.history.awakeSeconds(in: range, now: now, source: filter)),
              "kept awake")
            figure(String(recent.count), "sessions")
            figure(shortDuration(longest), "longest")
          }
        }
        chart(days)
        // Days before the first saved record show nothing, which isn't the same as no activity.
        if let first = (model.history.records + model.history.active).map(\.startedAt).min(),
          first > days.dropFirst().first?.start ?? range.start
        {
          Text("Saved history starts \(first.formatted(date: .abbreviated, time: .shortened)).")
            .secondaryText()
        }
      }
    }
  }

  private func figure(_ value: String, _ label: LocalizedStringResource) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: value).font(DesignFont.heading(SettingsFont.figure)).monospacedDigit()
        .lineLimit(1).fixedSize()
      Text(label).secondaryText(SettingsFont.control).fixedSize()
    }
    .accessibilityElement(children: .combine)
  }

  private func chart(_ days: [HistoryDay]) -> some View {
    let tallest = max(days.map(\.seconds).max() ?? 0, 1)
    let shape = UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6)
    return HStack(alignment: .bottom, spacing: 10) {
      ForEach(days) { day in
        let today = day.id == days.last?.id
        VStack(spacing: 8) {
          Spacer(minLength: 0)
          shape.fill(today ? DesignPalette.accent : DesignPalette.track)
            .overlay {
              shape.strokeBorder(today ? DesignPalette.mark : .clear, lineWidth: 1.5)
            }
            .frame(height: max(2, 116 * day.seconds / tallest))
          Text(
            verbatim: today
              ? String(localized: "Today")
              : day.start.formatted(.dateTime.weekday(.abbreviated))
          )
          .font(DesignFont.sans(SettingsFont.detail, today ? .semibold : .regular))
          .foregroundStyle(today ? DesignPalette.ink : DesignPalette.ink2)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(day.start.formatted(.dateTime.weekday(.wide).day().month(.wide)))
        .accessibilityValue(
          Duration.seconds(day.seconds).formatted(
            .units(allowed: [.hours, .minutes], width: .wide)))
      }
    }
    .frame(height: 150)
  }

  private var sessions: some View {
    let calendar = Calendar.current
    let shown = Array(reasons.prefix(visibleCount))
    let days = Dictionary(grouping: shown) { calendar.startOfDay(for: $0.startedAt) }
    return VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      ForEach(days.keys.sorted(by: >), id: \.self) { day in
        VStack(alignment: .leading, spacing: 10) {
          Text(verbatim: dayTitle(day)).font(DesignFont.sans(SettingsFont.groupHeading, .semibold))
            .accessibilityAddTraits(.isHeader)
          VStack(spacing: 0) {
            ForEach(days[day] ?? []) { record in row(record) }
          }
        }
      }
      if reasons.count > visibleCount {
        Button("Show more") { visibleCount += 50 }
      }
    }
  }

  private func dayTitle(_ day: Date) -> String {
    let calendar = Calendar.current
    if calendar.isDateInToday(day) { return String(localized: "Today") }
    if calendar.isDateInYesterday(day) { return String(localized: "Yesterday") }
    return day.formatted(.dateTime.weekday(.wide).day().month(.wide))
  }

  private func row(_ record: SessionRecord) -> some View {
    let tool = record.source == .lease ? AgentHold.tool(label: record.label) : nil
    let time = record.startedAt.formatted(date: .omitted, time: .shortened)
    return HStack(spacing: 16) {
      IconTile(symbol: record.source.symbol)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: tool?.title ?? record.displayLabel)
          .font(DesignFont.sans(SettingsFont.rowName, .medium))
          .fixedSize(horizontal: false, vertical: true)
        Text(verbatim: record.endReason.map { "\(time), \($0.phrase)" } ?? time).secondaryText()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
      .accessibilityHint(sourceName(record.source.rawValue))
      Group {
        if let ended = record.endedAt {
          Text(verbatim: rowDuration(max(0, ended.timeIntervalSince(record.startedAt))))
        } else {
          Text("Still going")
        }
      }
      .font(DesignFont.sans(SettingsFont.control)).foregroundStyle(DesignPalette.ink2)
      .monospacedDigit().fixedSize()
    }
    .listRow()
  }

  private var powerGroup: some View {
    SettingsGroup(eyebrow: "Sleep and wake") {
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
            data: event.kind == .sleep ? String(localized: "Sleep") : String(localized: "Wake"),
            detail: powerDetail(event)
          ) {
            EmptyView()
          }
        }
        if model.history.powerEvents.count > visiblePowerCount {
          Button("Show more events") { visiblePowerCount += 25 }
        }
      }
    }
  }

  private var savingGroup: some View {
    VStack(alignment: .leading, spacing: 12) {
      SettingsGroup(eyebrow: "Saving") {
        SettingsRow(.saveHistory) {
          Toggle("Save awake history", isOn: $model.settings.historyEnabled).labelsHidden()
            .accessibilityHint("Stored only on this Mac. No analytics or uploads.")
        }
        SettingsRow(.recordPower) {
          Toggle("Record sleep and wake", isOn: $model.settings.powerHistoryEnabled)
            .labelsHidden().disabled(
              !model.settings.historyEnabled || model.history.powerIssue != nil
            )
            .accessibilityHint("Requires Save awake history.")
        }
        SettingsRow(.retention) {
          DesignPopup(
            title: SettingRow.retention.title, selection: $model.settings.historyRetentionDays,
            choices: [
              .init(String(localized: "7 days"), 7), .init(String(localized: "30 days"), 30),
              .init(String(localized: "90 days"), 90),
            ])
        }
        SettingsRow(
          data: String(localized: "Clear saved history"),
          detail: String(localized: "Removes finished sessions and sleep and wake events.")
        ) {
          Button("Clear history…") { confirmingClear = true }.designColumnControl()
        }
      }
      Text(
        "Time requested by Dilated, with overlapping reasons counted once. Commands running without the app have separate holds and aren't recorded."
      ).secondaryText()
      Text(
        "While something is keeping your Mac awake, history is saved every 20 seconds. After an interruption, the old entry ends at the last save and a restored timer starts a new one. Changing the Mac's clock can affect durations."
      ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
        .fixedSize(horizontal: false, vertical: true)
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
  private func sourceName(_ source: String) -> String {
    HoldSource(rawValue: source)?.displayName ?? source
  }
  private func rowDuration(_ seconds: TimeInterval) -> String {
    seconds < 60 ? duration(seconds) : shortDuration(seconds)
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

extension HoldEndReason {
  /// Why a session ended, to follow its start time.
  var phrase: String {
    switch self {
    case .stopped: String(localized: "stopped")
    case .expired: String(localized: "ended when the timer ran out")
    case .lowBattery: String(localized: "ended by the battery limit")
    case .lowPowerMode: String(localized: "ended for Low Power Mode")
    case .tooHot: String(localized: "ended because the Mac got too hot")
    case .conditionEnded: String(localized: "ended when its conditions stopped matching")
    case .reconfigured: String(localized: "ended when the trigger was changed or paused")
    case .sleep: String(localized: "ended when the Mac went to sleep")
    case .userSwitch: String(localized: "ended when you switched users")
    case .screenLocked: String(localized: "ended when the screen locked")
    case .onBattery: String(localized: "ended when the Mac switched to battery")
    case .quit: String(localized: "ended when Dilated quit")
    case .update: String(localized: "ended for an app update")
    case .packageRemoval: String(localized: "ended to prepare for removal")
    case .helperFailure: String(localized: "ended because closed lid couldn't start")
    case .interrupted: String(localized: "interrupted, saved up to the last check")
    case .recordingDisabled: String(localized: "ended when history saving was turned off")
    case .unrecognized: String(localized: "ended")
    }
  }
}
