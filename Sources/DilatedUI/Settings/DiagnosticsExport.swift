import DilatedCore
import Foundation
import OSLog

/// What "Export…" in Advanced writes: one JSON file a user can attach to an issue. Everything in
/// it goes through `DiagnosticsRedactor` first, so home folders shrink to `~` and agent holds
/// keep only the agent name.
struct DiagnosticsExport: Codable, Sendable {
  struct App: Codable, Equatable, Sendable {
    var version: String
    var build: String
    var channel: String
    var macOS: String
  }
  struct Trigger: Codable, Equatable, Sendable {
    var name: String
    var enabled: Bool
    var status: String?
    var closedLid: Bool
  }
  struct ClosedLid: Codable, Equatable, Sendable {
    var permission: String?
    var recovery: String?
    var desired: Bool
    var hasLease: Bool
    var restorationPending: Bool
    var helperPhase: String?
    var helperReady: Bool?
    var helperEnabled: Bool?
    var effectiveSleepDisabled: Bool?
    var storedSleepDisabled: Bool?
    var stopReason: String?
    var foreignSleepDisabled: Bool?
    var message: String?
    var liveRevertFailure: String?
  }
  struct LogLine: Codable, Equatable, Sendable {
    var date: Date
    var level: String
    var category: String
    var message: String
  }

  static let maximumHistory = 200
  static let maximumLogLines = 500

  var schemaVersion = 1
  var generatedAt: Date
  var app: App
  var snapshot: EngineSnapshot
  var attention: String?
  var settings: SettingsProfile
  /// Kept beside `settings` because the preferences file leaves it out.
  var heatStop: Bool
  var triggers: [Trigger]
  var closedLid: ClosedLid
  var history: [SessionRecord]
  var log: [LogLine]
  var logNote: String?

  func encoded() throws -> Data {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return try encoder.encode(self)
  }
  static func decode(_ data: Data) throws -> Self {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return try decoder.decode(Self.self, from: data)
  }
}

struct DiagnosticsRedactor: Sendable {
  var home: String
  init(home: String = NSHomeDirectory()) { self.home = home }

  private static let userFolder = try! NSRegularExpression(pattern: "/Users/[^/\\s\"']+")
  private static let quoted = try! NSRegularExpression(
    pattern: "[“„].*[”“]", options: .dotMatchesLineSeparators)
  private static let agentName = try! NSRegularExpression(pattern: "^Agent ([A-Za-z0-9._-]{1,40})")

  /// Shortens every home folder to `~`: this user's, plus any `/Users/<name>` that turns up in
  /// text another process wrote.
  func text(_ value: String) -> String {
    var result = value
    let trimmed = home.hasSuffix("/") ? String(home.dropLast()) : home
    if trimmed.count > 1 { result = result.replacingOccurrences(of: trimmed, with: "~") }
    let range = NSRange(result.startIndex..., in: result)
    return Self.userFolder.stringByReplacingMatches(in: result, range: range, withTemplate: "~")
  }

  /// Agent holds are labelled "Agent <name>", optionally followed by how the hook decided. Only
  /// the agent name leaves the machine. The app's own "Download: <file>" and "While <app> runs"
  /// holds lose the file or app name. Other labels, including trigger and command-line ones, were
  /// typed by the user, so they stay with their paths shortened.
  func holdLabel(_ label: String, source: HoldSource) -> String {
    if source == .manual {
      if label.hasPrefix("Download: ") { return "Download" }
      // The prefix alone, because a long app name gets " runs" cut off.
      if label.hasPrefix("While ") { return "While an app runs" }
    }
    guard source == .lease else { return text(label) }
    let range = NSRange(label.startIndex..., in: label)
    guard let match = Self.agentName.firstMatch(in: label, range: range),
      let name = Range(match.range(at: 1), in: label)
    else { return "Agent" }
    return "Agent \(label[name])"
  }

  /// macOS errors quote file names, so everything from the first opening quote to the last closing
  /// one goes. A name can hold quotes of its own, and dropping too much is the safe side.
  func attention(_ value: String) -> String {
    let result = text(value)
    let range = NSRange(result.startIndex..., in: result)
    return Self.quoted.stringByReplacingMatches(in: result, range: range, withTemplate: "“…”")
  }

