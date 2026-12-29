import Darwin
import Foundation

public struct WeeklySchedule: Codable, Equatable, Sendable {
  public var weekdays: Set<Int>
  public var startMinute: Int
  public var endMinute: Int
  public init(weekdays: Set<Int>, startMinute: Int, endMinute: Int) {
    self.weekdays = weekdays
    self.startMinute = startMinute
    self.endMinute = endMinute
  }
  public var isValid: Bool {
    !weekdays.isEmpty && weekdays.allSatisfy { (1...7).contains($0) }
      && (0..<1440).contains(startMinute) && (0..<1440).contains(endMinute)
  }
  public func contains(_ date: Date, calendar: Calendar = .current) -> Bool {
    guard isValid else { return false }
    let parts = calendar.dateComponents([.weekday, .hour, .minute], from: date)
    guard let day = parts.weekday, let hour = parts.hour, let minute = parts.minute else {
      return false
    }
    let time = hour * 60 + minute
    if startMinute == endMinute { return weekdays.contains(day) }
    if startMinute < endMinute {
      return weekdays.contains(day) && time >= startMinute && time < endMinute
    }
    let previous = day == 1 ? 7 : day - 1
    return (weekdays.contains(day) && time >= startMinute)
      || (weekdays.contains(previous) && time < endMinute)
  }
  public func nextBoundary(after date: Date, calendar: Calendar = .current) -> Date? {
    guard isValid else { return nil }
    var candidates: [Date] = []
    for day in weekdays {
      let endDay = startMinute > endMinute ? day % 7 + 1 : day
      let boundaries =
        startMinute == endMinute
        ? [(day, 0), (day % 7 + 1, 0)] : [(day, startMinute), (endDay, endMinute)]
      for (weekday, minute) in boundaries {
        for repeated: Calendar.RepeatedTimePolicy in [.first, .last] {
          if let next = calendar.nextDate(
            after: date,
            matching: DateComponents(
              hour: minute / 60, minute: minute % 60, second: 0, weekday: weekday),
            matchingPolicy: .nextTime, repeatedTimePolicy: repeated)
          {
            candidates.append(next)
          }
        }
      }
    }
    return candidates.min()
  }
}

public struct ProcessIdentity: Codable, Equatable, Hashable, Sendable {
  public var pid: Int32
  public var startedAtMicroseconds: UInt64
  public init(pid: Int32, startedAtMicroseconds: UInt64) {
    self.pid = pid
    self.startedAtMicroseconds = startedAtMicroseconds
  }
}

public indirect enum TriggerCriterion: Codable, Equatable, Sendable {
  case application(bundleID: String, frontmostOnly: Bool)
  case process(name: String)
  case processInstance(ProcessIdentity)
  case schedule(WeeklySchedule)
  case power(onBattery: Bool)
  case battery(minimum: Int, maximum: Int)
  case displays(minimum: Int, maximum: Int, externalOnly: Bool)
  case mirrored(Bool)
  case network(address: String)
  case gateway(address: String)
  case dns(address: String)
  case wifi(ssid: Data)
  case volume(path: String)
  case audioOutput(uid: String, name: String)
  case usb(device: USBDeviceIdentity, name: String)
  case bluetooth(device: BluetoothDeviceIdentity?, name: String)
  case cpu(percent: Int, atLeast: Bool)
  case networkThroughput(kilobytesPerSecond: Int, atLeast: Bool)
  case diskThroughput(kilobytesPerSecond: Int, atLeast: Bool)
  case idle(seconds: TimeInterval, atLeast: Bool)
  case mediaInUse(source: MediaSource)
  case audioPlaying
  case remoteSession(kind: RemoteSessionKind)
  case calendarEvent(leadMinutes: Int, trailMinutes: Int, includeAllDay: Bool)
  /// The opposite of the inner condition, which can't be another `not`.
  case not(TriggerCriterion)

  public var isNegated: Bool {
    if case .not = self { true } else { false }
  }
  /// The condition inside `not`, or this one.
  public var base: TriggerCriterion {
    if case .not(let inner) = self { inner } else { self }
  }
}

