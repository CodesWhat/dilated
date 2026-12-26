import DilatedCore
import Foundation
import Observation

enum FeedbackAuthorization: Sendable {
  case unknown, notDetermined, denied, allowed, unavailable
  var title: String {
    switch self {
    case .unknown: String(localized: "Not checked")
    case .notDetermined: String(localized: "Not requested")
    case .denied: String(localized: "Disabled in macOS notification settings")
    case .allowed: String(localized: "Allowed by macOS")
    case .unavailable: String(localized: "Available in the installed Dilated app")
    }
  }
}

enum ExpiryAction: String, CaseIterable, Sendable {
  case quarterHour = "+15m"
  case hour = "+1h"
  case end = "End"

  /// The raw value identifies the action in a delivered notification, so the button text is separate.
  var title: String {
    switch self {
    case .quarterHour: String(localized: "+15m")
    case .hour: String(localized: "+1h")
    case .end: String(localized: "End")
    }
  }
}

struct FeedbackNotice: Sendable {
  enum Kind: Hashable, Sendable {
    case started, ended, reminder
    case agent(UUID)
    case expiry(UUID)
    var thread: String {
      switch self {
      case .started: "started"
      case .ended: "ended"
      case .reminder: "reminder"
      case .agent: "agent"
      case .expiry: "expiry"
      }
    }
  }
  let id = UUID()
  let kind: Kind
  let title: String
  let body: String
}

@MainActor protocol FeedbackService: AnyObject {
  func authorization() async -> FeedbackAuthorization
  func requestAuthorization() async throws -> FeedbackAuthorization
  func send(_ notice: FeedbackNotice) async throws
  func cancel(_ ids: [UUID])
}
@MainActor protocol FeedbackSoundPlaying: AnyObject {
  func play(_ choice: FeedbackSound) throws
  func stop()
}

@MainActor @Observable final class FeedbackController {
  private(set) var permission = FeedbackAuthorization.unknown
  private(set) var requestingPermission = false
  private(set) var notificationIssue: String?
  private(set) var soundIssue: String?
  var issue: String? {
    let issues = [notificationIssue, soundIssue].compactMap { $0 }
    return issues.isEmpty ? nil : issues.joined(separator: "\n")
  }
  @ObservationIgnored private let service: any FeedbackService
  @ObservationIgnored private let sounds: any FeedbackSoundPlaying
  @ObservationIgnored private var settings = FeedbackSettings()
  @ObservationIgnored private var known: [UUID: Hold] = [:]
  @ObservationIgnored private var initialized = false
  @ObservationIgnored private var stopped = false
  @ObservationIgnored private var generation = 0
  @ObservationIgnored private var warned = Set<UUID>()
  @ObservationIgnored private var retryAfter: [UUID: TimeInterval] = [:]
  @ObservationIgnored private var nextReminder: TimeInterval?
  @ObservationIgnored private var requests: [FeedbackNotice.Kind: UUID] = [:]
  @ObservationIgnored private var tasks: [FeedbackNotice.Kind: Task<Void, Never>] = [:]

  var pendingDeliveriesForTesting: [Task<Void, Never>] { Array(tasks.values) }

  init(service: any FeedbackService, sounds: any FeedbackSoundPlaying) {
    self.service = service
    self.sounds = sounds
  }

  func refreshPermission() async {
    guard !stopped else { return }
    let value = await service.authorization()
    guard !stopped else { return }
    permission = value
  }
  func requestPermission() async -> Bool {
    guard !stopped, !requestingPermission else { return false }
    requestingPermission = true
    defer { requestingPermission = false }
    let current = generation
    do {
      let value = try await service.requestAuthorization()
      guard !stopped, generation == current else { return false }
      permission = value
      notificationIssue =
        value == .allowed
        ? nil
        : String(localized: "Notifications aren't allowed. You can change this in macOS Settings.")
      return value == .allowed
    } catch {
      guard !stopped, generation == current else { return false }
      notificationIssue = error.localizedDescription
      return false
    }
  }

