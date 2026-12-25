import Foundation

/// The hold time on one calendar day.
public struct HistoryDay: Equatable, Identifiable, Sendable {
  public let start: Date
  public let seconds: TimeInterval
  public var id: Date { start }
}

extension SessionHistory {
  /// Saved and running records that overlap `interval`, running ones ending at `now`.
  public func records(overlapping interval: DateInterval, now: Date, source: HoldSource? = nil)
    -> [SessionRecord]
  {
    (records + active).filter {
      (source == nil || $0.source == source)
        && $0.startedAt < interval.end && ($0.endedAt ?? now) > interval.start
    }
  }

  /// Time held inside `interval`, with overlapping records counted once.
  public func awakeSeconds(in interval: DateInterval, now: Date, source: HoldSource? = nil)
    -> TimeInterval
  {
    var end = interval.start
    var total: TimeInterval = 0
    let spans = records(overlapping: interval, now: now, source: source)
      .map { ($0.startedAt, min($0.endedAt ?? now, interval.end)) }.sorted { $0.0 < $1.0 }
    for (start, stop) in spans where stop > end {
      total += stop.timeIntervalSince(max(start, end))
      end = stop
    }
    return total
  }

  /// The last `count` calendar days, oldest first and ending with today.
  public func days(
    _ count: Int, now: Date, calendar: Calendar = .current, source: HoldSource? = nil
  ) -> [HistoryDay] {
    let today = calendar.startOfDay(for: now)
    return (0..<max(0, count)).reversed().compactMap { back in
      guard let shifted = calendar.date(byAdding: .day, value: -back, to: today),
        let next = calendar.date(byAdding: .day, value: 1, to: shifted)
      else { return nil }
      // Where midnight is skipped or repeated, the day starts when the calendar says it does.
      let day = DateInterval(
        start: calendar.startOfDay(for: shifted), end: calendar.startOfDay(for: next))
      return HistoryDay(start: day.start, seconds: awakeSeconds(in: day, now: now, source: source))
    }
  }
}