/// The times of one calendar event. Nothing else about an event leaves the reader.
public struct CalendarEventSnapshot: Equatable, Sendable {
  public var start: Date
  public var end: Date
  public var isAllDay: Bool
  public init(start: Date, end: Date, isAllDay: Bool) {
    self.start = start
    self.end = end
    self.isAllDay = isAllDay
  }
  /// Half-open: from `leadMinutes` before the start up to, but not at, `trailMinutes` after the end.
  public func matches(at now: Date, leadMinutes: Int, trailMinutes: Int, includeAllDay: Bool)
    -> Bool
  {
    guard includeAllDay || !isAllDay, end >= start else { return false }
    return now >= start.addingTimeInterval(-Double(leadMinutes) * 60)
      && now < end.addingTimeInterval(Double(trailMinutes) * 60)
  }
}

/// Which incoming connections a "Remote session" condition watches.
public enum RemoteSessionKind: String, Codable, CaseIterable, Equatable, Sendable {
  case either
  case ssh
  case screenSharing
}

/// One running process as the remote session reader reports it.
public struct RemoteProcessSnapshot: Equatable, Sendable {
  public var name: String
  public var uid: uid_t
  public init(name: String, uid: uid_t) {
    self.name = name
    self.uid = uid
  }
}

/// Whether anyone is connected to this Mac over SSH or Screen Sharing right now.
public struct RemoteSessionUsage: Equatable, Sendable {
  public var ssh: Bool
  public var screenSharing: Bool
  public init(ssh: Bool, screenSharing: Bool) {
    self.ssh = ssh
    self.screenSharing = screenSharing
  }
  public init(processes: [RemoteProcessSnapshot]) {
    // `sshd-session` runs as root before sign-in and as a system account during authentication.
    // Only a signed-in session runs as a person's account.
    ssh = processes.contains { $0.name == "sshd-session" && $0.uid >= 500 }
    // Starts when a client connects and exits shortly after it disconnects.
    screenSharing = processes.contains { $0.name == "screensharingd" }
  }
}

/// Which capture hardware a "camera or microphone in use" condition watches.
public enum MediaSource: String, Codable, CaseIterable, Equatable, Sendable {
  case either
  case camera
  case microphone
}

/// One camera as the reader reports it.
public struct MediaDeviceSnapshot: Equatable, Sendable {
  public var isRunning: Bool
  /// The running flag couldn't be read, so `isRunning` isn't a reading.
  public var unreadable: Bool
  public init(isRunning: Bool, unreadable: Bool = false) {
    self.isRunning = isRunning
    self.unreadable = unreadable
  }
}

/// One audio client process. Input and output are separate, so a process that only plays sound
/// never counts as using the microphone, even through a headset that has a mic.
public struct MediaProcessSnapshot: Equatable, Sendable {
  public var isRunningInput: Bool
  public var isRunningOutput: Bool
  /// The input flag couldn't be read, so `isRunningInput` isn't a reading.
  public var inputUnreadable: Bool
  /// The output flag couldn't be read, so `isRunningOutput` isn't a reading.
  public var outputUnreadable: Bool
  public init(
    isRunningInput: Bool, isRunningOutput: Bool, inputUnreadable: Bool = false,
    outputUnreadable: Bool = false
  ) {
    self.isRunningInput = isRunningInput
    self.isRunningOutput = isRunningOutput
    self.inputUnreadable = inputUnreadable
    self.outputUnreadable = outputUnreadable
  }
}

/// Whether any camera is running, or any process is capturing audio input or playing audio, right now.
public struct MediaUsage: Equatable, Sendable {
  public var cameraInUse: Bool
  public var microphoneInUse: Bool
  /// Set when "not in use" can't be trusted because part of the read failed.
  public var cameraUnknown = false
  public var microphoneUnknown = false
  public var audioPlaying: Bool
  public var audioPlayingUnknown = false
  public init(cameraInUse: Bool, microphoneInUse: Bool, audioPlaying: Bool = false) {
    self.cameraInUse = cameraInUse
    self.microphoneInUse = microphoneInUse
    self.audioPlaying = audioPlaying
  }
  /// `nil` when nothing is seen playing but part of the read failed.
  public var audioPlayingState: Bool? {
    audioPlaying ? true : audioPlayingUnknown ? nil : false
  }
  public init(audioProcesses: [MediaProcessSnapshot], cameras: [MediaDeviceSnapshot]) {
    microphoneInUse = audioProcesses.contains { $0.isRunningInput }
    cameraInUse = cameras.contains { $0.isRunning }
    microphoneUnknown = audioProcesses.contains { $0.inputUnreadable }
    cameraUnknown = cameras.contains { $0.unreadable }
    audioPlaying = audioProcesses.contains { $0.isRunningOutput }
    audioPlayingUnknown = audioProcesses.contains { $0.outputUnreadable }
  }
}

