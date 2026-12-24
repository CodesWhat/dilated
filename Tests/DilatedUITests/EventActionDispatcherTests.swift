import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor private final class Reports {
  var all: [String] = []
}

private final class Limits: @unchecked Sendable {
  private let lock = NSLock()
  private var recorded: [Duration] = []
  var all: [Duration] { lock.withLock { recorded } }
  func add(_ value: Duration) { lock.withLock { recorded.append(value) } }
}

@MainActor struct EventActionDispatcherTests {
  private let first = EventAction(event: .holdStarted, kind: .script, name: "first")
  private let second = EventAction(event: .holdStarted, kind: .script, name: "second")

  private func make(_ runner: FakeEventRunner) -> (EventActionDispatcher, Reports) {
    let dispatcher = EventActionDispatcher(runner: runner)
    let reports = Reports()
    dispatcher.report = { reports.all.append($0) }
    return (dispatcher, reports)
  }

  private func drain(_ runner: FakeEventRunner, _ dispatcher: EventActionDispatcher) async throws {
    runner.releaseAll()
    try await eventually { dispatcher.isIdle }
  }

  @Test func oneActionRunsItsEventsInOrderWhileOthersKeepGoing() async throws {
    let runner = FakeEventRunner()
    runner.holds = true
    let (dispatcher, reports) = make(runner)
    let ignored = EventAction(event: .holdEnded, kind: .script, name: "ignored")
    let actions = [first, second, ignored]
    dispatcher.dispatch(.holdStarted, actions: actions, label: "one")
    dispatcher.dispatch(.holdStarted, actions: actions, label: "two")
    try await eventually { runner.inFlight == 2 }
    #expect(Set(runner.names) == ["first", "second"])
    #expect(runner.runs.allSatisfy { $0.arguments == ["hold-started", "one", ""] })
    runner.release()
    try await eventually { runner.runs.count == 3 }
    runner.release()
    try await eventually { runner.runs.count == 4 }
    #expect(runner.runs.suffix(2).allSatisfy { $0.arguments == ["hold-started", "two", ""] })
    try await drain(runner, dispatcher)
    #expect(reports.all.isEmpty)
  }

  @Test func onlyEightWaitAndTheOverflowIsReportedOnce() async throws {
    let runner = FakeEventRunner()
    runner.holds = true
    let (dispatcher, reports) = make(runner)
    for index in 0..<12 { dispatcher.run(first, label: "\(index)") }
    try await eventually { runner.inFlight == 1 }
    #expect(reports.all.count == 1)
    #expect(reports.all.first?.hasPrefix("first: still running with 8 more waiting") == true)
    runner.holds = false
    runner.release()
    try await eventually { dispatcher.isIdle }
    #expect(runner.runs.map { $0.arguments[1] } == (0..<9).map(String.init))
  }

  @Test func arunThatOutlastsTheLimitFreesItsSlot() async throws {
    let runner = FakeEventRunner()
    runner.holds = true
    let limits = Limits()
    let dispatcher = EventActionDispatcher(runner: runner) { limit in
      limits.add(limit)
      try await Task.sleep(for: .milliseconds(20))
    }
    let reports = Reports()
    dispatcher.report = { reports.all.append($0) }
    dispatcher.run(first, label: "one")
    dispatcher.run(first, label: "two")
    try await eventually { runner.runs.count == 2 && dispatcher.isIdle }
    #expect(limits.all == [.seconds(300), .seconds(300)])
    #expect(
      reports.all == Array(repeating: "first: It didn't finish within 5 minutes.", count: 2))
    runner.releaseAll()
  }

  @Test func theLimitCancelsAShortcutStillRunning() async throws {
    let runner = FakeEventRunner()
    runner.sleeps = true
    let dispatcher = EventActionDispatcher(runner: runner) { _ in
      try await Task.sleep(for: .milliseconds(20))
    }
    dispatcher.run(first)
    try await eventually { runner.cancellations == 1 && dispatcher.isIdle }
  }

  @Test func aFailureIsReportedAndTheNextRunStillHappens() async throws {
    let runner = FakeEventRunner()
    runner.failure = "Exit 1"
    let (dispatcher, reports) = make(runner)
    dispatcher.run(first)
    dispatcher.run(first)
    try await eventually { dispatcher.isIdle }
    #expect(reports.all == ["first: Exit 1", "first: Exit 1"])
    #expect(runner.runs.count == 2)
  }

  @Test func removedActionsAndAStoppedDispatcherDropWhatWasWaiting() async throws {
    let runner = FakeEventRunner()
    runner.holds = true
    let (dispatcher, _) = make(runner)
    for action in [first, second, first, second] { dispatcher.run(action) }
    try await eventually { runner.inFlight == 2 }
    dispatcher.keep([second])
    runner.holds = false
    runner.release()
    runner.release()
    try await eventually { dispatcher.isIdle }
    #expect(runner.names.sorted() == ["first", "second", "second"])
    runner.holds = true
    dispatcher.run(first)
    dispatcher.run(first)
    try await eventually { runner.inFlight == 1 }
    dispatcher.stop()
    dispatcher.run(second)
    try await drain(runner, dispatcher)
    #expect(runner.runs.count == 4)
  }
}
