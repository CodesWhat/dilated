import DilatedCore
import Foundation

/// Runs the actions that match an event. Each action has its own queue, so a slow one only delays
/// itself. Nothing here can reach holds.
@MainActor final class EventActionDispatcher {
  static let waitingLimit = 8
  static let runLimit: Duration = .seconds(300)

  private struct Invocation {
    let action: EventAction
    let arguments: [String]
  }
  /// One entry per action with a run in flight.
  private struct Lane {
    var waiting: [Invocation] = []
    var reportedOverflow = false
  }

  private var lanes: [UUID: Lane] = [:]
  private var stopped = false
  private let runner: any EventActionRunner
  private let wait: @Sendable (Duration) async throws -> Void
  var report: (String) -> Void = { _ in }

  init(
    runner: any EventActionRunner,
    wait: @escaping @Sendable (Duration) async throws -> Void = {
      try await Task.sleep(for: $0)
    }
  ) {
    self.runner = runner
    self.wait = wait
  }

  var isIdle: Bool { lanes.isEmpty }

  /// Arguments are `$1` the event, `$2` the hold or agent name and `$3` why it ended.
  func dispatch(
    _ event: EventAction.Event, actions: [EventAction], label: String = "", reason: String = ""
  ) {
    for action in actions where action.event == event {
      run(action, label: label, reason: reason)
    }
  }

  func run(_ action: EventAction, label: String = "", reason: String = "") {
    guard !stopped else { return }
    let invocation = Invocation(action: action, arguments: [action.event.rawValue, label, reason])
    guard var lane = lanes[action.id] else {
      lanes[action.id] = Lane()
      Task { await self.drain(invocation) }
      return
    }
    if lane.waiting.count < Self.waitingLimit {
      lane.waiting.append(invocation)
    } else if !lane.reportedOverflow {
      lane.reportedOverflow = true
      report(
        String(
          localized:
            "\(action.name): still running with \(String(Self.waitingLimit)) more waiting, so newer runs are skipped."
        ))
    }
    lanes[action.id] = lane
  }

  /// Drops the waiting runs of actions that were edited or removed.
  func keep(_ actions: [EventAction]) {
    for id in lanes.keys {
      lanes[id]?.waiting.removeAll { !actions.contains($0.action) }
    }
  }

  func stop() {
    stopped = true
    keep([])
  }

  private func drain(_ first: Invocation) async {
    var next: Invocation? = first
    while let current = next {
      if let failure = await failure(of: current) {
        report("\(current.action.name): \(failure)")
      }
      let id = current.action.id
      if lanes[id]?.waiting.isEmpty == false {
        next = lanes[id]?.waiting.removeFirst()
      } else {
        lanes[id] = nil
        next = nil
      }
    }
  }

  /// A script can't be killed, so after the limit its slot is freed and it's left to finish.
  /// Cancelling the task stops a Shortcut's process.
  private func failure(of invocation: Invocation) async -> String? {
    let runner = runner
    let wait = wait
    return await withCheckedContinuation { continuation in
      let first = FirstResult(continuation)
      let work = Task {
        do {
          try await runner.run(invocation.action, arguments: invocation.arguments)
          first.finish(nil)
        } catch {
          first.finish(error.localizedDescription)
        }
      }
      first.deadline = Task {
        do { try await wait(Self.runLimit) } catch { return }
        if first.finish(String(localized: "It didn't finish within 5 minutes.")) { work.cancel() }
      }
    }
  }

  @MainActor private final class FirstResult {
    private var continuation: CheckedContinuation<String?, Never>?
    var deadline: Task<Void, Never>?

    init(_ continuation: CheckedContinuation<String?, Never>) { self.continuation = continuation }

    @discardableResult func finish(_ failure: String?) -> Bool {
      guard let held = continuation else { return false }
      continuation = nil
      deadline?.cancel()
      held.resume(returning: failure)
      return true
    }
  }
}