extension RemoteSessionKind {
  public func matches(_ usage: RemoteSessionUsage?) -> Bool {
    evaluate(usage) == true
  }

  /// `nil` when sessions can't be read.
  func evaluate(_ usage: RemoteSessionUsage?) -> Bool? {
    guard let usage else { return nil }
    switch self {
    case .either: return usage.ssh || usage.screenSharing
    case .ssh: return usage.ssh
    case .screenSharing: return usage.screenSharing
    }
  }
}

extension MediaSource {
  public func matches(_ usage: MediaUsage?) -> Bool {
    evaluate(usage) == true
  }

  /// `nil` when the watched hardware can't be read.
  func evaluate(_ usage: MediaUsage?) -> Bool? {
    guard let usage else { return nil }
    let inUse: Bool
    let unknown: Bool
    switch self {
    case .either:
      inUse = usage.cameraInUse || usage.microphoneInUse
      unknown = usage.cameraUnknown || usage.microphoneUnknown
    case .camera: (inUse, unknown) = (usage.cameraInUse, usage.cameraUnknown)
    case .microphone: (inUse, unknown) = (usage.microphoneInUse, usage.microphoneUnknown)
    }
    return inUse ? true : unknown ? nil : false
  }
}

public struct TriggerInputs: Sendable {
  public var applications: Set<String> = []
  public var frontmostApplication: String?
  public var processNames: Set<String> = []
  public var processInstances: Set<ProcessIdentity> = []
  /// Executable names and paths of processes that are listed but can't be inspected.
  public var unreadableProcessNames: Set<String> = []
  /// False until the two process sets hold a current scan. Until then an absent process is unknown.
  public var processesAvailable = false
  /// A scan is running that will replace a missing or outdated process reading.
  public var processesPending = false
  public var power = PowerState()
  public var displayCount: Int?
  public var externalDisplayCount: Int?
  public var mirroredDisplays: Bool?
  public var addresses: Set<String> = []
  public var gateways: Set<String> = []
  public var dnsServers: Set<String> = []
  /// False when the network configuration can't be read. Being offline is still available.
  public var networkAvailable = false
  public var wifiSSIDs: Set<Data>?
  public var mountedVolumes: Set<String>?
  public var audioOutputUID: String?
  public var usbDevices: Set<USBDeviceIdentity>?
  /// A connected device couldn't be read, so one missing from `usbDevices` isn't known to be absent.
  public var usbDeviceUnreadable = false
  public var connectedBluetoothDevices: Set<BluetoothDeviceIdentity>?
  public var cpuPercent: Double?
  public var networkBytesPerSecond: Double?
  public var diskBytesPerSecond: Double?
  public var idleSeconds: TimeInterval?
  public var mediaUsage: MediaUsage?
  public var remoteSessions: RemoteSessionUsage?
  public var calendarEvents: [CalendarEventSnapshot]?
  /// False when the cached events are too old to say that no event is on.
  public var calendarEventsCurrent = true
  /// A fetch is running that will replace a missing or outdated set of events.
  public var calendarEventsPending = false
  public init() {}
}

