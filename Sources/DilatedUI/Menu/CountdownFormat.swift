import Foundation

public enum CountdownHourCycle: String, Codable, CaseIterable, Sendable {
  case system, twelveHour, twentyFourHour
  var label: String {
    switch self {
    case .system: String(localized: "Use Mac setting")
    case .twelveHour: String(localized: "12-hour")
    case .twentyFourHour: String(localized: "24-hour")
    }
  }
  func locale(_ base: Locale) -> Locale {
    guard self != .system else { return base }
    var components = Locale.Components(locale: base)
    components.hourCycle = self == .twelveHour ? .oneToTwelve : .zeroToTwentyThree
    return Locale(components: components)
  }
}

public enum CountdownTextSize: String, Codable, CaseIterable, Sendable {
  case small, standard
  var label: String {
    self == .small ? String(localized: "Small") : String(localized: "Standard")
  }
  var pointSize: CGFloat { self == .small ? 11 : 12 }
}

public enum CountdownSeconds: String, Codable, CaseIterable, Sendable {
  case automatic, show, hide
  var label: String {
    switch self {
    case .automatic: String(localized: "Format default")
    case .show: String(localized: "Show")
    case .hide: String(localized: "Hide")
    }
  }
}

public enum CountdownFormat: String, Codable, CaseIterable, Sendable {
  case compact, clock, endTime

  var label: String { label(seconds: .automatic) }
  func label(seconds: CountdownSeconds) -> String {
    switch self {
    case .compact:
      seconds == .show
        ? String(localized: "Compact · 1h 30m 0s") : String(localized: "Compact · 1h 30m")
    case .clock:
      seconds == .hide ? String(localized: "Clock · 1:30") : String(localized: "Clock · 1:30:00")
    case .endTime: String(localized: "End time")
    }
  }

  @MainActor func remaining(
    until date: Date, now: Date, seconds: CountdownSeconds = .automatic,
    hourCycle: CountdownHourCycle = .system, locale: Locale = .autoupdatingCurrent,
    calendar: Calendar = .autoupdatingCurrent
  ) -> String {
    if self == .endTime {
      let style = Date.FormatStyle(
        date: calendar.isDate(date, inSameDayAs: now) ? .omitted : .abbreviated,
        time: seconds == .show ? .standard : .shortened,
        locale: hourCycle.locale(locale), calendar: calendar, timeZone: calendar.timeZone)
      return date.formatted(style)
    }
    if self == .compact && seconds == .automatic {
      return AppModel.remaining(until: date, now: now)
    }
    let total = max(0, Int(ceil(date.timeIntervalSince(now))))
    if seconds == .hide {
      let minutes = (total + 59) / 60
      if self == .clock { return String(format: "%d:%02d", minutes / 60, minutes % 60) }
      return minutes >= 60
        ? String(localized: "\(String(minutes / 60))h \(String(minutes % 60))m")
        : String(localized: "\(String(minutes))m")
    }
    if self == .compact {
      return total >= 3600
        ? String(
          localized:
            "\(String(total / 3600))h \(String((total % 3600) / 60))m \(String(total % 60))s")
        : total >= 60
          ? String(localized: "\(String(total / 60))m \(String(total % 60))s")
          : String(localized: "\(String(total))s")
    }
    return total >= 3600
      ? String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
      : String(format: "%d:%02d", total / 60, total % 60)
  }
}
