import Foundation

public enum HoldEndReason: String, Codable, CaseIterable, Sendable {
  case stopped, expired, lowBattery, lowPowerMode, tooHot, conditionEnded, reconfigured
  case sleep, userSwitch, screenLocked, onBattery, quit, update, packageRemoval, helperFailure,
    interrupted,
    recordingDisabled
  /// Stands for a saved reason this build doesn't know. Nothing ends a hold with it.
  case unrecognized

  public var title: String {
    switch self {
    case .stopped: String(localized: "Stopped")
    case .expired: String(localized: "Timer ended")
    case .lowBattery: String(localized: "Battery limit")
    case .lowPowerMode: String(localized: "Low Power Mode")
    case .tooHot: String(localized: "Mac too hot")
    case .conditionEnded: String(localized: "Conditions ended")
    case .reconfigured: String(localized: "Trigger changed or paused")
    case .sleep: String(localized: "Mac went to sleep")
    case .userSwitch: String(localized: "Switched users")
    case .screenLocked: String(localized: "Screen locked")
    case .onBattery: String(localized: "Switched to battery")
    case .quit: String(localized: "Quit")
    case .update: String(localized: "App update")
    case .packageRemoval: String(localized: "Prepared for removal")
    case .helperFailure: String(localized: "Closed-lid start failed")
    case .interrupted: String(localized: "Interrupted at the last save")
    case .recordingDisabled: String(localized: "History recording turned off")
    case .unrecognized: String(localized: "Ended")
    }
  }
}

/// `retimed` is a timer set to end no later than every timer the change replaces. `extended` is one
/// that now lasts longer.
public enum HoldEventKind: Sendable { case started, extended, retimed, ended }

public struct HoldHistoryEvent: Sendable {
  public let kind: HoldEventKind
  public let hold: Hold
  public let at: Date
  public let endReason: HoldEndReason?
  public init(
    hold: Hold, at: Date, endReason: HoldEndReason? = nil, kind: HoldEventKind? = nil
  ) {
    self.kind = kind ?? (endReason == nil ? .started : .ended)
    self.hold = hold
    self.at = at
    self.endReason = endReason
  }
}

public struct SessionRecord: Codable, Equatable, Identifiable, Sendable {
  public let id: UUID
  public let holdID: UUID
  public let source: HoldSource
  public var label: String
  public var startedAt: Date
  public var lastObservedAt: Date
  public var endedAt: Date?
  /// The reason as saved, so one from a newer build survives a load and save.
  private var savedEndReason: String?
  public var endReason: HoldEndReason? {
    savedEndReason.map { HoldEndReason(rawValue: $0) ?? .unrecognized }
  }
  private enum CodingKeys: String, CodingKey {
    case id, holdID, source, label, startedAt, lastObservedAt, endedAt
    case savedEndReason = "endReason"
  }
  public var duration: TimeInterval {
    max(0, (endedAt ?? lastObservedAt).timeIntervalSince(startedAt))
  }

  init(hold: Hold, at: Date) {
    id = UUID()
    holdID = hold.id
    source = hold.source
    label = hold.label
    startedAt = at
    lastObservedAt = at
  }
  mutating func finish(at: Date, reason: HoldEndReason) {
    let end = max(startedAt, at)
    endedAt = end
    lastObservedAt = end
    savedEndReason = reason.rawValue
  }
  var valid: Bool {
    label.count <= 200 && startedAt.timeIntervalSince1970.isFinite
      && lastObservedAt.timeIntervalSince1970.isFinite && lastObservedAt >= startedAt
      && (endedAt == nil) == (endReason == nil)
      && (endedAt.map { $0.timeIntervalSince1970.isFinite && $0 >= startedAt } ?? true)
  }
}

public struct HistoryStatistics: Sendable {
  public let awakeSeconds: TimeInterval
  public let reasons: Int
  public let completed: Int
}

public struct PowerHistoryRecord: Codable, Equatable, Identifiable, Sendable {
  public enum Kind: String, Codable, Sendable { case sleep, wake }