public struct TriggerRule: Codable, Equatable, Identifiable, Sendable {
  public var id = UUID()
  public var name: String
  public var enabled = true
  public var focusControlled = false
  public var criteria: [TriggerCriterion]
  public var displayAwake = false
  public var closedLid = false
  public var lowPowerOverride = false
  public var dwellSeconds: TimeInterval = 0
  public var graceSeconds: TimeInterval = 0
  public var pausedUntil: Date?
  public init(name: String, criteria: [TriggerCriterion]) {
    self.name = name
    self.criteria = criteria
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(UUID.self, forKey: .id)
    name = try values.decode(String.self, forKey: .name)
    enabled = try values.decode(Bool.self, forKey: .enabled)
    focusControlled = try values.decodeIfPresent(Bool.self, forKey: .focusControlled) ?? false
    criteria = try values.decode([TriggerCriterion].self, forKey: .criteria)
    displayAwake = try values.decode(Bool.self, forKey: .displayAwake)
    closedLid = try values.decodeIfPresent(Bool.self, forKey: .closedLid) ?? false
    lowPowerOverride = try values.decode(Bool.self, forKey: .lowPowerOverride)
    dwellSeconds = try values.decode(TimeInterval.self, forKey: .dwellSeconds)
    graceSeconds = try values.decode(TimeInterval.self, forKey: .graceSeconds)
    pausedUntil = try values.decodeIfPresent(Date.self, forKey: .pausedUntil)
  }
  public var validationMessage: String? {
    if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || name.count > 100 {
      return String(localized: "Use a name between 1 and 100 characters.")
    }
    if criteria.isEmpty || criteria.count > 12 {
      return String(localized: "Choose at least one condition, up to 12.")
    }
    if !dwellSeconds.isFinite || !graceSeconds.isFinite
      || !(0...3600).contains(dwellSeconds) || !(0...3600).contains(graceSeconds)
    {
      return String(localized: "Dwell and grace must be between 0 and 3600 seconds.")
    }
    if criteria.contains(where: { !$0.isValid }) {
      return String(localized: "Check the condition values.")
    }
    return nil
  }
  public func matches(_ input: TriggerInputs, now: Date, calendar: Calendar = .current) -> Bool {
    guard validationMessage == nil else { return false }
    return criteria.allSatisfy { $0.evaluate(input, now: now, calendar: calendar) == true }
  }
  /// Nothing is known to be false, and every condition that can't be told yet is waiting for a scan
  /// or fetch that's running.
  func awaitsReading(
    _ input: TriggerInputs, now: Date, calendar: Calendar = .current
  ) -> Bool {
    guard validationMessage == nil else { return false }
    var waiting = false
    for criterion in criteria {
      switch criterion.evaluate(input, now: now, calendar: calendar) {
      case true?: continue
      case false?: return false
      case nil:
        guard criterion.isPending(input) else { return false }
        waiting = true
      }
    }
    return waiting
  }
}