  func update(
    settings: FeedbackSettings, events: [HoldHistoryEvent], holds: [Hold], uptime: TimeInterval,
    baseline: Bool = false, agentTransition: UUID? = nil
  ) {
    guard !stopped else { return }
    let valid = settings.validationMessage == nil ? settings : FeedbackSettings()
    let changed = self.settings != valid
    if changed {
      let preserve =
        self.settings.notifications == valid.notifications
        && self.settings.expiryWarnings == valid.expiryWarnings
        && self.settings.expiryMinutes == valid.expiryMinutes
        && self.settings.includeAutomation == valid.includeAutomation
      invalidate(preservingExpiry: preserve)
      self.settings = valid
      nextReminder = nil
    }
    let live = Dictionary(uniqueKeysWithValues: holds.map { ($0.id, $0) })
    warned.formIntersection(live.keys)
    for (id, previous) in known where previous.expiry != live[id]?.expiry || live[id] == nil {
      // A length picked afresh gets its own warning. Extending a warned timer doesn't.
      if previous.timedFrom != live[id]?.timedFrom { warned.remove(id) }
      retryAfter[id] = nil
      cancelExpiry(id)
    }
    if !initialized || baseline {
      initialized = true
      known = live
      resetReminder(uptime)
      return
    }
    let starts = events.filter {
      $0.kind == .started && known[$0.hold.id] == nil && live[$0.hold.id] != nil
        && eligible($0.hold, start: true)
    }
    let ends = events.filter {
      $0.endReason != nil && known[$0.hold.id] != nil
        && (eligible($0.hold, start: false) || (valid.guardStops && isGuard($0.endReason)))
    }
    let extensions = events.filter {
      $0.kind == .extended && known[$0.hold.id] != nil && live[$0.hold.id] != nil
        && ($0.hold.source == .manual || $0.hold.source == .trigger || valid.includeAutomation)
    }
    for id in known.keys where live[id] == nil {
      tasks.removeValue(forKey: .agent(id))?.cancel()
      if let notice = requests.removeValue(forKey: .agent(id)) { service.cancel([notice]) }
    }
    let wasAwake = !known.isEmpty
    known = live
    if holds.isEmpty {
      if wasAwake { invalidate() }
      nextReminder = nil
    } else if nextReminder == nil || changed {
      resetReminder(uptime)
    }
    if !starts.isEmpty {
      if valid.startSound { play(valid.startChoice) }
      let banners = starts.filter { $0.hold.id != agentTransition }
      if !banners.isEmpty {
        post(
          .init(
            kind: .started, title: String(localized: "Keeping awake"), body: description(banners)))
      }
    }
    if !ends.isEmpty {
      if valid.endSound { play(valid.endChoice) }
      let banners = ends.filter { $0.hold.id != agentTransition }
      if !banners.isEmpty {
        post(
          .init(
            kind: .ended, title: String(localized: "Awake hold ended"), body: description(banners)))
      }
    }
    if !extensions.isEmpty && valid.extendSound { play(valid.extendChoice) }
  }

  /// Uptime of the next reminder, or nil when none is pending.
  var nextReminderUptime: TimeInterval? { stopped || known.isEmpty ? nil : nextReminder }

  private func cancelExpiry(_ id: UUID) {
    tasks.removeValue(forKey: .expiry(id))?.cancel()
    if let notice = requests.removeValue(forKey: .expiry(id)) { service.cancel([notice]) }
  }

  func expiryTarget(_ notice: UUID, now: Date) -> UUID? {
    guard case .expiry(let id) = requests.first(where: { $0.value == notice })?.key,
      let deadline = known[id]?.expiry, deadline > now
    else { return nil }
    return id
  }

  func retryExpiry(_ id: UUID) {
    cancelExpiry(id)
    warned.remove(id)
  }

  func reportUnsavedAction() {
    post(
      .init(
        kind: .reminder, title: String(localized: "Awake changes weren’t saved"),
        body: String(
          localized:
            "The change took effect, but restarting Dilated may restore the previous timer. Check the hold in Dilated."
        )
      ))
  }

  private func warnBeforeExpiry(now: Date, uptime: TimeInterval) {
    guard settings.notifications, settings.expiryWarnings else { return }
    let lead = TimeInterval(settings.expiryMinutes * 60)
    for hold in known.values {
      guard let deadline = hold.expiry, deadline > now,
        hold.source != .lease, hold.source != .runner,
        hold.source == .manual || hold.source == .trigger || settings.includeAutomation,
        deadline.timeIntervalSince(hold.lengthStart) >= lead,
        deadline.timeIntervalSince(now) <= lead, !warned.contains(hold.id),
        requests[.expiry(hold.id)] == nil, uptime >= retryAfter[hold.id, default: 0]
      else { continue }
      retryAfter[hold.id] = uptime + 30
      post(
        .init(
          kind: .expiry(hold.id), title: String(localized: "Awake hold ending soon"),
          body: String(
            localized:
              "\(hold.displayLabel) ends at \(deadline.formatted(date: .omitted, time: .shortened))."
          )))
    }
  }

