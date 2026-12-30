import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor private final class NoAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}

/// A pause or a schedule can end while work is blocked, with nothing left to evaluate it afterwards.
@MainActor struct BlockedTriggerTests {
  private let folders = TestFolders()

  private func startedModel(_ fixture: GuardedFixture) -> AppModel {
    let model = AppModel(
      endpoint: .init(stateDirectory: fixture.directory), power: { .init() },
      assertions: NoAssertions(), closedLid: fixture.controller,
      helperMigration: inertMigration(fixture.directory),
      closedLidPermission: readyPermissionModel(),
      updater: AppUpdater(driver: nil, activity: { .idle }))
    model.begin()
    return model
  }

  /// Saves a matching rule whose pause ends while this waits.
  private func passAPause(_ model: AppModel) async throws {
    var rule = TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
    let end = Date().addingTimeInterval(0.2)
    rule.pausedUntil = end
    try model.saveTrigger(rule)
    #expect(try await stallTolerantWait { Date() > end })
    #expect(model.engine.holds.isEmpty)
  }

  @Test func aPauseThatEndsWhileAnUpdateBlocksWorkTakesEffectAfterwards() async throws {
    let model = startedModel(
      GuardedFixture(
        folders: folders, runner: FakeSudoRunner(), tickInterval: .milliseconds(5)))
    defer { model.shutdown() }
    model.updater.updateWillRelaunch()
    try await passAPause(model)
    model.updater.updateFinished(error: nil)
    #expect(model.engine.holds.map(\.label) == ["AC"])
  }

  /// A screen lock that was waiting for the preparation stops everything before triggers look again.
  @Test(arguments: [false, true])
  func aPauseThatEndsDuringAFailedPreparationTakesEffectAfterwards(screenLocked: Bool)
    async throws
  {
    let runner = FakeSudoRunner()
    let fixture = GuardedFixture(folders: folders, runner: runner, tickInterval: .milliseconds(5))
    let model = startedModel(fixture)
    defer { model.shutdown() }
    model.settings.stopOnScreenLock = true
    try await fixture.controller.enable(policy: .init())
    await runner.holdNextRestore(evenIfRefused: true)
    await runner.deny()
    var quit: Bool?
    Task { quit = await model.prepareToQuit(deadline: .seconds(60)) }
    await waitUntil { await runner.holding }
    try await passAPause(model)
    if screenLocked { model.handleSystemTransition(.screenLock) }
    await runner.release()
    #expect(try await stallTolerantWait { quit != nil })
    #expect(quit == false)
    #expect(model.engine.holds.map(\.label) == (screenLocked ? [] : ["AC"]))
    #expect(model.engine.automationPaused == screenLocked)
    await runner.allow()
  }
}
