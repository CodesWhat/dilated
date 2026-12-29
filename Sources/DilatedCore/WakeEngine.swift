import Foundation

public enum HoldSource: String, Codable, Sendable {
  case manual, cli, lease, runner, url, trigger, shortcut, appleScript
}
public struct Hold: Codable, Equatable, Identifiable, Sendable {
  public var id: UUID
  public var source: HoldSource
  public var label: String
  public var createdAt: Date
  public var expiry: Date?
  public var displayAwake: Bool
  public var lowPowerOverride: Bool
  public var batteryOverride: Bool?
  public var closedLid: Bool?
  /// Set on holds the app starts itself ("At launch", "After wake"). Absent in older snapshots,
  /// which decode as a user's hold. Keeps `startOrRefresh` from merging a user's CLI hold that
  /// happens to share the label.
  public var automatic: Bool? = nil
  /// When a timer's length was last picked, if that was after `createdAt`. Absent in older
  /// snapshots, and older builds ignore it.
  public var timedFrom: Date? = nil

  /// Where the current length is measured from. Everything about when the hold started uses
  /// `createdAt`.
  public var lengthStart: Date { timedFrom ?? createdAt }
  /// The saved label of a timer a person starts from the menu or the Awake page.
  public static func timerLabel(timed: Bool) -> String { timed ? "Manual timer" : "Keep awake" }
  /// A timer from the menu or the Awake page, whose length a duration button can change.
  public var isTimer: Bool {
    source == .manual && [true, false].contains { label == Self.timerLabel(timed: $0) }
  }
}
public struct PowerState: Codable, Equatable, Sendable {
  public var onBattery: Bool
  public var batteryPercent: Int?
  public var lowPowerMode: Bool
  /// True when IOKit gave no providing power source, so `onBattery` is a default, not a reading.
  public var sourceUnavailable: Bool?
  public var thermal: ClosedLidThermal
  public init(
    onBattery: Bool = false, batteryPercent: Int? = nil, lowPowerMode: Bool = false,
    sourceUnavailable: Bool? = nil, thermal: ClosedLidThermal = .unknown
  ) {
    self.onBattery = onBattery
    self.batteryPercent = batteryPercent
    self.lowPowerMode = lowPowerMode
    self.sourceUnavailable = sourceUnavailable
    self.thermal = thermal
  }
}
/// A hold the user stopped, kept so a late renew can be told apart from a lost hold.
public struct ReleasedHold: Codable, Equatable, Sendable {
  public var id: UUID
  public var at: Date
  public init(id: UUID, at: Date) {
    self.id = id
    self.at = at
  }
}
public struct EngineSnapshot: Codable, Sendable {
  public var holds: [Hold]
  public var automationPaused: Bool
  /// Recently released holds (last 64, under a day old). Optional on the wire, so older files and
  /// readers that don't know the key keep working.
  public var released: [ReleasedHold]
  /// Lease holds that were live when the user quit, capped and aged like `released`. Optional on
  /// the wire too.
  public var quitHolds: [ReleasedHold]
  public init(
    holds: [Hold] = [], automationPaused: Bool = false, released: [ReleasedHold] = [],
    quitHolds: [ReleasedHold] = []
  ) {
    self.holds = holds
    self.automationPaused = automationPaused
    self.released = released
    self.quitHolds = quitHolds
  }
  private enum CodingKeys: String, CodingKey { case holds, automationPaused, released, quitHolds }
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    holds = try c.decode([Hold].self, forKey: .holds)
    automationPaused = try c.decode(Bool.self, forKey: .automationPaused)
    released = try c.decodeIfPresent([ReleasedHold].self, forKey: .released) ?? []
    quitHolds = try c.decodeIfPresent([ReleasedHold].self, forKey: .quitHolds) ?? []
  }
  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(holds, forKey: .holds)
    try c.encode(automationPaused, forKey: .automationPaused)
    if !released.isEmpty { try c.encode(released, forKey: .released) }
    if !quitHolds.isEmpty { try c.encode(quitHolds, forKey: .quitHolds) }
  }
}
public enum WakeError: String, Error, Codable, Sendable, LocalizedError {
  case automationPaused, holdNotFound, notRenewable, lowPowerMode, lowBattery, invalidDuration,
    notTimed, tooHot
  public var errorDescription: String? {
    switch self {
    case .automationPaused:
      String(localized: "Automation is paused. Choose Resume automation in Dilated.")
    case .holdNotFound: String(localized: "That hold has ended or doesn't exist.")
    case .notRenewable: String(localized: "Only agent and command holds can be renewed.")
    case .lowPowerMode:
      String(
        localized:
          "Low Power Mode is on, so Dilated can't start or extend that. You can change this in Battery and safety."
      )
    case .lowBattery:
      String(localized: "The battery is below your limit, so Dilated can't start or extend that.")
    case .invalidDuration:
      String(localized: "That duration isn't valid. Use a value such as 90m or 2h.")
    case .notTimed: String(localized: "An indefinite hold can't be extended.")
    case .tooHot:
      String(
        localized:
          "Your Mac is too hot, so Dilated can't start or extend that. The heat limit is in Battery and safety."
      )
    }
  }
}
public struct DesiredState: Equatable, Sendable {
  public var systemAwake = false
  public var displayAwake = false
  public var closedLid = false
}
public struct UserReturnRestoration: Equatable, Sendable {
  public var holds: [Hold]
  public var wasPaused: Bool
}
public struct WakeEngine: Sendable {
  public private(set) var holds: [Hold] = []
  private var historyEvents: [HoldHistoryEvent] = []
  /// Recently released holds, newest last. Carried in the snapshot so an app restart still reads a
  /// released hold as released, not lost. Capped by count and age.
  private var releasedHolds: [ReleasedHold] = []
  /// Holds this engine ended for any reason but running out, safety stops included, so a late renew
  /// isn't taken for a lapse. Not saved, unlike `quitHolds`.
  private var stoppedHolds: [ReleasedHold] = []
  /// Saved, so after a relaunch a renew still reads a hold the user quit on as stopped. A crash or a
  /// forced kill records none.
  private var quitHolds: [ReleasedHold] = []
  static let releasedLimit = 64
  /// Far more than are stopped between two events of one agent run, which would read as a lapse.
  static let stoppedLimit = 1024
  public static let releasedMaxAge: TimeInterval = 24 * 3600
  public private(set) var automationPaused = false
  /// The armed "When holds finish" action, or nil when none is.
  public private(set) var leavingAction: LeavingAction?
  public var leavingPending: Bool { leavingAction != nil }
  private var leavingIdleSince: TimeInterval?
  public private(set) var userReturnRestoration: UserReturnRestoration?
  public private(set) var attention: String?
  public private(set) var power = PowerState()
  public var batteryFloor: Int?
  public var batteryFloorIgnoresAC: Bool
  /// Ends every hold at serious thermal pressure. No hold can override it.
  public var heatStop: Bool
  public var desiredState: DesiredState {
    DesiredState(
      systemAwake: !holds.isEmpty, displayAwake: holds.contains { $0.displayAwake },
      closedLid: holds.contains { $0.closedLid == true })
  }
  public var snapshot: EngineSnapshot {
    EngineSnapshot(
      holds: holds, automationPaused: automationPaused,
      released: releasedHolds, quitHolds: quitHolds)
  }
  private static func prunedReleased(
    _ list: [ReleasedHold], now: Date, limit: Int = releasedLimit
  ) -> [ReleasedHold] {
    Array(list.filter { now.timeIntervalSince($0.at) < releasedMaxAge }.suffix(limit))
  }

