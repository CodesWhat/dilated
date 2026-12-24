import AppKit
import DilatedCore
import EventKit
import Foundation
import Observation

enum CalendarPermission: Equatable {
  case notDetermined, allowed, denied, restricted, writeOnly

  init(status: EKAuthorizationStatus) {
    self =
      switch status {
      case .notDetermined: .notDetermined
      case .fullAccess: .allowed
      case .writeOnly: .writeOnly
      case .restricted: .restricted
      case .denied: .denied
      @unknown default: .denied
      }
  }

  var message: String {
    switch self {
    case .notDetermined: String(localized: "Allow full Calendar access to match your events.")
    case .allowed: String(localized: "Calendar access allowed.")
    case .denied:
      String(localized: "Calendar access denied. Allow Dilated in Privacy & Security → Calendars.")
    case .restricted: String(localized: "Calendar access is restricted on this Mac.")
    case .writeOnly:
      String(
        localized:
          "Dilated can only add events. Allow full access in Privacy & Security → Calendars.")
    }
  }
}

@MainActor protocol CalendarAuthorizationSource: AnyObject {
  var permission: CalendarPermission { get }
  var changed: (@MainActor () -> Void)? { get set }
  func request()
}

@MainActor private final class NativeCalendarAuthorization: CalendarAuthorizationSource {
  var changed: (@MainActor () -> Void)?
  private var requestStore: EKEventStore?
  var permission: CalendarPermission {
    CalendarPermission(status: EKEventStore.authorizationStatus(for: .event))
  }
  func request() {
    let store = EKEventStore()
    requestStore = store
    store.requestFullAccessToEvents { @Sendable [weak self] _, _ in
      Task { @MainActor in
        self?.requestStore = nil
        self?.changed?()
      }
    }
  }
}

@MainActor @Observable final class CalendarAccess {
  static let shared = CalendarAccess()
  private(set) var permission: CalendarPermission = .notDetermined
  @ObservationIgnored private let makeSource: () -> any CalendarAuthorizationSource
  @ObservationIgnored private var source: (any CalendarAuthorizationSource)?
  @ObservationIgnored private var observers: [UUID: @MainActor () -> Void] = [:]
  @ObservationIgnored private var activationObserver: NSObjectProtocol?
  @ObservationIgnored private var requested = false

  init(makeSource: (() -> any CalendarAuthorizationSource)? = nil) {
    self.makeSource = makeSource ?? { NativeCalendarAuthorization() }
  }

  isolated deinit {
    source?.changed = nil
    if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
  }

  func refresh() {
    if source == nil {
      let source = makeSource()
      self.source = source
      source.changed = { [weak self] in self?.refresh() }
      activationObserver = NotificationCenter.default.addObserver(
        forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
      ) { [weak self] _ in MainActor.assumeIsolated { self?.refresh() } }
    }
    guard let next = source?.permission, next != permission else { return }
    permission = next
    for changed in Array(observers.values) { changed() }
  }

  func request() {
    refresh()
    guard permission == .notDetermined, !requested else { return }
    requested = true
    source?.request()
  }

  func observe(_ changed: @escaping @MainActor () -> Void) -> @MainActor () -> Void {
    let id = UUID()
    observers[id] = changed
    return { [weak self] in self?.observers.removeValue(forKey: id) }
  }
}

protocol CalendarEventReading: Sendable {
  /// Events overlapping the range, or `nil` when they can't be read.
  func events(from start: Date, to end: Date) async -> [CalendarEventSnapshot]?
}

/// Owns the event store on its own queue, so the synchronous fetch never blocks the main actor or
/// the cooperative pool. Only times and the all-day flag leave it.
actor NativeCalendarEvents: CalendarEventReading {
  private let queue = DispatchSerialQueue(
    label: "com.codeswhat.dilated.calendar-events", qos: .utility)
  nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
  private var store: EKEventStore?

  func events(from start: Date, to end: Date) -> [CalendarEventSnapshot]? {
    let store = self.store ?? EKEventStore()
    self.store = store
    let matching = store.predicateForEvents(withStart: start, end: end, calendars: nil)
    return store.events(matching: matching).compactMap { event in
      Self.snapshot(
        start: event.startDate, end: event.endDate, isAllDay: event.isAllDay,
        cancelled: event.status == .canceled,
        declined: event.attendees?.contains {
          $0.isCurrentUser && $0.participantStatus == .declined
        } == true)
    }
  }

  static func snapshot(
    start: Date?, end: Date?, isAllDay: Bool, cancelled: Bool, declined: Bool
  ) -> CalendarEventSnapshot? {
    guard !cancelled, !declined, let start, let end else { return nil }
    return CalendarEventSnapshot(start: start, end: end, isAllDay: isAllDay)
  }
}

/// The widest lead and trail the active calendar rules ask for.
struct CalendarWindow: Equatable, Sendable {
  var leadMinutes: Int
  var trailMinutes: Int

  /// The extra 15 minutes outlasts the 5 minute cache.
  func range(around now: Date) -> (start: Date, end: Date) {
    (
      now.addingTimeInterval(-Double(trailMinutes) * 60),
      now.addingTimeInterval(Double(leadMinutes + 15) * 60)
    )
  }
}

