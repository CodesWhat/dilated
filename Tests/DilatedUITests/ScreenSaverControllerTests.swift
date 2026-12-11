import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor private final class Rig {
  struct Pending {
    var seconds: TimeInterval
    var fire: @MainActor @Sendable () -> Void
    var cancelled = false
  }
  var idle: TimeInterval? = 0
  var running = false
  var launches = 0
  var failLaunches = 0
  var uptime: TimeInterval = 1000
  var pending: [Pending] = []
  lazy var controller = ScreenSaverController(
    readIdle: { [unowned self] in idle },
    launch: { [unowned self] failed in
      launches += 1
      if failLaunches > 0 {
        failLaunches -= 1
        failed()
      }
    },
    clock: { [unowned self] in uptime },
    isRunning: { [unowned self] in running },
    schedule: { [unowned self] seconds, fire in
      pending.append(Pending(seconds: seconds, fire: fire))
      let index = pending.count - 1
      return { [unowned self] in pending[index].cancelled = true }
    })

  var live: [Pending] { pending.filter { !$0.cancelled } }
  /// Fires the one live timer, as the clock reaching its deadline would.
  func fire() {
    guard let timer = live.last else { return }
    let index = pending.lastIndex { !$0.cancelled }!
    pending[index].cancelled = true
    timer.fire()
  }
  /// The delegate's wake path: reset first, one check after.
  func wake() {
    controller.resetForWake()
    controller.systemDidWake()
  }
  /// Advances idle by the live timer's delay, then fires it.
  func advance() {
    guard let timer = live.last else { return }
    idle = (idle ?? 0) + timer.seconds
    uptime += timer.seconds
    fire()
  }
}

