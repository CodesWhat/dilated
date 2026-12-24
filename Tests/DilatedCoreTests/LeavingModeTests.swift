import DilatedCore
import Foundation
import Testing

struct LeavingModeTests {
  private let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func waitsForTheLastHoldThenRequestsSleepExactlyOnceAfterGrace() throws {
    var engine = WakeEngine()
    _ = try engine.start(source: .cli, label: "Build", duration: 10, now: now)
    _ = try engine.start(source: .lease, label: "Agent", duration: 20, now: now)
    engine.leaveWhenIdle()
    let whileBothRun = !engine.leavingSleepReady(uptime: 0)
    #expect(whileBothRun)
    engine.tick(now: now.addingTimeInterval(10))
    let afterFirstEnds = !engine.leavingSleepReady(uptime: 10)
    #expect(afterFirstEnds)
    engine.tick(now: now.addingTimeInterval(20))
    let graceBegins = !engine.leavingSleepReady(uptime: 20)
    #expect(graceBegins)
    let duringGrace = !engine.leavingSleepReady(uptime: 24)
    #expect(duringGrace)
    let afterGrace = engine.leavingSleepReady(uptime: 25)
    #expect(afterGrace)
    let firstRequest = engine.takeLeavingRequest(uptime: 25)
    #expect(firstRequest == .sleep)
    #expect(!engine.leavingPending)
    let secondRequest = engine.takeLeavingRequest(uptime: 100)
    #expect(secondRequest == nil)
  }

  @Test(arguments: LeavingAction.allCases)
  func theTakeReturnsTheArmedActionOnceAfterTheSameGrace(action: LeavingAction) {
    var engine = WakeEngine()
    #expect(engine.leavingAction == nil)
    engine.leaveWhenIdle(action)
    #expect(engine.leavingAction == action && engine.leavingPending)
    let atStart = engine.takeLeavingRequest(uptime: 0)
    let inGrace = engine.takeLeavingRequest(uptime: 4)
    #expect(atStart == nil && inGrace == nil)
    let taken = engine.takeLeavingRequest(uptime: 5)
    #expect(taken == action && engine.leavingAction == nil)
  }

  @Test func wordingNamesEachActionAndSleepKeepsItsOld() {
    #expect(LeavingAction.sleep.armedTitle == "Sleep when idle is armed")
    #expect(LeavingAction.sleep.cancelTitle == "Cancel sleep when idle")
    #expect(LeavingAction.sleep.cancelledMessage == "Sleep when idle cancelled.")
    #expect(LeavingAction.sleep.failure == "Couldn't sleep when idle")
    #expect(LeavingAction.lock.armFailure == "Couldn't arm lock when idle.")
    #expect(LeavingAction.lock.failure == "Couldn't lock the screen when idle")
    #expect(LeavingAction.displayOff.armedTitle == "Display off when idle is armed")
    #expect(LeavingAction.displayOff.failure == "Couldn't turn off the display when idle")
    #expect(LeavingAction.screenSaver.cancelTitle == "Cancel screen saver when idle")
    #expect(LeavingAction.screenSaver.failure == "Couldn't start the screen saver when idle")
    #expect(
      LeavingAction.allCases.map(\.title) == [
        "Sleep", "Lock screen", "Turn off display", "Start screen saver",
      ])
    #expect(
      LeavingAction.allCases.map(\.rawValue) == ["sleep", "lock", "display-off", "screen-saver"])
  }

  @Test func aWallClockJumpDoesNotChangeGraceReadiness() throws {
    var engine = WakeEngine()
    engine.leaveWhenIdle()
    let begins = !engine.leavingSleepReady(uptime: 1000)
    #expect(begins)
    // Wall clock jumping a day in either direction is invisible: only uptime counts.
    engine.tick(now: now.addingTimeInterval(86_400))
    let beforeGrace = !engine.leavingSleepReady(uptime: 1004)
    #expect(beforeGrace)
    engine.tick(now: now.addingTimeInterval(-86_400))
    let afterGrace = engine.leavingSleepReady(uptime: 1005)
    #expect(afterGrace)
  }

  @Test func aNewHoldDuringGraceCancelsTheOneShotButRenewingExistingWorkDoesNot() throws {
    var engine = WakeEngine()
    let hold = try engine.start(source: .lease, label: "Agent", duration: 10, now: now)
    engine.leaveWhenIdle()
    try engine.renew(id: hold.id, duration: 15, now: now.addingTimeInterval(5))
    #expect(engine.leavingPending)
    engine.tick(now: now.addingTimeInterval(20))
    let renewedGrace = !engine.leavingSleepReady(uptime: 20)
    #expect(renewedGrace)
    _ = try engine.start(source: .manual, label: "New work", now: now.addingTimeInterval(22))
    #expect(!engine.leavingPending)
    engine.stopAll(now: now.addingTimeInterval(23))
    let afterStop = engine.takeLeavingRequest(uptime: 100)
    #expect(afterStop == nil)
  }

  @Test func cancelStopQuitAndRelaunchNeverKeepALeavingRequest() {
    var engine = WakeEngine()
    engine.leaveWhenIdle()
    engine.cancelLeaving()
    #expect(!engine.leavingPending)
    engine.leaveWhenIdle()
    engine.stopAll(now: now)
    #expect(!engine.leavingPending)
    engine.leaveWhenIdle()
    #expect(!WakeEngine(snapshot: engine.snapshot, now: now).leavingPending)
    engine.quit(now: now)
    #expect(!engine.leavingPending)
  }

  @Test func rejectedStartsDoNotCancelLeavingButRestoredNewHoldsDo() throws {
    var engine = WakeEngine()
    engine.leaveWhenIdle()
    #expect(throws: WakeError.self) {
      try engine.start(source: .cli, label: "Bad", duration: -1, now: now)
    }
    #expect(engine.leavingPending)
    var other = WakeEngine()
    let hold = try other.start(source: .manual, label: "Restored", duration: 60, now: now)
    engine.restore(holds: [hold], now: now)
    #expect(!engine.leavingPending)
  }
}
