import Foundation

public enum AwakeWidgetStatus: Equatable, Sendable {
  /// `until` is nil for a hold with no end.
  case awake(until: Date?)
  /// Awake with no end to show, until the work that holds it is done.
  case awakeWhileNeeded
  case paused
  case off
}

public struct AwakeWidgetEntry: Equatable, Sendable {
  public let date: Date
  public let status: AwakeWidgetStatus

  public init(date: Date, status: AwakeWidgetStatus) {
    self.date = date
    self.status = status
  }
}

public struct AwakeWidgetTimeline: Equatable, Sendable {
  /// An app that crashed can't reload the widget, so a state that claims the app is there is rechecked.
  public static let refreshInterval: TimeInterval = 900
  public let entries: [AwakeWidgetEntry]
  public let refresh: Date?

  /// When a hold ends, with the day if that isn't the day of the entry showing it.
  public static func endText(
    _ end: Date, from date: Date, locale: Locale = .autoupdatingCurrent,
    calendar: Calendar = .autoupdatingCurrent
  ) -> String {
    var style = Date.FormatStyle(
      date: calendar.isDate(end, inSameDayAs: date) ? .omitted : .abbreviated, time: .shortened,
      locale: locale, calendar: calendar)
    style.timeZone = calendar.timeZone
    return end.formatted(style)
  }

  public init(state: AwakeControlState?, hostIsRunning: Bool, now: Date) {
    guard let state, hostIsRunning else {
      entries = [.init(date: now, status: .off)]
      refresh = nil
      return
    }
    let idle: AwakeWidgetStatus = state.automationPaused ? .paused : .off
    let recheck = now.addingTimeInterval(Self.refreshInterval)
    guard state.isAwake(at: now, hostIsRunning: true) else {
      entries = [.init(date: now, status: idle)]
      refresh = state.automationPaused ? recheck : nil
      return
    }
    let end = state.latestExpiry
    // A renewal still gets its off entry, so a lease that lapses after a crash shows as off.
    let awake: AwakeWidgetStatus =
      state.whileNeeded == true ? .awakeWhileNeeded : .awake(until: end)
    entries =
      [.init(date: now, status: awake)]
      + (end.map { [.init(date: $0, status: idle)] } ?? [])
    refresh = min(recheck, end ?? recheck)
  }
}