@MainActor struct ScreenSaverControllerTests {
  @Test func startsOnceWhenIdleReachesTheThresholdAndNotBefore() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    #expect(rig.live.count == 1 && rig.live[0].seconds == 300)
    rig.idle = 200
    rig.fire()
    #expect(rig.launches == 0)
    #expect(rig.live.count == 1 && rig.live[0].seconds == 100)
    rig.advance()
    #expect(rig.launches == 1)
  }

  @Test func doesNotStartAgainUntilActivityResetsIdle() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 1, displayHeld: true)
    rig.advance()
    #expect(rig.launches == 1)
    for _ in 0..<5 { rig.advance() }
    #expect(rig.launches == 1)
    rig.idle = 10
    rig.fire()
    #expect(rig.launches == 1)
    #expect(rig.live.count == 1 && rig.live[0].seconds == 50)
    rig.advance()
    #expect(rig.launches == 2)
  }

  @Test func aNudgeBetweenChecksIsSeenEvenWhenIdleIsBackOverTheThreshold() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 1, displayHeld: true)
    rig.advance()
    #expect(rig.launches == 1)
    // Input at T0+2 dismissed the saver, then the user walked away: 61 s idle at T0+63.
    rig.uptime += 63
    rig.idle = 61
    rig.fire()
    #expect(rig.launches == 2)
  }

  @Test func inputRightAfterACheckIsSeenWhenTheNextCheckRunsLate() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 1, displayHeld: true)
    rig.advance()
    #expect(rig.launches == 1)
    // Input half a second after the check at 1060, then idle again; the late check at 1121 reads 60.5 s.
    rig.uptime += 61
    rig.idle = 60.5
    rig.fire()
    #expect(rig.launches == 2)
  }

  @Test func idleThatKeepsGrowingAfterALaunchIsNotMistakenForInput() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 1, displayHeld: true)
    rig.advance()
    rig.advance()
    rig.advance()
    #expect(rig.launches == 1)
  }

  @Test func wakeDropsTheLaunchedStateSoTheSaverIsNotStuckAfterSleep() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    rig.advance()
    #expect(rig.launches == 1)
    // Slept: uptime barely moved but idle still reads past the threshold after wake.
    rig.uptime += 10
    rig.idle = 310
    rig.wake()
    #expect(rig.launches == 2 && rig.live.count == 1)
    // Input at wake: idle is back under the threshold and the check waits out the rest.
    rig.idle = 3
    rig.wake()
    #expect(rig.launches == 2 && rig.live.count == 1 && rig.live[0].seconds == 297)
  }

  @Test func aCheckInsideTheWakePathStillMakesAtMostOneLaunchRequest() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    rig.advance()
    #expect(rig.launches == 1)
    rig.uptime += 10
    rig.idle = 310
    rig.controller.resetForWake()
    // What refreshPower can do on wake: reconfigure, which checks at once.
    rig.controller.configure(enabled: true, minutes: 2, displayHeld: true)
    #expect(rig.launches == 2)
    rig.controller.systemDidWake()
    #expect(rig.launches == 2)
  }

  @Test func wakeStartsNothingWhileTheSaverIsNotWatching() {
    let rig = Rig()
    rig.idle = 1000
    rig.wake()
    #expect(rig.launches == 0 && rig.live.isEmpty)
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: false)
    rig.wake()
    #expect(rig.launches == 0 && rig.live.isEmpty)
  }

  @Test func aFailedLaunchIsRetriedAtTheNextCheck() {
    let rig = Rig()
    rig.failLaunches = 1
    rig.controller.configure(enabled: true, minutes: 1, displayHeld: true)
    rig.advance()
    #expect(rig.launches == 1)
    rig.advance()
    #expect(rig.launches == 2)
    rig.advance()
    #expect(rig.launches == 2)
  }

  @Test func afterALaunchTheRecheckIsNeverLongerThanTheThreshold() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 30, displayHeld: true)
    rig.advance()
    #expect(rig.launches == 1)
    #expect(rig.live.count == 1 && rig.live[0].seconds == 60)
  }

  @Test func startsImmediatelyWhenAlreadyIdlePastTheThreshold() {
    let rig = Rig()
    rig.idle = 900
    rig.controller.configure(enabled: true, minutes: 10, displayHeld: true)
    #expect(rig.launches == 1)
  }

  @Test func doesNothingWhenTheSettingIsOff() {
    let rig = Rig()
    rig.idle = 9000
    rig.controller.configure(enabled: false, minutes: 5, displayHeld: true)
    #expect(rig.launches == 0 && rig.live.isEmpty && rig.pending.isEmpty)
  }

  @Test func doesNothingWithoutAHoldThatKeepsTheDisplayAwake() {
    let rig = Rig()
    rig.idle = 9000
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: false)
    #expect(rig.launches == 0 && rig.pending.isEmpty)
  }

  @Test func stopsWatchingWhenTheDisplayHoldEndsOrTheSettingTurnsOff() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    #expect(rig.live.count == 1)
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: false)
    #expect(rig.live.isEmpty && !rig.controller.isArmed)
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    #expect(rig.live.count == 1)
    rig.controller.configure(enabled: false, minutes: 5, displayHeld: true)
    #expect(rig.live.isEmpty && rig.launches == 0)
  }

  @Test func repeatedIdenticalConfigurationKeepsTheSameTimer() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    #expect(rig.pending.count == 1)
  }

  @Test func changingTheThresholdRearmsFromCurrentIdle() {
    let rig = Rig()
    rig.idle = 100
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    rig.controller.configure(enabled: true, minutes: 2, displayHeld: true)
    #expect(rig.live.count == 1 && rig.live[0].seconds == 20)
  }

  @Test func doesNotLaunchWhileTheSaverIsAlreadyRunning() {
    let rig = Rig()
    rig.running = true
    rig.idle = 600
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    #expect(rig.launches == 0)
    rig.running = false
    rig.advance()
    #expect(rig.launches == 0)
  }

  @Test func anUnreadableIdleTimeRetriesWithoutLaunching() {
    let rig = Rig()
    rig.idle = nil
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    #expect(rig.launches == 0 && rig.live.count == 1 && rig.live[0].seconds == 60)
  }

  @Test func stopCancelsTheCheckAndBlocksFurtherWork() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 5, displayHeld: true)
    rig.controller.stop()
    #expect(rig.live.isEmpty)
    rig.idle = 9000
    rig.controller.configure(enabled: true, minutes: 2, displayHeld: true)
    #expect(rig.launches == 0 && rig.live.isEmpty)
  }

  @Test func unknownMinutesFallBackToTheDefault() {
    let rig = Rig()
    rig.controller.configure(enabled: true, minutes: 7, displayHeld: true)
    #expect(rig.live[0].seconds == 300)
  }

  @Test func settingsDefaultOffAtFiveMinutesAndNormalizeOnLoad() throws {
    let defaults = AppSettings()
    #expect(!defaults.screenSaverAfterIdle && defaults.screenSaverIdleMinutes == 5)
    let data = try JSONSerialization.data(withJSONObject: [
      "screenSaverAfterIdle": true, "screenSaverIdleMinutes": 7,
    ])
    let loaded = try JSONDecoder().decode(AppSettings.self, from: data)
    #expect(loaded.screenSaverAfterIdle && loaded.screenSaverIdleMinutes == 5)
    let round = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(loaded))
    #expect(round == loaded)
  }

  @Test func modelWatchesOnlyWhileAHoldKeepsTheDisplayAwake() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let rig = Rig()
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    model.screenSaver = rig.controller
    var settings = model.settings
    settings.screenSaverAfterIdle = true
    settings.allowDisplaySleep = true
    model.settings = settings
    model.start(duration: 3600)
    #expect(rig.live.isEmpty)
    model.toggleDisplaySleep()
    #expect(model.engine.desiredState.displayAwake && rig.live.count == 1)
    model.toggleDisplaySleep()
    #expect(rig.live.isEmpty)
    model.toggleDisplaySleep()
    model.stopAll()
    #expect(rig.live.isEmpty && rig.launches == 0)
    model.shutdown()
  }

  @Test func thePeriodicAssertionRefreshArmsTheCheckAgainAfterAFailedSynchronize() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let rig = Rig()
    let assertions = FlakyAssertions()
    var uptime: TimeInterval = 5000
    let model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: assertions,
      leavingClock: { uptime })
    model.screenSaver = rig.controller
    var settings = model.settings
    settings.screenSaverAfterIdle = true
    settings.allowDisplaySleep = false
    model.settings = settings
    assertions.failing = true
    model.start(duration: 3600)
    #expect(rig.live.isEmpty)
    assertions.failing = false
    uptime += 25
    model.tick()
    #expect(rig.live.count == 1)
    model.shutdown()
  }

  @Test func theLockScreenLinkIsASystemSettingsURL() {
    #expect(
      URL(string: ScreenSaverController.lockScreenSettingsURL)?.scheme
        == "x-apple.systempreferences")
  }
}

@MainActor private final class FlakyAssertions: AssertionControlling {
  var failing = false
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {
    if failing { throw InputError("Assertions unavailable.") }
  }
  func releaseAll() {}
}