extension TriggerCriterion {
  /// `nil` when Dilated can't read what the condition asks about. It never matches, negated or not.
  func evaluate(_ input: TriggerInputs, now: Date, calendar: Calendar) -> Bool? {
    switch self {
    case .not(let inner):
      // A failed power read leaves `onBattery` at its default. Negating that would invent a match.
      if case .power = inner, input.power.sourceUnavailable == true { return nil }
      if inner.isNegated { return nil }
      return inner.evaluate(input, now: now, calendar: calendar).map { !$0 }
    case .application(let bundleID, let frontmostOnly):
      // Something is always running, so an empty list is a failed read.
      if input.applications.isEmpty { return nil }
      if !input.applications.contains(bundleID) { return false }
      if !frontmostOnly { return true }
      return input.frontmostApplication.map { $0 == bundleID }
    case .process(let name):
      if input.processNames.contains(name) { return true }
      return input.processesAvailable && !input.unreadableProcessNames.contains(name) ? false : nil
    case .processInstance(let identity):
      if input.processInstances.contains(identity) { return true }
      return input.processesAvailable ? false : nil
    case .mirrored(let mirrored): return input.mirroredDisplays.map { $0 == mirrored }
    case .schedule(let schedule): return schedule.contains(now, calendar: calendar)
    case .power(let onBattery): return input.power.onBattery == onBattery
    case .battery(let minimum, let maximum):
      guard let percent = input.power.batteryPercent, (0...100).contains(percent) else {
        return nil
      }
      return (minimum...maximum).contains(percent)
    case .displays(let minimum, let maximum, let externalOnly):
      guard let count = externalOnly ? input.externalDisplayCount : input.displayCount,
        count >= 0
      else { return nil }
      return (minimum...maximum).contains(count)
    case .network(let address):
      return Self.contains(address, in: input.addresses, available: input.networkAvailable)
    case .gateway(let address):
      return Self.contains(address, in: input.gateways, available: input.networkAvailable)
    case .dns(let address):
      return Self.contains(address, in: input.dnsServers, available: input.networkAvailable)
    case .wifi(let ssid): return input.wifiSSIDs.map { $0.contains(ssid) }
    case .volume(let path):
      return input.mountedVolumes.map {
        $0.contains(URL(fileURLWithPath: path).standardizedFileURL.path)
      }
    case .audioOutput(let uid, _): return input.audioOutputUID.map { $0 == uid }
    case .usb(let device, _):
      guard let devices = input.usbDevices else { return nil }
      if devices.contains(where: device.matches) { return true }
      return input.usbDeviceUnreadable ? nil : false
    case .bluetooth(let device, _):
      guard let device else { return nil }
      return input.connectedBluetoothDevices.map { $0.contains(device) }
    case .cpu(let percent, let atLeast):
      guard let value = input.cpuPercent, value.isFinite, (0...100).contains(value) else {
        return nil
      }
      return atLeast ? value >= Double(percent) : value <= Double(percent)
    case .networkThroughput(let kilobytes, let atLeast):
      guard let value = input.networkBytesPerSecond, value.isFinite, value >= 0 else {
        return nil
      }
      return atLeast ? value >= Double(kilobytes) * 1_000 : value <= Double(kilobytes) * 1_000
    case .diskThroughput(let kilobytes, let atLeast):
      guard let value = input.diskBytesPerSecond, value.isFinite, value >= 0 else { return nil }
      return atLeast ? value >= Double(kilobytes) * 1_000 : value <= Double(kilobytes) * 1_000
    case .idle(let seconds, let atLeast):
      guard let value = input.idleSeconds, value.isFinite, (0...315_576_000).contains(value)
      else { return nil }
      return atLeast ? value >= seconds : value <= seconds
    case .mediaInUse(let source): return source.evaluate(input.mediaUsage)
    case .audioPlaying: return input.mediaUsage?.audioPlayingState
    case .remoteSession(let kind): return kind.evaluate(input.remoteSessions)
    case .calendarEvent(let lead, let trail, let includeAllDay):
      guard let events = input.calendarEvents else { return nil }
      if events.contains(where: {
        $0.matches(at: now, leadMinutes: lead, trailMinutes: trail, includeAllDay: includeAllDay)
      }) {
        return true
      }
      return input.calendarEventsCurrent ? false : nil
    }
  }

  /// Whether the reading this condition needs is still on its way.
  func isPending(_ input: TriggerInputs) -> Bool {
    switch base {
    case .process, .processInstance: input.processesPending
    case .calendarEvent: input.calendarEventsPending
    default: false
    }
  }

  private static func contains(_ range: String, in addresses: Set<String>, available: Bool) -> Bool?
  {
    if addresses.contains(where: { AddressRange(range)?.contains($0) == true }) { return true }
    return available ? false : nil
  }
}