/// Caches the events the active rules can match. One fetch runs at a time. A change made while it
/// runs discards its result and fetches again, and stopping or losing access orphans it.
@MainActor final class CalendarEventObserver {
  private static let maximumAge: TimeInterval = 300
  private let suppliedAccess: CalendarAccess?
  private let makeReader: () -> any CalendarEventReading
  private let now: () -> Date
  private let notifications: NotificationCenter
  private let changed: () -> Void
  private var access: CalendarAccess?
  private var cancelAccess: (@MainActor () -> Void)?
  private var storeObserver: NSObjectProtocol?
  private var window: CalendarWindow?
  private var reader: (any CalendarEventReading)?
  private var events: [CalendarEventSnapshot]?
  private var fetchedAt: Date?
  private var fetchedWindow: CalendarWindow?
  private var generation = 0
  private var fetching = false
  private var outdated = false
  /// Fetches whose result has come back, applied or dropped. Tests wait on it.
  private(set) var fetchesFinished = 0

  init(
    access: CalendarAccess? = nil,
    makeReader: @escaping () -> any CalendarEventReading = { NativeCalendarEvents() },
    now: @escaping () -> Date = { Date() }, notifications: NotificationCenter = .default,
    changed: @escaping () -> Void
  ) {
    suppliedAccess = access
    self.makeReader = makeReader
    self.now = now
    self.notifications = notifications
    self.changed = changed
  }

  isolated deinit { stop() }

  /// `nil` stops watching and releases the reader.
  func setWindow(_ window: CalendarWindow?) {
    guard let window else {
      stop()
      return
    }
    let altered = self.window != window
    self.window = window
    if access == nil {
      let access = suppliedAccess ?? CalendarAccess.shared
      self.access = access
      access.refresh()
      cancelAccess = access.observe { [weak self] in self?.accessChanged() }
      storeObserver = notifications.addObserver(
        forName: .EKEventStoreChanged, object: nil, queue: .main
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.access?.refresh()
          self?.invalidate()
        }
      }
      fetchIfNeeded()
    } else {
      access?.refresh()
      if altered { invalidate() }
    }
  }

  func read() -> [CalendarEventSnapshot]? {
    guard let access else { return nil }
    access.refresh()
    guard access.permission == .allowed else { return nil }
    fetchIfNeeded()
    return events
  }

  /// Whether the cached events cover now for the active window. A fetch reaches 15 minutes past the
  /// lead, so an older one can't say that no event is on.
  var isCurrent: Bool {
    guard let window, let fetchedWindow, let fetchedAt else { return false }
    return (0...900).contains(now().timeIntervalSince(fetchedAt))
      && window.leadMinutes <= fetchedWindow.leadMinutes
      && window.trailMinutes <= fetchedWindow.trailMinutes
  }

  /// A fetch is running and the cache can't say whether an event is on until it returns. A failed
  /// read is cached like any other, so fetching again after one doesn't count.
  var isPending: Bool { fetching && !isCurrent }

  /// Fetches again after a wake or clock change, when the cache can't be trusted meanwhile.
  func expire() {
    fetchedWindow = nil
    invalidate()
  }

  /// Fetches again, keeping the cached events until the new ones arrive.
  func invalidate() {
    guard access != nil else { return }
    outdated = true
    fetchIfNeeded()
  }

  func stop() {
    discard()
    cancelAccess?()
    cancelAccess = nil
    if let storeObserver { notifications.removeObserver(storeObserver) }
    storeObserver = nil
    access = nil
    window = nil
  }

  private func discard() {
    generation += 1
    fetching = false
    outdated = false
    reader = nil
    events = nil
    fetchedAt = nil
    fetchedWindow = nil
  }

  private func accessChanged() {
    if access?.permission == .allowed { fetchIfNeeded() } else { discard() }
    // Deferred, because access can change in the middle of the owner's read.
    Task { @MainActor [weak self] in
      guard let self, self.access != nil else { return }
      self.changed()
    }
  }

  private func fetchIfNeeded() {
    guard !fetching, let window, access?.permission == .allowed else { return }
    let time = now()
    if !outdated, let fetchedAt, (0...Self.maximumAge).contains(time.timeIntervalSince(fetchedAt)) {
      return
    }
    let reader = self.reader ?? makeReader()
    self.reader = reader
    fetching = true
    outdated = false
    let generation = generation
    let range = window.range(around: time)
    Task { [weak self] in
      let result = await reader.events(from: range.start, to: range.end)
      self?.finishFetch(result, startedAt: time, window: window, generation: generation)
    }
  }

  private func finishFetch(
    _ result: [CalendarEventSnapshot]?, startedAt: Date, window: CalendarWindow, generation: Int
  ) {
    defer { fetchesFinished += 1 }
    guard generation == self.generation else { return }
    fetching = false
    access?.refresh()
    guard generation == self.generation else { return }
    if outdated {
      fetchIfNeeded()
      return
    }
    // A failed read is cached too, so it isn't retried on every poll.
    let wasCurrent = isCurrent
    fetchedAt = startedAt
    fetchedWindow = window
    guard result != events || wasCurrent != isCurrent else { return }
    events = result
    changed()
  }
}
