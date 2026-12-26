import DilatedControl
import DilatedCore
import Foundation
import SwiftUI

/// What the Awake page says about the running holds.
enum AwakeHeadline: Equatable {
  case asleep
  /// `untilStopped` is false when nothing needs stopping: every open-ended hold ends by itself, such
  /// as a trigger's, or the latest deadline is one that gets renewed.
  case indefinite(untilStopped: Bool)
  case until(Date)

  /// Open-ended wins, otherwise the latest deadline. A deadline that gets renewed isn't an end, so
  /// it reads as open-ended too.
  init(holds: [Hold]) {
    let open = holds.filter { $0.expiry == nil }
    if !open.isEmpty {
      self = .indefinite(untilStopped: open.contains { !Self.endsItself($0) })
    } else if let end = holds.compactMap(\.expiry).max() {
      self =
        holds.contains { $0.expiry == end && !$0.deadlineRenews }
        ? .until(end) : .indefinite(untilStopped: false)
    } else {
      self = .asleep
    }
  }

  private static func endsItself(_ hold: Hold) -> Bool {
    switch hold.source {
    case .trigger: true
    // A manual hold with any other label waits for an app or a download.
    case .manual: !["Keep awake", "Widget", "Control Center"].contains(hold.label)
    default: false
    }
  }
}

/// The big countdown, rounded the way the menu rounds it.
struct AwakeCountdown: Equatable {
  let hours: Int
  let minutes: Int
  let underAMinute: Bool

  init(until end: Date, now: Date) {
    let seconds = max(0, Int(ceil(end.timeIntervalSince(now))))
    hours = seconds / 3600
    minutes = seconds >= 3600 ? seconds % 3600 / 60 : max(1, (seconds + 59) / 60)
    underAMinute = seconds < 60
  }

  func spokenDuration(locale: Locale = .autoupdatingCurrent) -> String {
    Duration.seconds(hours * 3600 + minutes * 60).formatted(
      Duration.UnitsFormatStyle(allowedUnits: [.hours, .minutes], width: .wide).locale(locale))
  }

  static func endTime(
    _ end: Date, now: Date, hourCycle: CountdownHourCycle = .system,
    locale: Locale = .autoupdatingCurrent, calendar: Calendar = .autoupdatingCurrent
  ) -> String {
    end.formatted(
      Date.FormatStyle(
        date: calendar.isDate(end, inSameDayAs: now) ? .omitted : .abbreviated, time: .shortened,
        locale: hourCycle.locale(locale), calendar: calendar, timeZone: calendar.timeZone))
  }
}

/// Wakes only when a shown minute changes, for any of the given deadlines.
struct MinuteSchedule: TimelineSchedule {
  let ends: [Date]

  func next(after date: Date) -> Date {
    let changes = ends.flatMap { end -> [Date] in
      let left = end.timeIntervalSince(date)
      // Under an hour the minute drops on a whole one, over it a second later.
      return [0.0, 1.0].compactMap { early in
        let target = (ceil((left + early) / 60) - 1) * 60 - early
        return target >= 0 ? end.addingTimeInterval(0.01 - target) : nil
      }
    }
    // Holds without a deadline count up, so they still move once a minute.
    return changes.filter { $0 > date }.min() ?? date.addingTimeInterval(60)
  }

  func entries(from start: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
    AnySequence(sequence(first: start) { next(after: $0) })
  }
}

/// `base`, or a single draw while the Settings window can't be seen.
struct PausableSchedule<Base: TimelineSchedule>: TimelineSchedule {
  let base: Base
  let paused: Bool

  func entries(from start: Date, mode: TimelineScheduleMode) -> AnySequence<Date> {
    paused
      ? AnySequence(CollectionOfOne(start))
      : AnySequence(base.entries(from: start, mode: mode))
  }
}

extension EnvironmentValues {
  @Entry var settingsWindowVisible = true
}

/// The preset pill that is running, or nil when that can't be told.
enum RunningPreset: Equatable {
  case minutes(Int)
  case indefinite

  init?(holds: [Hold], presets: [Int]) {
    let manual = holds.filter { $0.source == .manual }
    if manual.contains(where: { $0.label == "Keep awake" && $0.expiry == nil }) {
      self = .indefinite
      return
    }
    guard !holds.contains(where: { $0.expiry == nil }),
      let latest = holds.compactMap(\.expiry).max(),
      let timer = manual.first(where: { $0.label == "Manual timer" && $0.expiry == latest })
    else { return nil }
    let length = latest.timeIntervalSince(timer.createdAt)
    guard let preset = presets.first(where: { abs(Double($0 * 60) - length) < 1 }) else {
      return nil
    }
    self = .minutes(preset)
  }
}

/// The side block's figures. A figure that can't be measured is nil.
struct TodayFigures: Equatable {
  var awakeSeconds: TimeInterval?
  var agentRuns: Int?
  var batteryPercent: Int?
  /// Nil when macOS doesn't say what's powering the Mac.
  var onBattery: Bool?

  var isEmpty: Bool { awakeSeconds == nil && agentRuns == nil && batteryPercent == nil }

  init(
    history: SessionHistory, saved: Bool, power: PowerState, now: Date,
    calendar: Calendar = .current, countsAgents: Bool
  ) {
    if saved {
      let start = calendar.startOfDay(for: now)
      let day = DateInterval(start: start, end: max(start, now))
      awakeSeconds = history.awakeSeconds(in: day, now: now)
      if countsAgents {
        agentRuns =
          history.records(overlapping: day, now: now, source: .lease)
          .filter { AgentHold.tool(label: $0.label) != nil }.count
      }
    }
    batteryPercent = power.batteryPercent
    onBattery = power.sourceUnavailable == true ? nil : power.onBattery
  }
}

/// Holds that a coding agent's hook started.
enum AgentHold {
  static func tool(label: String) -> AgentHookTool? {
    AgentHookTool.allCases.first { label == AgentCommand.hookLabel(for: $0.rawValue) }
  }
}

extension Hold {
  /// Agent and `dilated run` deadlines are renewals, not the time the work ends.
  var deadlineRenews: Bool {
    source == .runner || (source == .lease && AgentHold.tool(label: label) != nil)
  }
}

/// "5h 12m", "48m" or "0m". Numbers go in as strings so a long total isn't digit grouped.
func shortDuration(_ seconds: TimeInterval) -> String {
  let seconds = Int(max(0, min(seconds, Double(Int.max / 2))))
  return seconds >= 3600
    ? String(localized: "\(String(seconds / 3600))h \(String(seconds % 3600 / 60))m")
    : String(localized: "\(String(seconds / 60))m")
}