extension TriggerCriterion {
  public var isValid: Bool {
    switch self {
    case .application(let bundleID, _): return !bundleID.isEmpty && bundleID.count <= 255
    case .process(let name): return !name.isEmpty && name.count <= 1024
    case .processInstance(let identity):
      return identity.pid > 0 && identity.startedAtMicroseconds > 0
    case .mirrored: return true
    case .schedule(let schedule): return schedule.isValid
    case .power: return true
    case .battery(let minimum, let maximum):
      return minimum >= 0 && maximum <= 100 && minimum <= maximum
    case .displays(let minimum, let maximum, _):
      return minimum >= 0 && maximum <= 32 && minimum <= maximum
    case .network(let address), .gateway(let address), .dns(let address):
      return AddressRange(address) != nil
    case .wifi(let ssid): return (1...32).contains(ssid.count)
    case .volume(let path): return path.hasPrefix("/") && path.count <= 1024 && !path.contains("\0")
    case .audioOutput(let uid, let name):
      return !uid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && uid.count <= 1024 && !uid.contains("\0")
        && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && name.count <= 255
    case .usb(let device, let name):
      return device.isValid && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && name.count <= 255
    case .bluetooth(let device, let name):
      return device != nil && !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        && name.count <= 255
    case .cpu(let percent, _): return (0...100).contains(percent)
    case .networkThroughput(let kilobytes, _): return (0...10_000_000).contains(kilobytes)
    case .diskThroughput(let kilobytes, _): return (0...10_000_000).contains(kilobytes)
    case .idle(let seconds, _): return seconds.isFinite && (0...315_576_000).contains(seconds)
    case .mediaInUse, .audioPlaying, .remoteSession: return true
    case .calendarEvent(let lead, let trail, _):
      return (0...120).contains(lead) && (0...120).contains(trail)
    case .not(let inner): return !inner.isNegated && inner.isValid
    }
  }
}

private struct AddressRange {
  let bytes: [UInt8]
  let prefix: Int
  let namesZone: Bool
  init?(_ text: String) {
    let parts = text.split(separator: "/", omittingEmptySubsequences: false)
    guard (1...2).contains(parts.count), let bytes = Self.parse(String(parts[0])) else {
      return nil
    }
    let prefix = parts.count == 1 ? bytes.count * 8 : Int(parts[1]) ?? -1
    guard (0...bytes.count * 8).contains(prefix) else { return nil }
    self.bytes = bytes
    self.prefix = prefix
    namesZone = text.contains("%")
  }
  func contains(_ reported: String) -> Bool {
    // macOS can name the interface on a link-local address, and inet_pton writes its index into
    // the bytes, so a rule without one is compared without it.
    let address =
      namesZone || !reported.contains(":") ? reported : String(reported.prefix { $0 != "%" })
    guard let candidate = Self.parse(address), bytes.count == candidate.count else { return false }
    for index in bytes.indices {
      let bits = min(8, max(0, prefix - index * 8))
      let mask = UInt8(truncatingIfNeeded: 0xff << (8 - bits))
      if bytes[index] & mask != candidate[index] & mask { return false }
    }
    return true
  }
  private static func parse(_ address: String) -> [UInt8]? {
    let family = address.contains(":") ? AF_INET6 : AF_INET
    var bytes = [UInt8](repeating: 0, count: family == AF_INET6 ? 16 : 4)
    guard address.withCString({ inet_pton(family, $0, &bytes) }) == 1 else { return nil }
    return bytes
  }
}