  public init(
    snapshot: EngineSnapshot = EngineSnapshot(), now: Date = Date(),
    power: PowerState = PowerState(), batteryFloor: Int? = nil, batteryFloorIgnoresAC: Bool = true,
    heatStop: Bool = false
  ) {
    self.heatStop = heatStop
    self.batteryFloor = batteryFloor
    self.batteryFloorIgnoresAC = batteryFloorIgnoresAC
    self.power = power
    automationPaused = snapshot.automationPaused
    releasedHolds = Self.prunedReleased(snapshot.released, now: now)
    quitHolds = Self.prunedReleased(snapshot.quitHolds, now: now)
    holds = snapshot.holds.filter {
      guard let expiry = $0.expiry, expiry > now else { return false }
      return $0.source != .lease && $0.source != .runner && $0.source != .trigger
        && (!automationPaused || $0.source == .manual)
    }.map {
      var hold = $0
      hold.closedLid = nil
      return hold
    }
    for hold in holds { recordHistory(hold: hold, at: now) }
    updatePower(power, now: now)
  }

  @discardableResult public mutating func start(
    source: HoldSource, label: String, duration: TimeInterval? = nil,
    displayAwake: Bool = false, lowPowerOverride: Bool = false, batteryOverride: Bool = false,
    closedLid: Bool = false, automatic: Bool = false, now: Date = Date()
  ) throws -> Hold {
    tick(now: now)
    if automationPaused && source != .manual { throw WakeError.automationPaused }
    if let duration { try Self.validate(duration) }
    if (source == .lease || source == .runner) && duration == nil {
      throw WakeError.invalidDuration
    }
    try checkSafety(lowPowerOverride: lowPowerOverride, batteryOverride: batteryOverride)
    let hold = Hold(
      id: UUID(), source: source, label: String(label.prefix(200)), createdAt: now,
      expiry: duration.map { now.addingTimeInterval($0) }, displayAwake: displayAwake,
      lowPowerOverride: lowPowerOverride, batteryOverride: batteryOverride ? true : nil,
      closedLid: closedLid ? true : nil, automatic: automatic ? true : nil)
    holds.append(hold)
    cancelLeaving()
    recordHistory(hold: hold, at: now)
    attention = nil
    return hold
  }

