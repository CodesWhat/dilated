#if !MAS_CHANNEL
  import DilatedCore
  import Foundation
  import Testing

  @testable import DilatedUI

  @MainActor private final class LidRig {
    var lid: Bool? = false
    var running = false
    var launches = 0
    var subscriptions = 0
    var cancels = 0
    var failRegistration = false
    var failLaunch = false
    var failures: [String] = []
    /// Every subscriber's callback, kept after cancel so a late event can be sent.
    var callbacks: [@MainActor () -> Void] = []

    lazy var saver = LidCloseScreenSaver(
      observe: { [unowned self] changed in
        guard !failRegistration else { return nil }
        subscriptions += 1
        callbacks.append(changed)
        // Weak: the saver can cancel from its deinit, while the rig is going away.
        return { [weak self] in self?.cancels += 1 }
      },
      readLid: { [unowned self] in lid },
      isRunning: { [unowned self] in running },
      launch: { [unowned self] failed in
        launches += 1
        if failLaunch { failed() }
      },
      onFailure: { [unowned self] in failures.append($0) })

    func move(closed: Bool?) {
      lid = closed
      callbacks.last?()
    }
  }

  @MainActor struct LidCloseScreenSaverTests {
    private final class Quiet: AssertionControlling {
      var activeTypes: Set<String> { [] }
      func synchronize(holds: [Hold], now: Date) throws {}
      func releaseAll() {}
    }

    @Test func closingTheLidLaunchesOncePerEdge() {
      let rig = LidRig()
      rig.saver.configure(active: true)
      rig.saver.configure(active: true)
      #expect(rig.subscriptions == 1)
      rig.move(closed: true)
      rig.move(closed: true)
      #expect(rig.launches == 1)
      rig.move(closed: false)
      #expect(rig.launches == 1)
      rig.move(closed: true)
      #expect(rig.launches == 2)
    }

    @Test func armingWithTheLidClosedWaitsForTheNextClose() {
      let rig = LidRig()
      rig.lid = true
      rig.saver.configure(active: true)
      rig.move(closed: true)
      #expect(rig.launches == 0)
      rig.move(closed: false)
      rig.move(closed: true)
      #expect(rig.launches == 1)
    }

    @Test func anUnreadableLidLeavesTheLastStateAlone() {
      let rig = LidRig()
      rig.saver.configure(active: true)
      rig.move(closed: nil)
      rig.move(closed: true)
      #expect(rig.launches == 1)
      rig.move(closed: nil)
      rig.move(closed: true)
      #expect(rig.launches == 1)
    }

    @Test func anUnreadableBaselineIsNotAnOpenLid() {
      let rig = LidRig()
      rig.lid = nil
      rig.saver.configure(active: true)
      rig.move(closed: true)
      #expect(rig.launches == 0)
    }

    @Test func aRunningSaverIsNotLaunchedAgain() {
      let rig = LidRig()
      rig.running = true
      rig.saver.configure(active: true)
      rig.move(closed: true)
      #expect(rig.launches == 0)
    }

    @Test func aFailedLaunchSaysSoWithoutRetrying() {
      let rig = LidRig()
      rig.failLaunch = true
      rig.saver.configure(active: true)
      rig.move(closed: true)
      rig.move(closed: true)
      #expect(rig.launches == 1)
      #expect(
        rig.failures == [
          "Couldn't start the screen saver when the lid closed. Your Mac may not be locked."
        ])
    }

    @Test func goingInactiveUnsubscribesAndIgnoresLaterEvents() {
      let rig = LidRig()
      rig.saver.configure(active: true)
      rig.saver.configure(active: false)
      rig.saver.configure(active: false)
      #expect(rig.cancels == 1)
      rig.move(closed: true)
      #expect(rig.launches == 0)
      // A callback from the old subscription stays dead after arming again.
      rig.lid = false
      rig.saver.configure(active: true)
      rig.lid = true
      rig.callbacks[0]()
      #expect(rig.launches == 0)
    }

    @Test func aFailedRegistrationReportsOnceAndRetries() {
      let rig = LidRig()
      rig.failRegistration = true
      rig.saver.configure(active: true)
      rig.saver.configure(active: true)
      #expect(rig.saver.registrationFailed)
      #expect(rig.failures == [LidCloseScreenSaver.watchFailure])
      rig.failRegistration = false
      rig.saver.configure(active: true)
      #expect(!rig.saver.registrationFailed)
      rig.move(closed: true)
      #expect(rig.launches == 1)
    }

    @Test func resyncTakesANewBaselineWithoutLaunching() {
      let rig = LidRig()
      rig.saver.configure(active: true)
      rig.lid = true
      rig.saver.resync()
      rig.move(closed: true)
      #expect(rig.launches == 0)
      rig.lid = false
      rig.saver.resync()
      rig.move(closed: true)
      #expect(rig.launches == 1)
    }

    @Test func theRealLidSubscriptionRegistersAndTearsDown() {
      let events = LidEvents(changed: {})
      #expect(events.start())
      events.stop()
      events.stop()
      #expect(events.start())
    }

    @Test(arguments: [
      (
        "2026-12-23 12:48:19.282 sysadminctl[90106:43818666] screenLock delay is immediate",
        ScreenLockDelay.immediate
      ),
      (
        "2026-12-23 12:48:19.282 sysadminctl[90106:43818666] screenLock delay is 300 seconds",
        .seconds(300)
      ),
      (
        "2026-12-23 12:48:19.282 sysadminctl[90106:43818666] screenLock delay is 0 seconds",
        .immediate
      ),
      ("2026-12-23 12:48:19.282 sysadminctl[90106:43818666] screenLock is off", .off),
      (
        "2026-12-23 12:48:19.282 sysadminctl[90106:43818666] Unknown state for screenLock (-1)",
        .unknown
      ),
      ("2026-12-23 12:48:19.282 sysadminctl[90106:43818666]", .unknown),
      ("", .unknown),
    ])
    func parsesTheLockDelay(output: String, expected: ScreenLockDelay) {
      #expect(ScreenLockDelay.parse(output) == expected)
    }

    @Test(arguments: [
      (ScreenLockDelay.immediate, "Your Mac locks as soon as the screen saver starts."),
      (.seconds(1), "Your Mac stays unlocked for 1 second after the screen saver starts."),
      (.seconds(30), "Your Mac stays unlocked for 30 seconds after the screen saver starts."),
      (.seconds(60), "Your Mac stays unlocked for 1 minute after the screen saver starts."),
      (.seconds(300), "Your Mac stays unlocked for 5 minutes after the screen saver starts."),
      (.off, "Your Mac doesn't ask for a password after the screen saver starts."),
      (.unknown, "Couldn't read the lock delay. Check Lock Screen settings."),
    ])
    func describesTheLockDelay(delay: ScreenLockDelay, expected: String) {
      #expect(delay.detail == expected)
    }

    @Test func theSettingDefaultsOffAndRoundTrips() throws {
      let missing = try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8))
      #expect(!missing.closedLidScreenSaver)
      var settings = AppSettings()
      settings.closedLidScreenSaver = true
      let decoded = try JSONDecoder().decode(
        AppSettings.self, from: JSONEncoder().encode(settings))
      #expect(decoded.closedLidScreenSaver)
    }

    private func makeModel(_ fixture: LocalFixture, directory: URL, rig: LidRig) -> AppModel {
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() }, assertions: Quiet(),
        closedLid: fixture.controller())
      model.lidScreenSaver = rig.saver
      return model
    }

    @Test func theModelWatchesTheLidOnlyWhileOptedInAndArmed() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let rig = LidRig()
      let model = makeModel(await LocalFixture(), directory: directory, rig: rig)
      defer {
        model.shutdown()
        try? FileManager.default.removeItem(at: directory)
      }
      model.start(duration: 600)
      let id = try #require(model.engine.holds.first).id

      model.settings.closedLidScreenSaver = true
      #expect(rig.subscriptions == 0)
      model.settings.closedLidScreenSaver = false
      try await model.setClosedLid(id: id, enabled: true)
      #expect(model.closedLid.active)
      #expect(rig.subscriptions == 0)

      model.settings.closedLidScreenSaver = true
      #expect(rig.subscriptions == 1)
      let holds = model.engine.holds
      rig.move(closed: true)
      #expect(rig.launches == 1)
      #expect(model.engine.holds == holds)
      #expect(model.closedLid.active)

      model.settings.closedLidScreenSaver = false
      #expect(rig.cancels == 1)
      model.settings.closedLidScreenSaver = true
      #expect(rig.subscriptions == 2)

      try await model.setClosedLid(id: id, enabled: false)
      #expect(rig.cancels == 2)
      rig.lid = false
      rig.move(closed: true)
      #expect(rig.launches == 1)

      rig.lid = false
      try await model.setClosedLid(id: id, enabled: true)
      #expect(rig.subscriptions == 3)
      rig.lid = true
      model.systemDidWake()
      rig.move(closed: true)
      #expect(rig.launches == 1)

      model.shutdown()
      #expect(rig.cancels == 3)
      rig.lid = false
      rig.move(closed: true)
      #expect(rig.launches == 1)
    }

    @Test func theModelShowsBothFailures() async throws {
      let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
      let rig = LidRig()
      rig.failRegistration = true
      let model = makeModel(await LocalFixture(), directory: directory, rig: rig)
      defer {
        model.shutdown()
        try? FileManager.default.removeItem(at: directory)
      }
      model.start(duration: 600)
      let id = try #require(model.engine.holds.first).id
      model.settings.closedLidScreenSaver = true
      try await model.setClosedLid(id: id, enabled: true)
      #expect(model.message == LidCloseScreenSaver.watchFailure)

      rig.failRegistration = false
      rig.failLaunch = true
      model.settings.closedLidScreenSaver = true
      rig.move(closed: true)
      #expect(model.message == LidCloseScreenSaver.launchFailure)
    }
  }
#endif
