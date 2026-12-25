import DilatedControl
import DilatedCore
import SwiftUI

/// The Awake page. `more` follows the holds in the main column.
@MainActor struct OverviewSettings<More: View>: View {
  @Bindable var model: AppModel
  let navigation: SettingsNavigation
  /// Reads the agents' own config files, so it runs once when the page appears.
  var agentsAreSetUp: () -> Bool = { false }
  @ViewBuilder var more: () -> More
  @Environment(\.settingsWindowVisible) private var windowVisible
  @State private var wide = true
  @State private var agentsSetUp: Bool?

  private static var sideWidth: CGFloat { 236 }

  var body: some View {
    HStack(alignment: .top, spacing: 32) {
      VStack(alignment: .leading, spacing: 30) {
        hero
        if model.engine.automationPaused { paused }
        if model.engine.holds.isEmpty { suggestions } else { holds }
        VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
          PageNoticesView()
          SettingsRow(data: String(localized: "Closed lid"), detail: model.closedLidOverview) {
            Button("Closed lid…") { navigation.show(.closedLid) }.designColumnControl()
          }
          more()
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if wide { side }
    }
    .onGeometryChange(for: Bool.self) {
      $0.size.width >= 760
    } action: {
      wide = $0
    }
    .onAppear { agentsSetUp = agentsAreSetUp() }
  }

  private var schedule: PausableSchedule<MinuteSchedule> {
    PausableSchedule(
      base: MinuteSchedule(ends: model.engine.holds.compactMap(\.expiry)), paused: !windowVisible)
  }

  @ViewBuilder private var hero: some View {
    let headline = AwakeHeadline(holds: model.engine.holds)
    VStack(alignment: .leading, spacing: 24) {
      Group {
        switch headline {
        case .asleep:
          statement(
            status: String(localized: "Nothing is keeping it awake"),
            big: String(localized: "Your Mac can sleep"), dot: false)
        case .indefinite(let untilStopped):
          statement(
            status: String(localized: "Your Mac is staying awake"),
            big: untilStopped
              ? String(localized: "Until you stop it") : String(localized: "While it's needed"),
            dot: true)
        case .until(let end):
          TimelineView(schedule) { context in countdown(end: end, now: context.date) }
        }
      }
      FlowLayout {
        let running = RunningPreset(holds: model.engine.holds, presets: model.settings.presets)
        ForEach(model.settings.presets, id: \.self) { minutes in
          pill(AwakeMenu.durationTitle(minutes), selected: running == .minutes(minutes)) {
            model.start(duration: Double(minutes * 60))
          }
        }
        pill(String(localized: "Until I stop it"), selected: running == .indefinite) {
          model.start()
        }
      }
    }
  }

  private func statusLine(_ text: String, dot: Bool) -> some View {
    HStack(spacing: 9) {
      if dot { StatusDot() }
      Text(verbatim: text).font(DesignFont.sans(SettingsFont.headerDescription, .medium))
        .foregroundStyle(DesignPalette.ink2).fixedSize(horizontal: false, vertical: true)
    }
  }

  private func statement(status: String, big: String, dot: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      statusLine(status, dot: dot)
      Text(verbatim: big).font(DesignFont.heading(SettingsFont.statement))
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityAddTraits(.isHeader)
    }
    .accessibilityElement(children: .combine)
    .accessibilityIdentifier("pane." + SettingsPage.overview.rawValue)
  }

  private func countdown(end: Date, now: Date) -> some View {
    let left = AwakeCountdown(until: end, now: now)
    let time = AwakeCountdown.endTime(end, now: now, hourCycle: model.settings.countdownHourCycle)
    let spoken = String(
      localized: "Your Mac is staying awake for \(left.spokenDuration()), until \(time).")
    return VStack(alignment: .leading, spacing: 4) {
      statusLine(String(localized: "Your Mac is staying awake"), dot: true)
      HStack(alignment: .firstTextBaseline, spacing: 14) {
        if left.hours > 0 {
          amount(
            String(left.hours), Text("h", comment: "Unit after the hours in the large countdown"))
        }
        amount(
          (left.underAMinute ? "<" : "") + String(left.minutes),
          Text("m", comment: "Unit after the minutes in the large countdown"))
      }
      Text("Until \(time)").secondaryText(SettingsFont.headerDescription)
    }
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(spoken)
    .accessibilityAddTraits(.isHeader)
    .accessibilityIdentifier("pane." + SettingsPage.overview.rawValue)
  }

