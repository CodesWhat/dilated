import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct EventActionIntegrationTests {
  private func started(_ label: String) -> FakeEventRunner.Run {
    .init(name: "hold-started", arguments: ["hold-started", label, ""])
  }
  private func ended(_ label: String, _ reason: HoldEndReason) -> FakeEventRunner.Run {
    .init(name: "hold-ended", arguments: ["hold-ended", label, reason.rawValue])
  }

  @Test func aHoldStartingAndEndingRunEachActionOnce() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    fixture.model.start(duration: 60)
    try await eventually { fixture.runner.runs.count == 1 }
    fixture.model.stopAll()
    try await eventually { fixture.runner.runs.count == 2 }
    try await settleEvents(fixture.model)
    #expect(
      fixture.runner.runs == [started("Manual timer"), ended("Manual timer", .stopped)])
  }

  @Test func anExpiredHoldSaysWhy() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    fixture.model.start(duration: 0.05)
    try await Task.sleep(for: .milliseconds(80))
    fixture.model.tick()
    try await eventually { fixture.runner.runs.count == 2 }
    #expect(fixture.runner.runs.contains(ended("Manual timer", .expired)))
  }

  @Test func restoredHoldsDoNotStartAgainButStillEnd() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Restored", duration: 600)
    try StateStore(directory: directory).save(engine.snapshot)
    let fixture = EventFixture(directory: directory)
    defer { fixture.close() }
    try #require(fixture.model.engine.holds.count == 1)
    fixture.begin()
    try await settleEvents(fixture.model)
    #expect(fixture.runner.runs.isEmpty)
    fixture.model.stopAll()
    try await eventually { fixture.runner.runs.count == 1 }
    #expect(fixture.runner.runs == [ended("Restored", .stopped)])
  }

  @Test func holdsRestoredAfterAUserSwitchStartAgain() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    fixture.model.settings.stopOnUserSwitch = true
    fixture.model.settings.resumeOnUserReturn = true
    let rule = TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
    try fixture.model.saveTrigger(rule)
    fixture.model.start(duration: 600)
    fixture.model.reconcileTriggers(.init())
    try await settleEvents(fixture.model)
    fixture.model.handleSystemTransition(.userSwitch)
    try await settleEvents(fixture.model)
    fixture.model.handleSystemTransition(.userReturn)
    fixture.model.reconcileTriggers(.init())
    try await settleEvents(fixture.model)
    try #require(fixture.model.engine.holds.count == 2)
    // The trigger starts a new hold and the user's own comes back. Both ended, so both start.
    #expect(fixture.runner.runs.filter { $0 == started("AC") }.count == 2)
    #expect(fixture.model.history.active.count == 2)
    fixture.model.stopAll()
    try await settleEvents(fixture.model)
    for reason in [HoldEndReason.userSwitch, .stopped] {
      #expect(
        fixture.runner.runs.filter { $0 == ended("Manual timer", reason) }.count == 1)
    }
    #expect(
      fixture.runner.runs.filter { $0.arguments[1] == "Manual timer" }.map(\.name)
        == ["hold-started", "hold-ended", "hold-started", "hold-ended"])
  }

  /// An update's preparation fails here when the state file can't be written. The updater is still
  /// holding new work back at that point.
  @Test(arguments: [false, true])
  func eventsRaisedDuringAFailedUpdateQuitRunOnceInOrder(installing: Bool) async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    var duringPowerRead: (() -> Void)?
    fixture.duringPowerRead = {
      let read = duringPowerRead
      duringPowerRead = nil
      read?()
    }
    fixture.begin()
    fixture.model.start(duration: 60)
    try await eventually { fixture.runner.runs.count == 1 }
    let hold = try #require(fixture.model.engine.holds.first)
    let file = StateStore(directory: fixture.directory).file
    try FileManager.default.removeItem(at: file)
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
    if installing { fixture.model.updater.updateWillRelaunch() }
    duringPowerRead = { [weak model = fixture.model] in
      model?.closedLid.onEnded?("The battery is low.")
      model?.stop(id: hold.id)
      #if !MAS_CHANNEL
        model?.fireEvent(.agentFinished, label: "Claude Code")
      #endif
    }
    #expect(await fixture.model.prepareToUpdate() == false)
    #expect(duringPowerRead == nil && fixture.model.engine.holds.isEmpty)
    try await settleEvents(fixture.model)
    #expect(await fixture.model.prepareToUpdate() == false)
    try await settleEvents(fixture.model)
    var expected = [
      started("Manual timer"),
      .init(
        name: "closed-lid-stopped", arguments: ["closed-lid-stopped", "", "The battery is low."]),
      ended("Manual timer", .stopped),
    ]
    #if !MAS_CHANNEL
      expected.append(
        .init(name: "agent-finished", arguments: ["agent-finished", "Claude Code", ""]))
    #endif
    #expect(fixture.runner.runs == expected)
  }

  @Test func nothingRunsBeforeTheAppHasBegun() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.model.settings.eventActions = actionPerEvent
    fixture.model.start(duration: 60)
    fixture.model.stopAll()
    fixture.model.closedLid.onEnded?("Battery low")
    try await settleEvents(fixture.model)
    fixture.model.begin()
    try await settleEvents(fixture.model)
    #expect(fixture.runner.runs.isEmpty)
  }

  @Test func theAtLaunchHoldCountsAsNew() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.model.settings.startAtLaunch = true
    fixture.begin()
    try await eventually { fixture.runner.runs.count == 1 }
    #expect(fixture.runner.runs == [started("At launch")])
  }

  @Test func extendingAHoldIsSilent() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    fixture.model.start(duration: 60)
    let hold = try #require(fixture.model.engine.holds.first)
    fixture.model.extend(id: hold.id, seconds: 900)
    try fixture.model.extendAutomationHold(id: hold.id, seconds: 900)
    try await eventually { fixture.runner.runs.count == 1 }
    try await settleEvents(fixture.model)
    #expect(fixture.runner.runs == [started("Manual timer")])
  }

  @Test(arguments: [false, true])
  func eventsFireWhenHistoryIsOffOrUnreadable(unreadable: Bool) async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    if unreadable {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("broken".utf8).write(to: directory.appendingPathComponent("history-active.json"))
    }
    let fixture = EventFixture(directory: directory)
    defer { fixture.close() }
    if unreadable {
      try #require(fixture.model.historyIssue != nil)
    } else {
      fixture.model.settings.historyEnabled = false
    }
    fixture.begin()
    fixture.model.start(duration: 60)
    fixture.model.stopAll()
    try await eventually { fixture.runner.runs.count == 2 }
  }

  @Test func shutdownFiresNothing() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    fixture.model.start(duration: 60)
    try await eventually { fixture.runner.runs.count == 1 }
    fixture.model.shutdown()
    fixture.model.closedLid.onEnded?("Late")
    fixture.model.runEventAction(actionPerEvent[0])
    try await settleEvents(fixture.model)
    #expect(fixture.runner.runs.count == 1)
  }

  @Test(arguments: [false, true])
  func quittingAndUpdatingFireNothing(update: Bool) async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    var duringPreparation: (() -> Void)?
    let raise = {
      let events = duringPreparation
      duringPreparation = nil
      events?()
    }
    fixture.begin()
    fixture.model.start(duration: 60)
    fixture.model.start(duration: 60)
    try await eventually { fixture.runner.runs.count == 2 }
    let hold = try #require(fixture.model.engine.holds.first)
    // An update reads the power and a quit saves its holds, both while still preparing.
    if update { fixture.duringPowerRead = raise } else { fixture.model.onChange = raise }
    duringPreparation = { [weak model = fixture.model] in
      model?.closedLid.onEnded?("The battery is low.")
      model?.stop(id: hold.id)
      #if !MAS_CHANNEL
        model?.fireEvent(.agentFinished, label: "Claude Code")
      #endif
    }
    let ready =
      update ? await fixture.model.prepareToUpdate() : await fixture.model.prepareToQuit()
    #expect(ready && duringPreparation == nil)
    try await settleEvents(fixture.model)
    #expect(fixture.runner.runs.count == 2)
  }

  @Test func aRejectedReplacementFiresNothing() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    // The first check of the candidate passes and the one that applies it fails.
    fixture.assertions.failingCall = fixture.assertions.calls + 2
    await #expect(throws: (any Error).self) {
      try await fixture.model.startScript(ScriptStartOptions.parse(nil))
    }
    try await settleEvents(fixture.model)
    #expect(fixture.model.engine.holds.isEmpty && fixture.runner.runs.isEmpty)
  }

  @Test func closedLidStoppingPassesItsReason() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    fixture.model.closedLid.onEnded?("The battery is low.")
    try await eventually { fixture.runner.runs.count == 1 }
    #expect(
      fixture.runner.runs == [
        .init(
          name: "closed-lid-stopped",
          arguments: ["closed-lid-stopped", "", "The battery is low."])
      ])
  }

  #if !MAS_CHANNEL
    @Test func anAgentFinishingRunsWithItsNameWhateverNotificationsSay() async throws {
      let fixture = EventFixture()
      defer { fixture.close() }
      fixture.begin([actionPerEvent[3]])
      #expect(!fixture.model.settings.feedback.notifications)
      var lease = ControlRequest(
        action: .lease, label: AgentCommand.hookLabel(for: "claude"), duration: 600)
      lease.agentPhase = .working
      let response = await fixture.model.control(lease)
      let id = try #require(response.id)
      try await settleEvents(fixture.model)
      #expect(fixture.runner.runs.isEmpty)
      var release = ControlRequest(action: .release, id: id)
      release.agentPhase = .finished
      #expect(await fixture.model.control(release).ok)
      try await eventually { fixture.runner.runs.count == 1 }
      // A second report of the same finish isn't a new one.
      _ = await fixture.model.control(release)
      try await settleEvents(fixture.model)
      let title = try #require(AgentHookTool.allCases.first { $0.rawValue == "claude" }).title
      #expect(
        fixture.runner.runs == [
          .init(name: "agent-finished", arguments: ["agent-finished", title, ""])
        ])
    }
  #endif

  @Test func aFailingActionIsReportedAndLeavesHoldsAlone() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    var changes = 0
    fixture.begin()
    fixture.model.onChange = { changes += 1 }
    fixture.runner.failure = "No such Shortcut"
    fixture.model.start(duration: 60)
    try await eventually { fixture.model.eventActionIssue != nil }
    #expect(fixture.model.eventActionIssue == "hold-started: No such Shortcut")
    #expect(fixture.model.engine.holds.count == 1 && fixture.model.attention == nil)
    #expect(changes > 0)
    fixture.runner.failure = nil
    fixture.model.runEventAction(actionPerEvent[1])
    #expect(fixture.model.eventActionIssue == nil)
    try await eventually { fixture.runner.runs.count == 2 }
    #expect(fixture.runner.runs.last?.arguments == ["hold-ended", "", ""])
  }

  @Test func editingActionsClearsTheIssueAndDropsWaitingRuns() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin()
    fixture.runner.holds = true
    fixture.model.runEventAction(actionPerEvent[0])
    fixture.model.runEventAction(actionPerEvent[0])
    try await eventually { fixture.runner.inFlight == 1 }
    fixture.model.eventActionIssue = "Old"
    fixture.model.settings.eventActions = []
    #expect(fixture.model.eventActionIssue == nil)
    fixture.runner.release()
    try await settleEvents(fixture.model)
    #expect(fixture.runner.runs.count == 1)
  }

  @Test func theScriptsFolderFailureIsShown() {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.model.openEventScriptsFolder()
    #expect(fixture.model.eventActionIssue == nil && fixture.runner.folderOpens == 1)
    fixture.runner.folderFailure = "Finder couldn't open it."
    fixture.model.openEventScriptsFolder()
    #expect(
      fixture.model.eventActionIssue
        == "Couldn't open the scripts folder: Finder couldn't open it.")
  }
}
