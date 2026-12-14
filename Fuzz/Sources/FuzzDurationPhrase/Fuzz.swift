import DilatedCore
import Foundation
import FuzzSupport

// Entry points: DurationPhrase.parse and TimeInput.duration, .sessionDuration and .until.
// The first byte picks the calendar (low two bits) and the clock (next two bits); the
// rest is the phrase.
private func makeCalendar(_ zone: String, _ locale: String) -> Calendar {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = TimeZone(identifier: zone)!
  calendar.locale = Locale(identifier: locale)
  return calendar
}

private let calendars = [
  makeCalendar("UTC", "en_US"),
  makeCalendar("UTC", "en_GB"),
  makeCalendar("America/New_York", "en_US"),
  makeCalendar("America/New_York", "en_GB"),
]

// 2026-12-14 12:00 UTC, and the day before the 2027 US spring-forward and fall-back changes.
private let clocks = [
  Date(timeIntervalSince1970: 1_797_249_600),
  Date(timeIntervalSince1970: 1_804_939_200),
  Date(timeIntervalSince1970: 1_825_502_400),
  Date(timeIntervalSince1970: 0),
]

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzOneInput(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> CInt {
  let data = fuzzData(bytes, count)
  guard let selector = data.first else { return 0 }
  let calendar = calendars[Int(selector & 3)]
  let now = clocks[Int((selector >> 2) & 3)]
  let text = String(decoding: data.dropFirst(), as: UTF8.self)

  switch DurationPhrase.parse(text, now: now, calendar: calendar) {
  case .duration(let seconds):
    require(
      seconds.isFinite && seconds > 0 && seconds <= DurationPhrase.maximumSeconds,
      "duration \(seconds) is out of range for \(text.debugDescription)"
    )
  case .deadline(let date):
    require(date > now, "deadline is not after now for \(text.debugDescription)")
    require(
      date.timeIntervalSince(now) <= DurationPhrase.maximumSeconds,
      "deadline is past the maximum for \(text.debugDescription)"
    )
  case .rejected:
    break
  }

  if let seconds = try? TimeInput.duration(text) {
    require(seconds.isFinite && seconds > 0 && seconds <= 315_576_000, "legacy duration range")
  }
  if let seconds = try? TimeInput.sessionDuration(text, now: now, calendar: calendar) {
    require(seconds.isFinite && seconds > 0, "session duration \(seconds) is not positive")
  }
  if let date = try? TimeInput.until(text, now: now, calendar: calendar) {
    require(date > now, "until time is not after now for \(text.debugDescription)")
  }
  return 0
}