  public let id: UUID
  public let kind: Kind
  public let at: Date
  public private(set) var cause: String?
  public let assertionTypes: [String]
  public let holdLabels: [String]

  public init(
    kind: Kind, at: Date, cause: String?, assertionTypes: Set<String>, holdLabels: [String] = []
  ) {
    id = UUID()
    self.kind = kind
    self.at = at
    self.cause = cause.flatMap(Self.cleanText)
    self.assertionTypes = assertionTypes.sorted()
    self.holdLabels = Array(holdLabels.lazy.compactMap(Self.cleanText).prefix(12))
  }

  private static func cleanText(_ text: String) -> String? {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return nil }
    return String(decoding: trimmed.utf8.prefix(638), as: UTF8.self)
  }

  mutating func updateCause(_ cause: String) -> Bool {
    guard let cleanCause = Self.cleanText(cause), self.cause != cleanCause else { return false }
    self.cause = cleanCause
    return true
  }

  var valid: Bool {
    at.timeIntervalSince1970.isFinite
      && (cause.map { !$0.isEmpty && $0.utf8.count <= 640 } ?? true)
      && assertionTypes.count <= 16
      && assertionTypes.allSatisfy { !$0.isEmpty && $0.utf8.count <= 80 }
      && Set(assertionTypes).count == assertionTypes.count
      && holdLabels.count <= 12
      && holdLabels.allSatisfy { !$0.isEmpty && $0.utf8.count <= 640 }
  }
}

public struct SessionHistory: Sendable {
  public private(set) var records: [SessionRecord] = []
  public private(set) var powerEvents: [PowerHistoryRecord] = []
  public private(set) var powerIssue: String?
  private var running: [UUID: SessionRecord] = [:]
  public var active: [SessionRecord] { running.values.sorted { $0.startedAt < $1.startedAt } }
  public init() {}

  public mutating func recordPowerEvent(_ event: PowerHistoryRecord) {
    guard powerIssue == nil, event.valid, !powerEvents.contains(where: { $0.id == event.id })
    else { return }
    powerEvents.append(event)
    if powerEvents.count > 2000 { powerEvents.removeFirst() }
  }

  @discardableResult public mutating func setSleepCause(at: Date, cause: String) -> Bool {
    guard powerIssue == nil,
      let index = powerEvents.lastIndex(where: { $0.kind == .sleep && $0.at == at })
    else {
      return false
    }
    return powerEvents[index].updateCause(cause)
  }

  public mutating func receive(_ events: [HoldHistoryEvent], now: Date) {
    for event in events {
      if let reason = event.endReason {
        guard var record = running.removeValue(forKey: event.hold.id) else { continue }
        record.label = event.hold.label
        record.finish(at: event.at, reason: reason)
        records.append(record)
      } else if running[event.hold.id] != nil {
        // A timer changed to or from open-ended is renamed but stays one session.
        running[event.hold.id]?.label = event.hold.label
      } else if running.count < 1024 {
        running[event.hold.id] = SessionRecord(hold: event.hold, at: event.at)
      }
    }
    checkpoint(at: now)
    retain(since: now.addingTimeInterval(-90 * 86400), maximumRecords: 2000)
  }
  public mutating func checkpoint(at now: Date) {
    for id in running.keys {
      guard var record = running[id] else { continue }
      record.lastObservedAt = max(record.startedAt, now)
      running[id] = record
    }
  }
  public mutating func finishActive(at now: Date, reason: HoldEndReason) {
    for var record in running.values {
      record.finish(at: now, reason: reason)
      records.append(record)
    }
    running.removeAll()
  }
  public mutating func clear(at now: Date) {
    records.removeAll()
    powerEvents.removeAll()
    for id in running.keys {
      running[id]?.startedAt = now
      running[id]?.lastObservedAt = now
    }
  }
  public func statistics(now: Date) -> HistoryStatistics {
    let intervals = (records + active).map { record in
      (record.startedAt, max(record.startedAt, record.endedAt ?? now))
    }.sorted { $0.0 < $1.0 }
    var end = Date.distantPast
    var total: TimeInterval = 0
    for (start, stop) in intervals where stop > end {
      total += stop.timeIntervalSince(max(start, end))
      end = stop
    }
    return HistoryStatistics(
      awakeSeconds: total, reasons: records.count + running.count, completed: records.count)
  }
  mutating func retain(since cutoff: Date, maximumRecords: Int) {
    records = Array(
      records.filter { ($0.endedAt ?? $0.lastObservedAt) >= cutoff }
        .sorted { ($0.endedAt ?? $0.lastObservedAt) < ($1.endedAt ?? $1.lastObservedAt) }
        .suffix(maximumRecords))
    powerEvents = Array(
      powerEvents.filter { $0.at >= cutoff }.sorted { $0.at < $1.at }.suffix(maximumRecords))
  }
  mutating func dropOldest(_ count: Int) { records.removeFirst(min(count, records.count)) }
  mutating func dropOldestPowerEvents(_ count: Int) {
    powerEvents.removeFirst(min(count, powerEvents.count))
  }