  func tick(uptime: TimeInterval, now: Date = Date()) {
    if !stopped { warnBeforeExpiry(now: now, uptime: uptime) }
    guard !stopped, !known.isEmpty, let deadline = nextReminder, uptime >= deadline else { return }
    resetReminder(uptime)
    let count = String(known.count)
    let body =
      known.count == 1
      ? String(localized: "\(count) active reason. Open Dilated to review or stop them.")
      : String(localized: "\(count) active reasons. Open Dilated to review or stop them.")
    post(.init(kind: .reminder, title: String(localized: "Still keeping awake"), body: body))
  }
  func agentChanged(_ run: AgentActivity.Run) {
    guard settings.includeAutomation else { return }
    let body =
      run.phase == .finished
      ? String(localized: "The awake hold ended.")
      : String(localized: "Dilated is keeping your Mac awake.")
    post(.init(kind: .agent(run.id), title: run.title, body: body))
  }

  func closedLidEnded(_ reason: String, playSound: Bool = true) {
    guard !stopped, settings.guardStops else { return }
    if playSound && settings.endSound { play(settings.endChoice) }
    post(
      .init(
        kind: .ended, title: String(localized: "Closed-lid stopped"),
        body: String(reason.prefix(1000))))
  }
  func preview(_ sound: FeedbackSound) {
    guard !stopped else { return }
    play(sound)
  }
  func testNotification() {
    post(
      .init(
        kind: .reminder, title: "Dilated",  // not localized: product name
        body: String(localized: "Notifications are ready.")))
  }
  private func eligible(_ hold: Hold, start: Bool) -> Bool {
    if hold.source == .trigger { return start ? settings.triggerStarts : settings.triggerEnds }
    guard hold.source == .manual || settings.includeAutomation else { return false }
    return start ? settings.sessionStarts : settings.sessionEnds
  }
  private func isGuard(_ reason: HoldEndReason?) -> Bool {
    reason == .lowBattery || reason == .lowPowerMode || reason == .tooHot
      || reason == .helperFailure
  }
  private func description(_ events: [HoldHistoryEvent]) -> String {
    var lines = events.prefix(4).map { event in
      event.hold.displayLabel + (event.endReason.map { ": " + $0.title } ?? "")
    }
    if events.count > 4 { lines.append(String(localized: "And \(String(events.count - 4)) more.")) }
    return String(lines.joined(separator: "\n").prefix(1000))
  }
  private func resetReminder(_ uptime: TimeInterval) {
    nextReminder =
      settings.notifications && settings.reminderMinutes > 0 && !known.isEmpty
      ? uptime + Double(settings.reminderMinutes * 60) : nil
  }
  private func play(_ sound: FeedbackSound) {
    do {
      try sounds.play(sound)
      soundIssue = nil
    } catch { soundIssue = error.localizedDescription }
  }
  private func post(_ notice: FeedbackNotice) {
    guard !stopped, settings.notifications else { return }
    let kind = notice.kind
    tasks[kind]?.cancel()
    if let previous = requests[kind] { service.cancel([previous]) }
    requests[kind] = notice.id
    let service = service
    tasks[kind] = Task { [weak self] in
      defer {
        if case .agent(let id) = kind, self?.known[id] == nil, self?.requests[kind] == notice.id {
          self?.requests[kind] = nil
          self?.tasks[kind] = nil
        }
      }
      let permission = await service.authorization()
      guard let self, !self.stopped, !Task.isCancelled,
        self.requests[kind] == notice.id
      else { return }
      self.permission = permission
      guard permission == .allowed else {
        self.notificationIssue =
          String(
            localized:
              "Notifications aren't allowed. Enable them in System Settings when you're ready.")
        self.tasks[kind] = nil
        self.requests[kind] = nil
        return
      }
      do {
        try await service.send(notice)
        if self.stopped || self.requests[kind] != notice.id
          || Task.isCancelled
        {
          service.cancel([notice.id])
          return
        }
        if case .expiry(let id) = kind { self.warned.insert(id) }
        self.notificationIssue = nil
      } catch {
        if self.requests[kind] == notice.id {
          self.requests[kind] = nil
          self.tasks[kind] = nil
          self.notificationIssue = error.localizedDescription
        }
      }
      if self.requests[kind] == notice.id { self.tasks[kind] = nil }
    }
  }
  private func invalidate(preservingExpiry: Bool = false) {
    generation += 1
    for (kind, notice) in requests {
      if case .expiry(let id) = kind {
        if preservingExpiry { continue }
        warned.remove(id)
      }
      tasks.removeValue(forKey: kind)?.cancel()
      requests[kind] = nil
      service.cancel([notice])
    }
    if !preservingExpiry { retryAfter.removeAll() }
    sounds.stop()
  }
  func stop() {
    stopped = true
    invalidate()
    known.removeAll()
    nextReminder = nil
  }
  isolated deinit { stop() }
}