public struct TriggerEvaluator: Sendable {
  private struct Runtime: Sendable {
    var rule: TriggerRule
    var holdID: UUID?
    var matchedSince: TimeInterval?
    var missingSince: TimeInterval?
    var pendingSince: TimeInterval?
    var suppressed = false
  }
  /// The longest a reading that hasn't arrived keeps a hold.
  private static let pendingLimit: TimeInterval = 60
  private var runtime: [UUID: Runtime] = [:]
  /// Uptime of the last reconcile. A deadline is pending only if it was still ahead of this, so a
  /// deadline that passes between reconcile and scheduling fires immediately instead of vanishing.
  private var reconciledUptime: TimeInterval?
  public private(set) var statuses: [UUID: String] = [:]
  public var activeHoldIDs: [UUID: UUID] {
    Dictionary(
      uniqueKeysWithValues: runtime.compactMap { id, state in
        state.holdID.map { (id, $0) }
      })
  }
  public init() {}
  public func nextEvaluation(
    now: Date = Date(), uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> Date? {
    runtime.values.compactMap { state -> Date? in
      let deadline: TimeInterval?
      if state.holdID == nil, !state.suppressed, let began = state.matchedSince {
        deadline = began + state.rule.dwellSeconds
      } else if state.holdID != nil, let began = state.pendingSince,
        began + Self.pendingLimit > (reconciledUptime ?? uptime)
      {
        deadline = began + Self.pendingLimit
      } else if state.holdID != nil, let began = state.missingSince {
        deadline = began + state.rule.graceSeconds
      } else {
        deadline = nil
      }
      guard let deadline, deadline > (reconciledUptime ?? uptime) else { return nil }
      return now.addingTimeInterval(max(0, deadline - uptime))
    }.min()
  }
  public mutating func resume(id: UUID, engine: inout WakeEngine) {
    if let holdID = runtime.removeValue(forKey: id)?.holdID {
      engine.stop(id: holdID, reason: .reconfigured)
    }
  }
  public mutating func reconcile(
    rules: [TriggerRule], inputs: TriggerInputs, engine: inout WakeEngine, now: Date = Date(),
    uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) {
    reconciledUptime = uptime
    let ids = Set(rules.map(\.id))
    for id in runtime.keys.filter({ !ids.contains($0) }) {
      if let holdID = runtime.removeValue(forKey: id)?.holdID {
        engine.stop(id: holdID, reason: .reconfigured, now: now)
      }
    }
    statuses = [:]
    for rule in rules {
      var state = runtime[rule.id] ?? Runtime(rule: rule)
      if state.rule != rule {
        if let id = state.holdID { engine.stop(id: id, reason: .reconfigured, now: now) }
        state = Runtime(rule: rule)
      }
      defer { runtime[rule.id] = state }
      let unavailable =
        !rule.enabled || engine.automationPaused || (rule.pausedUntil.map { $0 > now } ?? false)
      if unavailable || rule.validationMessage != nil {
        if let id = state.holdID { engine.stop(id: id, reason: .reconfigured, now: now) }
        state = Runtime(rule: rule)
        statuses[rule.id] =
          rule.validationMessage
          ?? (!rule.enabled ? String(localized: "Off") : String(localized: "Paused"))
        continue
      }
      let matches = rule.matches(inputs, now: now)
      let pending = !matches && rule.awaitsReading(inputs, now: now)
      // A rule that's already holding rides out a short gap, such as the first scan after a wake.
      if pending, let id = state.holdID {
        let began = state.pendingSince ?? uptime
        state.pendingSince = began
        if uptime - began < Self.pendingLimit {
          if engine.holds.contains(where: { $0.id == id }) {
            statuses[rule.id] = String(localized: "Keeping awake")
          } else {
            state.holdID = nil
            state.suppressed = true
            statuses[rule.id] = String(localized: "Stopped until conditions change")
          }
          continue
        }
      } else {
        state.pendingSince = nil
      }
      if !matches {
        state.matchedSince = nil
        // A reading that's on its way hasn't changed the conditions, so a stop still stands.
        if !pending {
          state.suppressed = false
          // Ended while its conditions were already false, so the next match is a new one.
          if let id = state.holdID, !engine.holds.contains(where: { $0.id == id }) {
            state.holdID = nil
          }
        }
        if state.missingSince == nil { state.missingSince = uptime }
        if uptime - (state.missingSince ?? uptime) >= rule.graceSeconds {
          if let id = state.holdID { engine.stop(id: id, reason: .conditionEnded, now: now) }
          state.holdID = nil
        }
        statuses[rule.id] =
          state.suppressed
          ? String(localized: "Stopped until conditions change")
          : state.holdID == nil
            ? String(localized: "Waiting for conditions")
            : String(localized: "Ending after grace period")
        continue
      }
      state.missingSince = nil
      if let id = state.holdID, !engine.holds.contains(where: { $0.id == id }) {
        state.holdID = nil
        state.suppressed = true
      }
      if state.suppressed {
        statuses[rule.id] = String(localized: "Stopped until conditions change")
        continue
      }
      if state.matchedSince == nil { state.matchedSince = uptime }
      guard uptime - (state.matchedSince ?? uptime) >= rule.dwellSeconds else {
        statuses[rule.id] = String(localized: "Waiting for dwell period")
        continue
      }
      if state.holdID == nil {
        do {
          state.holdID = try engine.start(
            source: .trigger, label: rule.name, displayAwake: rule.displayAwake,
            lowPowerOverride: rule.lowPowerOverride, now: now
          ).id
        } catch {
          statuses[rule.id] = error.localizedDescription
          continue
        }
      }
      statuses[rule.id] = String(localized: "Keeping awake")
    }
  }
}