  mutating func loadPowerEvents(_ events: [PowerHistoryRecord]) throws {
    guard events.allSatisfy(\.valid), Set(events.map(\.id)).count == events.count else {
      throw HistoryError(String(localized: "Saved sleep and wake history contains invalid events."))
    }
    powerEvents = events
  }

  mutating func markPowerUnreadable(_ error: any Error) {
    powerIssue = String(
      localized: "Couldn't load sleep and wake history: \(error.localizedDescription)")
  }

  mutating func resetPowerHistory() {
    powerEvents.removeAll()
    powerIssue = nil
  }

  static func recovering(records: [SessionRecord], active: [SessionRecord]) -> Self {
    var result = Self()
    result.records = records
    let finished = Set(records.map(\.id))
    // A crash can leave two unfinished entries with one ID. Keep the most recently observed one.
    var latest: [UUID: SessionRecord] = [:]
    var order: [UUID] = []
    for record in active where !finished.contains(record.id) {
      guard let existing = latest[record.id] else {
        latest[record.id] = record
        order.append(record.id)
        continue
      }
      if (record.lastObservedAt, record.startedAt) > (existing.lastObservedAt, existing.startedAt) {
        latest[record.id] = record
      }
    }
    for id in order {
      guard var record = latest[id] else { continue }
      record.finish(at: record.lastObservedAt, reason: .interrupted)
      result.records.append(record)
    }
    return result
  }
}

public struct HistoryStore: Sendable {
  public let directory: URL
  public let maximumRecords: Int
  public let maximumBytes: Int
  public init(directory: URL, maximumRecords: Int = 2000, maximumBytes: Int = 2 * 1024 * 1024) {
    self.directory = directory
    self.maximumRecords = max(1, maximumRecords)
    self.maximumBytes = max(1024, maximumBytes)
  }
  private var completedFile: URL { directory.appendingPathComponent("history.jsonl") }
  private var activeFile: URL { directory.appendingPathComponent("history-active.json") }
  private var powerFile: URL { directory.appendingPathComponent("history-power.jsonl") }