  private func amount(_ number: String, _ unit: Text) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 3) {
      Text(verbatim: number).font(DesignFont.heading(SettingsFont.countdown)).monospacedDigit()
        .lineLimit(1)
      unit.font(DesignFont.heading(SettingsFont.countdownUnit))
    }
    .fixedSize()
  }

  private func pill(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(verbatim: title) }
      .buttonStyle(PillButtonStyle(selected: selected))
      .accessibilityLabel(String(localized: "Keep awake: \(title)"))
      .accessibilityAddTraits(selected ? .isSelected : [])
  }

  private func heading(_ text: LocalizedStringResource) -> some View {
    Text(text).font(DesignFont.sans(SettingsFont.groupHeading, .semibold))
      .fixedSize(horizontal: false, vertical: true)
      .accessibilityAddTraits(.isHeader)
  }

  private var paused: some View {
    HStack(spacing: 16) {
      IconTile(symbol: "pause")
      VStack(alignment: .leading, spacing: 2) {
        Text("Automation paused").font(DesignFont.sans(SettingsFont.rowName, .medium))
        Text("This stays paused across relaunch and reboot. You can start a new manual timer.")
          .secondaryText()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button("Resume automation") { model.resumeAutomation() }
    }
    .listRow()
  }

  private var holds: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .center, spacing: 12) {
        heading("What's keeping it awake").frame(maxWidth: .infinity, alignment: .leading)
        Button(ShortcutAction.stop.label) { model.stopAll() }
      }
      VStack(spacing: 0) {
        ForEach(model.engine.holds) { hold in holdRow(hold) }
      }
    }
  }

  private func holdRow(_ hold: Hold) -> some View {
    let tool = hold.source == .lease ? AgentHold.tool(label: hold.label) : nil
    let name = tool?.title ?? hold.displayLabel
    // Agent and command deadlines are renewals, not the time the work ends.
    let renews = hold.source == .runner || tool != nil
    return HStack(spacing: 16) {
      IconTile(symbol: hold.source.symbol)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: name).font(DesignFont.sans(SettingsFont.rowName, .medium))
          .fixedSize(horizontal: false, vertical: true)
        Text(verbatim: reason(hold, agent: tool != nil)).secondaryText()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      TimelineView(schedule) { context in
        Text(verbatim: time(hold, renews: renews, now: context.date))
          .font(DesignFont.sans(SettingsFont.control)).foregroundStyle(DesignPalette.ink2)
          .monospacedDigit().fixedSize()
      }
      Button("End") { model.stop(id: hold.id) }.accessibilityLabel("End \(name)")
    }
    .listRow()
  }

  private func reason(_ hold: Hold, agent: Bool) -> String {
    let now = Date()
    let since = AwakeCountdown.endTime(
      hold.createdAt, now: now, hourCycle: model.settings.countdownHourCycle)
    if agent { return String(localized: "Coding agent, since \(since)") }
    switch hold.source {
    case .manual: return String(localized: "You started it at \(since)")
    case .trigger:
      let rules = model.triggerRules.filter { $0.name == hold.label }
      if rules.count == 1, let rule = rules.first { return rule.sentence() }
      return String(localized: "Trigger, since \(since)")
    default: return String(localized: "\(hold.source.displayName), since \(since)")
    }
  }

  private func time(_ hold: Hold, renews: Bool, now: Date) -> String {
    if let end = hold.expiry, !renews {
      return String(localized: "\(AppModel.remaining(until: end, now: now)) left")
    }
    return String(localized: "\(shortDuration(now.timeIntervalSince(hold.createdAt))) so far")
  }

  /// Offered only while neither agents nor triggers are set up.
  @ViewBuilder private var suggestions: some View {
    if agentsSetUp == false && model.triggerRules.isEmpty {
      VStack(alignment: .leading, spacing: 12) {
        heading("Let it stay awake by itself")
        VStack(spacing: 0) {
          #if !MAS_CHANNEL
            suggestion(
              symbol: "terminal", title: String(localized: "While your coding agents work"),
              detail: String(localized: "Claude Code, Codex, OpenCode and more"),
              action: String(localized: "Set up agents")
            ) { navigation.show(.agents) }
          #endif
          suggestion(
            symbol: "bolt", title: String(localized: "While an app or a build is running"),
            detail: String(localized: "Or on a schedule, a network or a display"),
            action: String(localized: "Add a trigger")
          ) { navigation.show(.triggers) }
        }
      }
    }
  }

  private func suggestion(
    symbol: String, title: String, detail: String, action: String, run: @escaping () -> Void
  ) -> some View {
    HStack(spacing: 16) {
      IconTile(symbol: symbol)
      VStack(alignment: .leading, spacing: 2) {
        Text(verbatim: title).font(DesignFont.sans(SettingsFont.rowName, .medium))
          .fixedSize(horizontal: false, vertical: true)
        Text(verbatim: detail).secondaryText()
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Button(action: run) { Text(verbatim: action) }
    }
    .listRow()
  }

  private var side: some View {
    TimelineView(PausableSchedule(base: EveryMinuteTimelineSchedule(), paused: !windowVisible)) {
      context in
      // The timeline's date is the start of the minute, which would miss a hold just started.
      let figures = figures(now: max(context.date, Date()))
      if !figures.isEmpty {
        VStack(alignment: .leading, spacing: 18) {
          if let seconds = figures.awakeSeconds {
            figure(shortDuration(seconds), String(localized: "awake today"))
          }
          if let runs = figures.agentRuns {
            figure(String(runs), String(localized: "agent runs today"))
          }
          if let percent = figures.batteryPercent {
            figure(
              String(localized: "\(percent)%"),
              figures.onBattery.map {
                $0
                  ? String(localized: "battery, not plugged in")
                  : String(localized: "battery, plugged in")
              } ?? String(localized: "battery"))
          }
        }
        .padding(.horizontal, 24).padding(.vertical, 22)
        .frame(width: Self.sideWidth, alignment: .leading)
        .background(DesignPalette.soft, in: RoundedRectangle(cornerRadius: 14))
      }
    }
    .frame(width: Self.sideWidth)
  }

  private func figures(now: Date) -> TodayFigures {
    #if MAS_CHANNEL
      let countsAgents = false
    #else
      let countsAgents = true
    #endif
    return TodayFigures(
      history: model.history,
      saved: model.settings.historyEnabled && model.historyIssue == nil,
      power: model.engine.power, now: now, countsAgents: countsAgents)
  }

  private func figure(_ value: String, _ label: String) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(verbatim: value).font(DesignFont.heading(SettingsFont.stat)).monospacedDigit()
      Text(verbatim: label).secondaryText(SettingsFont.control)
    }
    .accessibilityElement(children: .combine)
  }
}

extension OverviewSettings where More == EmptyView {
  init(model: AppModel, navigation: SettingsNavigation) {
    self.init(model: model, navigation: navigation) {}
  }
}
