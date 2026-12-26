import AppKit
import DilatedCore

extension TriggerRule {
  /// Every condition in one sentence. Negated ones follow "unless".
  func sentence(appName: (String) -> String = TriggerCriterion.installedName) -> String {
    let wanted = criteria.filter { !$0.isNegated }.map { $0.clause(appName: appName) }
    let excluded = criteria.filter(\.isNegated).map { $0.base.clause(appName: appName) }
    let all = wanted.joined(separator: String(localized: " and "))
    let none = excluded.joined(separator: String(localized: " or "))
    if excluded.isEmpty { return String(localized: "While \(all)") }
    if wanted.isEmpty { return String(localized: "Unless \(none)") }
    return String(localized: "While \(all), unless \(none)")
  }
}

extension TriggerCriterion {
  static func installedName(_ bundleID: String) -> String {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map {
      FileManager.default.displayName(atPath: $0.path)
    } ?? bundleID
  }

  /// The condition as the middle of a sentence. Numbers go in as strings so they aren't grouped.
  fileprivate func clause(appName: (String) -> String) -> String {
    switch self {
    case .not(let inner): inner.clause(appName: appName)
    case .application(let bundleID, let frontmost):
      frontmost
        ? String(localized: "\(appName(bundleID)) is in front")
        : String(localized: "\(appName(bundleID)) is open")
    case .process(let name): String(localized: "\(name) is running")
    case .processInstance(let identity):
      String(localized: "process \(String(identity.pid)) is running")
    case .schedule(let schedule): Self.scheduleClause(schedule)
    case .power(let onBattery):
      onBattery
        ? String(localized: "the Mac is on battery")
        : String(localized: "a power adapter is connected")
    case .battery(let minimum, let maximum):
      String(localized: "the battery is between \(String(minimum))% and \(String(maximum))%")
    case .displays(let minimum, let maximum, let external):
      if external && minimum == 1 && maximum == 32 {
        String(localized: "an external display is connected")
      } else if external {
        String(
          localized: "\(String(minimum)) to \(String(maximum)) external displays are connected")
      } else {
        String(localized: "\(String(minimum)) to \(String(maximum)) displays are connected")
      }
    case .mirrored(let mirrored):
      mirrored
        ? String(localized: "displays are mirrored")
        : String(localized: "displays aren't mirrored")
    case .network(let address): String(localized: "the IP address is in \(address)")
    case .gateway(let address): String(localized: "the gateway is in \(address)")
    case .dns(let address): String(localized: "a DNS server is in \(address)")
    case .wifi(let ssid): String(localized: "Wi-Fi is “\(WiFiSSID.label(ssid))”")
    case .volume(let path): String(localized: "a volume is mounted at \(path)")
    case .audioOutput(_, let name): String(localized: "sound goes to \(name)")
    case .usb(let device, let name):
      device.serialNumber == nil
        ? String(localized: "a USB device like \(name) is connected")
        : String(localized: "\(name) is connected by USB")
    case .bluetooth(_, let name): String(localized: "\(name) is connected by Bluetooth")
    case .cpu(let percent, let atLeast):
      atLeast
        ? String(localized: "CPU use is at least \(String(percent))%")
        : String(localized: "CPU use is at most \(String(percent))%")
    case .networkThroughput(let kilobytes, let atLeast):
      atLeast
        ? String(localized: "network traffic is at least \(String(kilobytes)) KB/s")
        : String(localized: "network traffic is at most \(String(kilobytes)) KB/s")
    case .diskThroughput(let kilobytes, let atLeast):
      atLeast
        ? String(localized: "disk traffic is at least \(String(kilobytes)) KB/s")
        : String(localized: "disk traffic is at most \(String(kilobytes)) KB/s")
    case .idle(60, true): String(localized: "you've been idle for at least 1 minute")
    case .idle(60, false): String(localized: "you've been idle for at most 1 minute")
    case .idle(let seconds, let atLeast):
      atLeast
        ? String(localized: "you've been idle for at least \((seconds / 60).formatted()) minutes")
        : String(localized: "you've been idle for at most \((seconds / 60).formatted()) minutes")
    case .mediaInUse(let source):
      switch source {
      case .either: String(localized: "the camera or microphone is in use")
      case .camera: String(localized: "the camera is in use")
      case .microphone: String(localized: "the microphone is in use")
      }
    case .audioPlaying: String(localized: "audio is playing")
    case .remoteSession(let kind):
      switch kind {
      case .either: String(localized: "someone is connected by SSH or Screen Sharing")
      case .ssh: String(localized: "someone is connected by SSH")
      case .screenSharing: String(localized: "someone is connected by Screen Sharing")
      }
    case .calendarEvent(let lead, let trail, _):
      if lead != 0 && trail != 0 {
        String(
          localized:
            "a calendar event is on, from \(String(lead)) min before to \(String(trail)) min after")
      } else if lead != 0 {
        String(localized: "a calendar event is on or starts within \(String(lead)) min")
      } else if trail != 0 {
        String(localized: "a calendar event is on or ended within \(String(trail)) min")
      } else {
        String(localized: "a calendar event is on")
      }
    }
  }

  private static func scheduleClause(_ schedule: WeeklySchedule) -> String {
    let names = Calendar.current.weekdaySymbols
    // Monday first, so weekdays read as one run.
    let order = schedule.weekdays.sorted { ($0 + 5) % 7 < ($1 + 5) % 7 }
    let run = order.count > 2 && zip(order, order.dropFirst()).allSatisfy { $1 == $0 % 7 + 1 }
    let days =
      order.count == 7
      ? String(localized: "every day")
      : run
        ? String(localized: "\(names[order[0] - 1]) to \(names[order[order.count - 1] - 1])")
        : order.map { names[$0 - 1] }.formatted(.list(type: .and))
    if schedule.startMinute == schedule.endMinute { return String(localized: "it's \(days)") }
    let from = String(format: "%02d:%02d", schedule.startMinute / 60, schedule.startMinute % 60)
    let to = String(format: "%02d:%02d", schedule.endMinute / 60, schedule.endMinute % 60)
    return String(localized: "it's \(days), \(from)–\(to)")
  }
}