  public func load(now: Date = Date(), retentionDays: Int = 30) throws -> SessionHistory {
    let decoder = JSONDecoder()
    let records = try readRecords(SessionRecord.self, from: completedFile)
    let active =
      try read(activeFile, limit: 1024 * 1024).map {
        try decoder.decode([SessionRecord].self, from: $0)
      } ?? []
    guard records.allSatisfy({ $0.valid && $0.endedAt != nil }), active.count <= 1024,
      active.allSatisfy({ $0.valid && $0.endedAt == nil }),
      Set(records.map(\.id)).count == records.count
    else { throw HistoryError(String(localized: "Saved history contains invalid records.")) }
    var history = SessionHistory.recovering(records: records, active: active)
    do {
      try history.loadPowerEvents(readRecords(PowerHistoryRecord.self, from: powerFile))
    } catch {
      history.markPowerUnreadable(error)
    }
    history.retain(
      since: now.addingTimeInterval(-Double(min(90, max(1, retentionDays))) * 86400),
      maximumRecords: maximumRecords)
    return history
  }
  @discardableResult public func save(
    _ history: SessionHistory, now: Date = Date(), retentionDays: Int = 30,
    includingRecords: Bool = true
  ) throws -> SessionHistory {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    var history = history
    history.retain(
      since: now.addingTimeInterval(-Double(min(90, max(1, retentionDays))) * 86400),
      maximumRecords: maximumRecords)
    if includingRecords {
      history.dropOldest(try writeRecords(history.records, to: completedFile))
    }
    try write(JSONEncoder().encode(history.active), to: activeFile)
    if includingRecords, history.powerIssue == nil {
      history.dropOldestPowerEvents(try writeRecords(history.powerEvents, to: powerFile))
    }
    return history
  }

  public func clearPowerHistory(_ history: inout SessionHistory) throws {
    try write(Data(), to: powerFile)
    history.resetPowerHistory()
  }

  public func export(_ history: SessionHistory, now: Date = Date()) throws -> Data {
    struct Export: Encodable {
      let schema = 1
      let scope = "App-managed awake reasons"
      let exportedAt: Date
      let completed: [SessionRecord]
      let active: [SessionRecord]
      let awakeSeconds: TimeInterval
      let powerEvents: [PowerHistoryRecord]
      let powerHistoryUnreadable: Bool?
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(
      Export(
        exportedAt: now, completed: history.records, active: history.active,
        awakeSeconds: history.statistics(now: now).awakeSeconds,
        powerEvents: history.powerEvents,
        powerHistoryUnreadable: history.powerIssue.map { _ in true }))
  }

  private func readRecords<T: Decodable>(_ type: T.Type, from file: URL) throws -> [T] {
    guard let data = try read(file, limit: maximumBytes) else { return [] }
    let decoder = JSONDecoder()
    return try data.split(separator: 10).map { try decoder.decode(type, from: Data($0)) }
  }

  private func writeRecords<T: Encodable>(_ records: [T], to file: URL) throws -> Int {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let lines = try records.map { try encoder.encode($0) }
    var size = lines.reduce(0) { $0 + $1.count + 1 }
    var removed = 0
    while size > maximumBytes, removed < lines.count {
      size -= lines[removed].count + 1
      removed += 1
    }
    var data = Data()
    data.reserveCapacity(size)
    for line in lines.dropFirst(removed) {
      data.append(line)
      data.append(10)
    }
    try write(data, to: file)
    return removed
  }

  /// Opens without blocking and checks the descriptor it opened, so a FIFO or device left at the
  /// path can't stall the launch and a swap between check and open can't slip through.
  private func read(_ file: URL, limit: Int) throws -> Data? {
    let descriptor = Darwin.open(file.path, O_RDONLY | O_NONBLOCK | O_CLOEXEC)
    if descriptor < 0 {
      if errno == ENOENT { return nil }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { Darwin.close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    guard info.st_mode & S_IFMT == S_IFREG else {
      throw HistoryError(String(localized: "Saved history isn't a regular file."))
    }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 64 * 1024)
    while data.count < limit + 1 {
      let count = Darwin.read(descriptor, &buffer, min(buffer.count, limit + 1 - data.count))
      if count > 0 {
        data.append(buffer, count: count)
      } else if count == 0 {
        break
      } else if errno != EINTR {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
    guard data.count <= limit else {
      throw HistoryError(String(localized: "Saved history exceeds its size limit."))
    }
    return data
  }
  private func write(_ data: Data, to file: URL) throws {
    try PrivateFile.write(data, to: file)
  }
}
public struct HistoryError: LocalizedError {
  public let message: String
  public init(_ message: String) { self.message = message }
  public var errorDescription: String? { message }
}
