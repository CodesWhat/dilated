import AppKit
import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// Records what would have run. Nothing here starts a script or a Shortcut or touches the real
/// scripts folder.
final class FakeEventRunner: EventActionRunner, @unchecked Sendable {
  struct Run: Equatable {
    var name: String
    var arguments: [String]
  }
  private let lock = NSLock()
  private var recorded: [Run] = []
  private var waiting: [CheckedContinuation<Void, Never>] = []
  private var cancelledCount = 0
  private var opened = 0
  private var held = false
  private var sleeping = false
  private var failureText: String?
  private var folderFailureText: String?
  private var fileNames: [String] = []

  var runs: [Run] { lock.withLock { recorded } }
  var names: [String] { runs.map(\.name) }
  var cancellations: Int { lock.withLock { cancelledCount } }
  var folderOpens: Int { lock.withLock { opened } }
  /// Runs stay in flight until `release()`.
  var holds: Bool {
    get { lock.withLock { held } }
    set { lock.withLock { held = newValue } }
  }
  /// Runs sleep until their task is cancelled, like a Shortcut's process.
  var sleeps: Bool {
    get { lock.withLock { sleeping } }
    set { lock.withLock { sleeping = newValue } }
  }
  var failure: String? {
    get { lock.withLock { failureText } }
    set { lock.withLock { failureText = newValue } }
  }
  var folderFailure: String? {
    get { lock.withLock { folderFailureText } }
    set { lock.withLock { folderFailureText = newValue } }
  }
  var files: [String] {
    get { lock.withLock { fileNames } }
    set { lock.withLock { fileNames = newValue } }
  }

  func scripts() -> [String] { files }
  func openScriptsFolder() throws {
    lock.withLock { opened += 1 }
    if let folderFailure { throw InputError(folderFailure) }
  }
  /// On the main actor, so runs from different queues are recorded in the order they were started.
  @MainActor func run(_ action: EventAction, arguments: [String]) async throws {
    lock.withLock { recorded.append(Run(name: action.name, arguments: arguments)) }
    if sleeps {
      do { try await Task.sleep(for: .seconds(3600)) } catch {
        lock.withLock { cancelledCount += 1 }
        throw error
      }
    }
    if holds {
      await withCheckedContinuation { continuation in lock.withLock { waiting.append(continuation) }
      }
    }
    if let failure { throw InputError(failure) }
  }
  /// Finishes the oldest run in flight.
  func release() {
    let next = lock.withLock { waiting.isEmpty ? nil : waiting.removeFirst() }
    next?.resume()
  }
  var inFlight: Int { lock.withLock { waiting.count } }
  func releaseAll() {
    holds = false
    let all = lock.withLock {
      let all = waiting
      waiting = []
      return all
    }
    for continuation in all { continuation.resume() }
  }
}

@MainActor final class EventAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  var calls = 0
  var failingCall: Int?
  func synchronize(holds: [Hold], now: Date) throws {
    calls += 1
    if calls == failingCall { throw InputError("Assertions refused") }
  }
  func releaseAll() {}
}

@MainActor func eventually(_ condition: @MainActor () -> Bool) async throws {
  let met = try await stallTolerantWait(poll: .milliseconds(2), condition)
  try #require(met)
}

/// Gives anything that was wrongly queued a chance to run.
@MainActor func settleEvents(_ model: AppModel) async throws {
  try await eventually { model.eventDispatcher.isIdle }
}

/// One action per event, named after it, so a run says which event fired.
let actionPerEvent = EventAction.Event.allCases.map {
  EventAction(event: $0, kind: .shortcut, name: $0.rawValue)
}

@MainActor final class EventFixture {
  let directory: URL
  let runner = FakeEventRunner()
  let assertions = EventAssertions()
  var clock: TimeInterval = 1000
  var duringPowerRead: (() -> Void)?
  var model: AppModel!

  init(directory: URL? = nil) {
    _ = NSApplication.shared
    self.directory =
      directory
      ?? FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    model = AppModel(
      endpoint: .init(stateDirectory: self.directory),
      power: { [unowned self] in
        duringPowerRead?()
        return .init()
      },
      assertions: assertions, closedLid: inertClosedLid(),
      helperMigration: inertMigration(self.directory),
      closedLidPermission: readyPermissionModel(),
      updater: AppUpdater(driver: nil, activity: { .starting }),
      leavingClock: { [unowned self] in clock },
      requestSleep: {}, requestLeaving: { _, _ in }, eventRunner: runner,
      isolatedForUISmoke: true)
  }
  /// Saves one action per event and launches.
  func begin(_ actions: [EventAction] = actionPerEvent) {
    model.settings.eventActions = actions
    model.begin()
  }
  func close() {
    runner.releaseAll()
    model.shutdown()
    model = nil
    try? FileManager.default.removeItem(at: directory)
  }
}