  /// Starts a hold, or refreshes the active one with the same source and label. A repeat of a
  /// self-starting trigger (the same wake or launch setting firing again) must not stack a second
  /// hold. An indefinite hold stays as it is, and a timed one restarts its deadline, so history
  /// keeps the single record from the first start.
  @discardableResult public mutating func startOrRefresh(
    source: HoldSource, label: String, duration: TimeInterval? = nil,
    displayAwake: Bool = false, lowPowerOverride: Bool = false, automatic: Bool = false,
    now: Date = Date()
  ) throws -> Hold {
    tick(now: now)
    let label = String(label.prefix(200))
    if (source == .lease || source == .runner) && duration == nil {
      throw WakeError.invalidDuration
    }
    guard
      let index = holds.firstIndex(where: {
        $0.source == source && $0.label == label && ($0.automatic == true) == automatic
      })
    else {
      return try start(
        source: source, label: label, duration: duration, displayAwake: displayAwake,
        lowPowerOverride: lowPowerOverride, automatic: automatic, now: now)
    }
    if automationPaused && source != .manual { throw WakeError.automationPaused }
    if let duration { try Self.validate(duration) }
    try checkSafety(lowPowerOverride: lowPowerOverride)
    holds[index].expiry = duration.map { now.addingTimeInterval($0) }
    if duration != nil { holds[index].timedFrom = now }
    holds[index].displayAwake = displayAwake
    holds[index].lowPowerOverride = lowPowerOverride
    let kept = holds[index]
    // A restore from an older build can carry several copies of the same automatic hold.
    for extra in holds
    where extra.id != kept.id && extra.source == source && extra.label == label
      && (extra.automatic == true) == automatic
    {
      stop(id: extra.id, reason: .reconfigured, now: now)
    }
    cancelLeaving()
    attention = nil
    return kept
  }