  func snapshot(_ value: EngineSnapshot) -> EngineSnapshot {
    var copy = value
    copy.holds = copy.holds.map { hold in
      var hold = hold
      hold.label = holdLabel(hold.label, source: hold.source)
      return hold
    }
    return copy
  }
  func record(_ value: SessionRecord) -> SessionRecord {
    var copy = value
    copy.label = holdLabel(copy.label, source: copy.source)
    return copy
  }
}

typealias DiagnosticsLogEntry = (date: Date, level: String, category: String, message: String)

enum DiagnosticsLog {
  /// This process's own log lines from the app's subsystem. `OSLogStore` with the
  /// current-process scope needs no entitlement.
  static func currentProcess(limit: Int = DiagnosticsExport.maximumLogLines) throws
    -> [DiagnosticsLogEntry]
  {
    let store = try OSLogStore(scope: .currentProcessIdentifier)
    let entries = try store.getEntries(
      at: store.position(timeIntervalSinceLatestBoot: 0),
      matching: NSPredicate(format: "subsystem == %@", HelperIdentity.appID))
    return entries.compactMap { $0 as? OSLogEntryLog }.suffix(limit).map {
      ($0.date, level($0.level), $0.category, $0.composedMessage)
    }
  }
  private static func level(_ value: OSLogEntryLog.Level) -> String {
    switch value {
    case .debug: "debug"
    case .info: "info"
    case .notice: "notice"
    case .error: "error"
    case .fault: "fault"
    default: "undefined"
    }
  }
}

extension AppModel {
  /// Builds the export from what the model holds right now. `log` is injected so a test doesn't
  /// depend on the unified log.
  func diagnosticsExport(
    log: () throws -> [DiagnosticsLogEntry] = { try DiagnosticsLog.currentProcess() },
    redactor: DiagnosticsRedactor = DiagnosticsRedactor(),
    info: [String: Any]? = Bundle.main.infoDictionary,
    now: Date = Date()
  ) -> DiagnosticsExport {
    let state = closedLid.state
    let lid = DiagnosticsExport.ClosedLid(
      permission: closedLidPermission.state?.word,
      recovery: Self.recoveryWord(closedLidPermission.recovery),
      desired: engine.desiredState.closedLid, hasLease: closedLid.hasLease,
      restorationPending: closedLid.restorationPending,
      helperPhase: state?.phase.rawValue, helperReady: state?.ready, helperEnabled: state?.enabled,
      effectiveSleepDisabled: state?.readback.effectiveDisabled,
      storedSleepDisabled: state?.readback.storedDisabled, stopReason: state?.stopReason?.rawValue,
      foreignSleepDisabled: state?.foreignSleepDisabled,
      message: state?.message.map(redactor.text),
      liveRevertFailure: closedLidPermission.liveRevertFailure.map(redactor.text))
    var logLines: [DiagnosticsExport.LogLine] = []
    var logNote: String?
    do {
      logLines = try log().map {
        .init(
          date: $0.date, level: $0.level, category: $0.category, message: redactor.text($0.message))
      }
    } catch { logNote = "Log unavailable: \(redactor.text(error.localizedDescription))" }
    return DiagnosticsExport(
      generatedAt: now,
      app: .init(
        version: Self.infoValue("CFBundleShortVersionString", in: info) ?? "development",
        build: Self.infoValue("CFBundleVersion", in: info) ?? "development",
        channel: "direct", macOS: Self.macOSVersion),
      snapshot: redactor.snapshot(engine.snapshot), attention: attention.map(redactor.attention),
      settings: SettingsProfile(settings: settings),
      heatStop: settings.heatStop,
      triggers: triggerRules.map {
        .init(
          name: redactor.text($0.name), enabled: $0.enabled,
          status: triggerStatuses[$0.id].map(redactor.text), closedLid: $0.closedLid)
      },
      closedLid: lid,
      history: (history.records + history.active).suffix(DiagnosticsExport.maximumHistory)
        .map(redactor.record),
      log: logLines, logNote: logNote)
  }

  private static var macOSVersion: String {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    return "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
  }
  private static func infoValue(_ key: String, in info: [String: Any]?) -> String? {
    guard let text = (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
      !text.isEmpty
    else { return nil }
    return text
  }
  private static func recoveryWord(_ value: ClosedLidSessionGuard.Recovery) -> String {
    switch value {
    case .notChecked: "notChecked"
    case .clean: "clean"
    case .reverted: "reverted"
    case .foreignSleepDisabled: "foreignSleepDisabled"
    case .activeElsewhere: "activeElsewhere"
    case .failed: "failed"
    }
  }
}