  public mutating func takeHistoryEvents() -> [HoldHistoryEvent] {
    let events = historyEvents
    historyEvents.removeAll(keepingCapacity: true)
    return events
  }
  private mutating func recordHistory(
    hold: Hold, at: Date, reason: HoldEndReason? = nil, kind: HoldEventKind? = nil
  ) {
    historyEvents.append(.init(hold: hold, at: at, endReason: reason, kind: kind))
    if historyEvents.count > 1024 { historyEvents.removeFirst(historyEvents.count - 1024) }
  }
  public mutating func stop(id: UUID, reason: HoldEndReason = .stopped, now: Date = Date()) {
    // A hold suspended for a user switch is still the user's to release: remember the release so
    // a runner that refreshes after the user returns doesn't register a new hold.
    let suspended = userReturnRestoration?.holds.contains { $0.id == id } == true
    userReturnRestoration?.holds.removeAll { $0.id == id }
    let hold = holds.first(where: { $0.id == id })
    guard hold != nil || suspended else { return }
    recordStopped(ids: [id], at: now)
    if reason == .stopped { recordReleased(ids: [id], at: now) }
    guard let hold else { return }
    recordHistory(hold: hold, at: now, reason: reason)
    holds.removeAll { $0.id == id }
  }
  private mutating func recordReleased(ids: [UUID], at now: Date) {
    for id in ids {
      releasedHolds.removeAll { $0.id == id }
      releasedHolds.append(ReleasedHold(id: id, at: now))
    }
    releasedHolds = Self.prunedReleased(releasedHolds, now: now)
  }
  private mutating func recordStopped(ids: [UUID], at now: Date) {
    let added = ids.map { ReleasedHold(id: $0, at: now) }
    stoppedHolds = Self.prunedReleased(stoppedHolds + added, now: now, limit: Self.stoppedLimit)
  }
  /// True when this engine ended the hold itself, for any reason but expiry, or the user quit on it.
  public func wasStopped(id: UUID) -> Bool {
    stoppedHolds.contains { $0.id == id } || quitHolds.contains { $0.id == id }
  }
  /// True while a user switch keeps the hold aside to bring back when the user returns.
  /// Past its own end it can't come back, so it no longer counts.
  public func isSetAside(id: UUID, now: Date = Date()) -> Bool {
    userReturnRestoration?.holds.contains {
      $0.id == id && ($0.expiry.map { $0 > now } ?? true)
    } == true
  }
  /// True when this engine ended the hold because the user stopped it (not expiry or a restart).
  public func wasReleased(id: UUID, now: Date = Date()) -> Bool {
    releasedHolds.contains { $0.id == id && now.timeIntervalSince($0.at) < Self.releasedMaxAge }
  }
  public func releasableHold(id: UUID) -> Bool {
    holds.contains { $0.id == id } || userReturnRestoration?.holds.contains { $0.id == id } == true
  }
  public func releasableHolds(label: String) -> [Hold] {
    var seen = Set<UUID>()
    return (holds + (userReturnRestoration?.holds ?? [])).filter {
      $0.label == label && $0.source != .manual && seen.insert($0.id).inserted
    }
  }
  public mutating func stopAll(reason: HoldEndReason = .stopped, now: Date = Date()) {
    cancelLeaving()
    recordStopped(
      ids: holds.map(\.id) + (userReturnRestoration?.holds.map(\.id) ?? []), at: now)
    // Only a user stop is a release. Automatic reasons such as a user switch stay unrecorded.
    if reason == .stopped {
      recordReleased(ids: holds.map(\.id) + (userReturnRestoration?.holds.map(\.id) ?? []), at: now)
    }
    for hold in holds { recordHistory(hold: hold, at: now, reason: reason) }
    holds.removeAll()
    automationPaused = true
    attention = nil
    userReturnRestoration = nil
  }
  public mutating func suspendForUserSwitch(
    capture: Bool, excluding: Set<UUID> = [], now: Date = Date()
  ) {
    let existing = userReturnRestoration
    var record: UserReturnRestoration?
    if capture {
      let captured = holds.filter { $0.source != .trigger && !excluding.contains($0.id) }
      if let existing {
        let known = Set(existing.holds.map(\.id))
        let merged = existing.holds + captured.filter { !known.contains($0.id) }
        record = UserReturnRestoration(holds: merged, wasPaused: existing.wasPaused)
      } else {
        record =
          captured.isEmpty && automationPaused
          ? nil : UserReturnRestoration(holds: captured, wasPaused: automationPaused)
      }
    }
    stopAll(reason: .userSwitch, now: now)
    userReturnRestoration = record
  }
  public mutating func resumeAfterUserReturn(now: Date = Date()) -> UserReturnRestoration? {
    guard let record = userReturnRestoration else { return nil }
    userReturnRestoration = nil
    if !record.wasPaused { resumeAutomation() }
    restore(holds: record.holds, now: now)
    return record
  }
  public mutating func discardUserReturnRestoration() { userReturnRestoration = nil }
  public mutating func resumeAutomation() {
    automationPaused = false
    attention = nil
    userReturnRestoration = nil
  }
  public mutating func restore(holds restored: [Hold], now: Date = Date()) {
    tick(now: now)
    var didRestore = false
    let activeScripts = holds.filter { $0.source == .appleScript }
    for var hold in restored where hold.source != .trigger {
      if let expiry = hold.expiry, expiry <= now {
        // It ran out while it was set aside, which isn't the same as being stopped.
        stoppedHolds.removeAll { $0.id == hold.id }
        continue
      }
      if holds.contains(where: { $0.id == hold.id }) { continue }
      if hold.source == .appleScript,
        activeScripts.contains(where: { $0.label == hold.label && Self.covers($0, hold) })
      {
        continue
      }
      hold.closedLid = nil
      holds.append(hold)
      stoppedHolds.removeAll { $0.id == hold.id }
      recordHistory(hold: hold, at: now)
      didRestore = true
    }
    if didRestore {
      cancelLeaving()
      attention = nil
    }
    updatePower(power, now: now)
  }
  private static func covers(_ active: Hold, _ restored: Hold) -> Bool {
    let expiryCovered: Bool
    if let activeExpiry = active.expiry {
      expiryCovered = restored.expiry.map { activeExpiry >= $0 } ?? false
    } else {
      expiryCovered = true
    }
    return expiryCovered
      && (active.displayAwake || !restored.displayAwake)
      && (active.lowPowerOverride || !restored.lowPowerOverride)
      && (active.batteryOverride == true || restored.batteryOverride != true)
  }
  public mutating func quit(reason: HoldEndReason = .quit, now: Date = Date()) {
    cancelLeaving()
    // An update's relaunch isn't the user ending anything.
    if reason == .quit {
      let live = (holds + (userReturnRestoration?.holds ?? [])).filter {
        $0.source == .lease && ($0.expiry.map { $0 > now } ?? false)
      }
      quitHolds = Self.prunedReleased(
        quitHolds + live.map { ReleasedHold(id: $0.id, at: now) }, now: now)
    }
    for hold in holds { recordHistory(hold: hold, at: now, reason: reason) }
    holds.removeAll()
    userReturnRestoration = nil
  }
  public mutating func leaveWhenIdle(_ action: LeavingAction = .sleep) {
    leavingAction = action
    leavingIdleSince = nil
  }
  public mutating func cancelLeaving() {
    leavingAction = nil
    leavingIdleSince = nil
  }
  /// The 5s grace is measured on `uptime` (a monotonic clock) so a wall-clock change can't shorten or lengthen it.
  public mutating func leavingSleepReady(
    uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> Bool {
    guard leavingPending else { return false }
    guard holds.isEmpty else {
      leavingIdleSince = nil
      return false
    }
    guard let leavingIdleSince else {
      self.leavingIdleSince = uptime
      return false
    }
    return uptime - leavingIdleSince >= 5
  }
  /// Hands over the armed action once its grace has passed, and disarms it.
  public mutating func takeLeavingRequest(
    uptime: TimeInterval = ProcessInfo.processInfo.systemUptime
  ) -> LeavingAction? {
    guard leavingSleepReady(uptime: uptime), let action = leavingAction else { return nil }
    cancelLeaving()
    return action
  }
  public mutating func tick(now: Date = Date()) {
    for hold in holds where hold.expiry.map({ $0 <= now }) == true {
      recordHistory(hold: hold, at: hold.expiry!, reason: .expired)
    }
    holds.removeAll { $0.expiry.map { $0 <= now } ?? false }
  }
  @discardableResult
  public mutating func updatePower(_ power: PowerState, now: Date = Date()) -> Set<UUID> {
    self.power = power
    tick(now: now)
    let before = holds.count
    let lowBattery = batteryBlocked
    let tooHot = heatBlocked
    for hold in holds {
      if tooHot {
        recordHistory(hold: hold, at: now, reason: .tooHot)
      } else if lowBattery && hold.batteryOverride != true {
        recordHistory(hold: hold, at: now, reason: .lowBattery)
      } else if power.lowPowerMode && !hold.lowPowerOverride {
        recordHistory(hold: hold, at: now, reason: .lowPowerMode)
      }
    }
    let unsafe = Set(
      holds.filter { hold in
        tooHot || (power.lowPowerMode && !hold.lowPowerOverride)
          || (lowBattery && hold.batteryOverride != true)
      }.map(\.id))
    recordStopped(ids: Array(unsafe), at: now)
    holds.removeAll { unsafe.contains($0.id) }
    if holds.count != before {
      attention =
        tooHot
        ? String(
          localized: "Stopped: your Mac is too hot. The heat limit is in Battery and safety.")
        : batteryBlocked
          ? String(localized: "Stopped: battery \(String(power.batteryPercent ?? 0))%.")
          : String(localized: "Stopped: Low Power Mode is on.")
    }
    return unsafe
  }
  public mutating func renew(id: UUID, duration: TimeInterval, now: Date = Date()) throws {
    tick(now: now)
    // A set-aside hold that ran out is a lapse, not one the switch or its pause ended.
    if !isSetAside(id: id, now: now),
      userReturnRestoration?.holds.contains(where: { $0.id == id }) == true
    {
      stoppedHolds.removeAll { $0.id == id }
      throw WakeError.holdNotFound
    }
    if automationPaused {
      keepSetAside(id: id, duration: duration, now: now)
      throw WakeError.automationPaused
    }
    try Self.validate(duration)
    guard let index = holds.firstIndex(where: { $0.id == id }) else { throw WakeError.holdNotFound }
    guard holds[index].source == .lease || holds[index].source == .runner else {
      throw WakeError.notRenewable
    }
    try checkSafety(
      lowPowerOverride: holds[index].lowPowerOverride,
      batteryOverride: holds[index].batteryOverride == true)
    holds[index].expiry = now.addingTimeInterval(duration)
  }
  /// A lease set aside for the user's return doesn't lapse while its owner still renews it. It holds
  /// nothing awake meanwhile. It's moved only once half of `duration` is used, since it's asked
  /// every few seconds, and so it's never shortened.
  private mutating func keepSetAside(id: UUID, duration: TimeInterval, now: Date) {
    guard (try? Self.validate(duration)) != nil,
      let index = userReturnRestoration?.holds.firstIndex(where: { $0.id == id }),
      let hold = userReturnRestoration?.holds[index],
      hold.source == .lease || hold.source == .runner,
      let expiry = hold.expiry, expiry > now, expiry.timeIntervalSince(now) < duration / 2
    else { return }
    userReturnRestoration?.holds[index].expiry = now.addingTimeInterval(duration)
  }
  public mutating func extend(id: UUID, by duration: TimeInterval, now: Date = Date()) throws {
    tick(now: now)
    try Self.validate(duration)
    guard let index = holds.firstIndex(where: { $0.id == id }) else { throw WakeError.holdNotFound }
    guard let expiry = holds[index].expiry else { throw WakeError.notTimed }
    holds[index].expiry = expiry.addingTimeInterval(duration)
    recordHistory(hold: holds[index], at: now, kind: .extended)
  }
  /// Sets a timer's length from now, or leaves it open-ended. It stays the same hold, with its start
  /// time, display and closed-lid choices. The `replacing` holds stop with it. A new end later than
  /// every one of theirs and its own (open-ended is the latest) is a fresh choice: it's checked like
  /// `start` and takes the passed overrides, and a refusal changes nothing. Anything else is never
  /// refused. While a limit is blocking it keeps that override if any of those holds had it, and
  /// otherwise the override is set as for a shorter pick.
  public mutating func setDuration(
    id: UUID, to duration: TimeInterval?, replacing: Set<UUID> = [],
    lowPowerOverride: Bool = false, batteryOverride: Bool = false, now: Date = Date()
  ) throws {
    tick(now: now)
    if let duration { try Self.validate(duration) }
    guard let index = holds.firstIndex(where: { $0.id == id && $0.isTimer }) else {
      throw WakeError.holdNotFound
    }
    let replaced = holds.filter { $0.id != id && replacing.contains($0.id) }
    let group = [holds[index]] + replaced
    let expiry = duration.map { now.addingTimeInterval($0) }
    let longer = group.allSatisfy { old in
      old.expiry.map { end in expiry.map { $0 > end } ?? true } ?? false
    }
    if longer {
      try checkSafety(lowPowerOverride: lowPowerOverride, batteryOverride: batteryOverride)
      holds[index].lowPowerOverride = lowPowerOverride
      holds[index].batteryOverride = batteryOverride ? true : nil
    } else {
      holds[index].lowPowerOverride =
        power.lowPowerMode ? group.contains { $0.lowPowerOverride } : lowPowerOverride
      holds[index].batteryOverride =
        batteryBlocked && group.contains { $0.batteryOverride == true } ? true : nil
    }
    holds[index].expiry = expiry
    holds[index].timedFrom = now
    holds[index].label = Hold.timerLabel(timed: duration != nil)
    attention = nil
    recordHistory(hold: holds[index], at: now, kind: longer ? .extended : .retimed)
    for hold in replaced { stop(id: hold.id, now: now) }
  }
  public mutating func setDisplayAwake(id: UUID, enabled: Bool) {
    guard let index = holds.firstIndex(where: { $0.id == id }) else { return }
    holds[index].displayAwake = enabled
  }
  public mutating func setClosedLid(id: UUID, enabled: Bool) {
    guard let index = holds.firstIndex(where: { $0.id == id }) else { return }
    holds[index].closedLid = enabled ? true : nil
  }
  public mutating func clearClosedLidRequests() {
    for index in holds.indices { holds[index].closedLid = nil }
  }
  /// True while a power or heat limit would stop a hold that has no battery override.
  public func limitStops(lowPowerOverride: Bool) -> Bool {
    (try? checkSafety(lowPowerOverride: lowPowerOverride)) == nil
  }
  /// The limit that stops this hold now, or nil when none does.
  public func limit(stopping hold: Hold) -> WakeError? {
    do {
      try checkSafety(
        lowPowerOverride: hold.lowPowerOverride, batteryOverride: hold.batteryOverride == true)
      return nil
    } catch {
      return error as? WakeError
    }
  }
  private var batteryBlocked: Bool {
    guard power.onBattery || !batteryFloorIgnoresAC,
      let percent = power.batteryPercent, let floor = batteryFloor
    else {
      return false
    }
    return percent < floor
  }
  private var heatBlocked: Bool {
    heatStop && (power.thermal == .serious || power.thermal == .critical)
  }
  private func checkSafety(lowPowerOverride: Bool, batteryOverride: Bool = false) throws {
    // First, so a hot Mac never offers the battery override.
    if heatBlocked { throw WakeError.tooHot }
    if batteryBlocked && !batteryOverride { throw WakeError.lowBattery }
    if power.lowPowerMode && !lowPowerOverride { throw WakeError.lowPowerMode }
  }
  private static func validate(_ duration: TimeInterval) throws {
    guard duration.isFinite && duration > 0 && duration <= 315_576_000 else {
      throw WakeError.invalidDuration
    }
  }
}
