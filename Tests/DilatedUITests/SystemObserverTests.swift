import AppKit
import Carbon.HIToolbox
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct SystemObserverTests {
  @Test func systemSleepStopsHolds() {
    let rig = Rig { $0.stopOnSystemSleep = true }
    defer { rig.close() }
    rig.model.start(duration: 60)
    rig.postWorkspace(NSWorkspace.willSleepNotification)
    #expect(rig.model.engine.holds.isEmpty)
    #expect(rig.model.engine.automationPaused)
  }

  @Test func userSwitchStopsHolds() {
    let rig = Rig { $0.stopOnUserSwitch = true }
    defer { rig.close() }
    rig.model.start(duration: 60)
    rig.postWorkspace(NSWorkspace.sessionDidResignActiveNotification)
    #expect(rig.model.engine.holds.isEmpty)
    #expect(rig.model.engine.automationPaused)
  }

  @Test func userReturnRestoresHolds() {
    let rig = Rig {
      $0.stopOnUserSwitch = true
      $0.resumeOnUserReturn = true
    }
    defer { rig.close() }
    rig.model.start(duration: 60)
    let held = rig.model.engine.holds
    rig.postWorkspace(NSWorkspace.sessionDidResignActiveNotification)
    #expect(rig.model.engine.holds.isEmpty)
    rig.postWorkspace(NSWorkspace.sessionDidBecomeActiveNotification)
    #expect(rig.model.engine.holds == held)
    #expect(!rig.model.engine.automationPaused)
  }

  @Test func screenLockStopsHolds() {
    let rig = Rig { $0.stopOnScreenLock = true }
    defer { rig.close() }
    rig.model.start(duration: 60)
    rig.distributed.post(name: .init("com.apple.screenIsLocked"), object: nil)
    #expect(rig.model.engine.holds.isEmpty)
    #expect(rig.model.engine.automationPaused)
  }

  @Test func screensSleepingTurnsTheMouseJigglerOff() {
    let rig = Rig()
    defer { rig.close() }
    rig.model.mouseJiggler = MouseJiggler(
      hasPermission: { true }, idleSeconds: { 0 }, cursor: { nil })
    rig.model.start(duration: 120)
    rig.model.setMouseJiggler(true)
    #expect(rig.model.mouseJigglerEnabled)
    rig.postWorkspace(NSWorkspace.screensDidSleepNotification)
    #expect(!rig.model.mouseJigglerEnabled)
    #expect(rig.model.engine.holds.count == 1)
  }

  @Test(arguments: [false, true])
  func wakeRefreshesAndStartsOnlyWhenEnabled(startAfterWake: Bool) {
    let rig = Rig {
      $0.startAfterWake = startAfterWake
      $0.powerHistoryEnabled = true
    }
    defer { rig.close() }
    let reads = rig.powerReads
    rig.postWorkspace(NSWorkspace.didWakeNotification)
    #expect(rig.powerReads > reads)
    #expect(rig.model.history.powerEvents.map(\.kind) == [.wake])
    #expect(rig.model.engine.holds.map(\.label) == (startAfterWake ? ["After wake"] : []))
  }

  @Test func powerStateChangesRefreshPower() {
    let rig = Rig()
    defer { rig.close() }
    let reads = rig.powerReads
    rig.app.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
    #expect(rig.powerReads > reads)
  }

  @Test(arguments: [Notification.Name.NSSystemClockDidChange, .NSSystemTimeZoneDidChange])
  func clockChangesTick(name: Notification.Name) {
    let rig = Rig()
    defer { rig.close() }
    var changes = 0
    rig.model.onChange = { changes += 1 }
    let before = rig.model.now
    rig.app.post(name: name, object: nil)
    #expect(changes > 0)
    #expect(rig.model.now != before)
  }

  @Test func becomingActiveRefreshesTheClosedLidPermission() async throws {
    let rig = Rig()
    defer { rig.close() }
    var changes = 0
    rig.model.onChange = { changes += 1 }
    rig.app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    #expect(try await stallTolerantWait { changes > 0 })
  }

  @Test func anIsolatedRunIgnoresBecomingActive() async throws {
    let rig = Rig(isolated: true)
    defer { rig.close() }
    var changes = 0
    rig.model.onChange = { changes += 1 }
    rig.app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    // A busy Mac can't fail this: it checks that nothing happened.
    #expect(try await !stallTolerantWait(budget: .milliseconds(500)) { changes > 0 })
  }

  @Test func nothingIsObservedAfterTerminating() {
    let rig = Rig { $0.startAfterWake = true }
    defer { rig.close() }
    rig.delegate.started = true
    rig.delegate.applicationWillTerminate(
      .init(name: NSApplication.willTerminateNotification))
    // Power is read even by a model that has shut down, so a live observer would show here.
    let reads = rig.powerReads
    rig.app.post(name: .NSProcessInfoPowerStateDidChange, object: nil)
    rig.postWorkspace(NSWorkspace.didWakeNotification)
    #expect(rig.powerReads == reads)
    #expect(rig.applications.stops == 1 && rig.applications.handler == nil)
  }

  /// The running applications list rather than the quit notification, which skips the menu bar and
  /// background apps that most often hold a shortcut.
  enum Retry: CaseIterable { case becomingActive, runningApplicationsChange }

  private func shortcut(_ key: Int, _ name: String) -> AwakeShortcut {
    .init(keyCode: key, modifiers: cmdKey | controlKey, keyName: name)
  }

  /// A rig whose F19 and F20 shortcuts were both refused, with the warning showing.
  private func refusedRig(_ registrar: ShortcutRegistrarFixture) -> Rig {
    let first = shortcut(kVK_F19, "F19")
    let second = shortcut(kVK_F20, "F20")
    let rig = Rig { $0.shortcuts = [.toggle: first, .stop: second] }
    registrar.reject = [first.chord, second.chord]
    rig.delegate.shortcutBindings = ShortcutBindings(registrar: registrar)
    rig.delegate.refreshShortcuts()
    return rig
  }

  private func post(_ retry: Retry, to rig: Rig) {
    switch retry {
    case .becomingActive:
      rig.app.post(name: NSApplication.didBecomeActiveNotification, object: nil)
    case .runningApplicationsChange:
      rig.applications.handler?()
    }
  }

  @Test(arguments: Retry.allCases)
  func aRefusedShortcutIsTriedAgainAndItsWarningKeptCurrent(_ retry: Retry) {
    let registrar = ShortcutRegistrarFixture()
    let rig = refusedRig(registrar)
    defer { rig.close() }
    let first = shortcut(kVK_F19, "F19")
    let second = shortcut(kVK_F20, "F20")
    let names = [first.displayName, second.displayName].formatted(.list(type: .and))
    #expect(rig.model.message == "\(names) are unavailable.")
    var changes = 0
    rig.model.onChange = { changes += 1 }

    registrar.reject = [first.chord]
    post(retry, to: rig)
    #expect(Set(registrar.active.keys) == [second.chord])
    #expect(
      rig.model.message == "\(first.displayName) is unavailable. Your other shortcuts still work.")
    #expect(changes > 0)

    registrar.reject = []
    changes = 0
    post(retry, to: rig)
    #expect(Set(registrar.active.keys) == [first.chord, second.chord])
    #expect(rig.model.message == nil)
    #expect(changes > 0)
  }

  @Test(arguments: Retry.allCases)
  func aRetryLeavesAnotherMessageAlone(_ retry: Retry) {
    let registrar = ShortcutRegistrarFixture()
    let rig = refusedRig(registrar)
    defer { rig.close() }
    rig.model.message = "Something else"
    registrar.reject = []
    post(retry, to: rig)
    #expect(registrar.active.count == 2)
    #expect(rig.model.message == "Something else")
  }

  @Test(arguments: Retry.allCases, [false, true])
  func nothingIsRegisteredWhileAShortcutIsBeingRecorded(_ retry: Retry, suspended: Bool) {
    let registrar = ShortcutRegistrarFixture()
    let rig = refusedRig(registrar)
    defer { rig.close() }
    registrar.reject = []
    rig.model.shortcutRecording = true
    // The app's change notification suspends the bindings; the retry must hold back either way.
    if suspended { rig.delegate.refreshShortcuts() }
    let registrations = registrar.registrationCount
    post(retry, to: rig)
    #expect(registrar.registrationCount == registrations)
    #expect(registrar.active.isEmpty)
  }

  @Test func theToggleShortcutStartsThenStops() {
    let rig = Rig()
    defer { rig.close() }
    rig.delegate.performShortcut(.toggle)
    #expect(rig.model.engine.holds.count == 1)
    rig.delegate.performShortcut(.toggle)
    #expect(rig.model.engine.holds.isEmpty)
  }

  @Test func theStartDefaultShortcutUsesTheDefaultDurationAndNeverStops() throws {
    let rig = Rig { $0.defaultMinutes = 5 }
    defer { rig.close() }
    rig.delegate.performShortcut(.startDefault)
    let hold = try #require(rig.model.engine.holds.first)
    #expect(try abs(#require(hold.expiry).timeIntervalSince(hold.createdAt) - 300) < 1)
    rig.delegate.performShortcut(.startDefault)
    #expect(!rig.model.engine.holds.isEmpty)
  }

  @Test func theStopShortcutStopsAllAndPausesAutomation() {
    let rig = Rig()
    defer { rig.close() }
    rig.delegate.performShortcut(.stop)
    #expect(rig.model.engine.holds.isEmpty)
    #expect(rig.model.engine.automationPaused)
    rig.model.start(duration: 60)
    rig.model.start(duration: 120)
    rig.delegate.performShortcut(.stop)
    #expect(rig.model.engine.holds.isEmpty)
  }

  @Test(arguments: [(ShortcutAction.start15, 900.0), (.start60, 3600.0)])
  func timedShortcutsStartTheirDuration(action: ShortcutAction, seconds: TimeInterval) throws {
    let rig = Rig()
    defer { rig.close() }
    rig.delegate.performShortcut(action)
    let hold = try #require(rig.model.engine.holds.first)
    #expect(rig.model.engine.holds.count == 1)
    #expect(try abs(#require(hold.expiry).timeIntervalSince(hold.createdAt) - seconds) < 1)
  }

  @Test func theDisplayShortcutTogglesDisplaySleep() {
    let rig = Rig()
    defer { rig.close() }
    rig.model.start(duration: 60)
    let awake = rig.model.engine.desiredState.displayAwake
    rig.delegate.performShortcut(.toggleDisplay)
    #expect(rig.model.engine.desiredState.displayAwake == !awake)
    #expect(rig.model.engine.holds.count == 1)
    rig.delegate.performShortcut(.toggleDisplay)
    #expect(rig.model.engine.desiredState.displayAwake == awake)
  }
}

/// A delegate observing private notification centers on behalf of a model that touches nothing real.
@MainActor private final class Rig {
  let delegate = ApplicationDelegate()
  let app = NotificationCenter()
  let workspace = NotificationCenter()
  let distributed = NotificationCenter()
  let applications = ApplicationsList()
  let model: AppModel
  private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
    UUID().uuidString)
  private let reads = ReadCount()
  var powerReads: Int { reads.value }

  init(isolated: Bool = false, _ configure: (inout AppSettings) -> Void = { _ in }) {
    let reads = reads
    model = AppModel(
      endpoint: .init(stateDirectory: directory),
      power: {
        reads.value += 1
        return .init()
      },
      assertions: QuietAssertions(), closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory), closedLidPermission: readyPermissionModel(),
      requestSleep: {}, thermalCenter: NotificationCenter())
    configure(&model.settings)
    delegate.model = model
    delegate.observeSystem(
      model, isolated: isolated, app: app, workspace: workspace, distributed: distributed,
      observeRunningApplications: applications.observer)
  }

  func postWorkspace(_ name: Notification.Name) {
    workspace.post(name: name, object: nil)
  }

  func close() {
    model.shutdown()
    try? FileManager.default.removeItem(at: directory)
  }
}

/// The running applications list, changed by hand.
@MainActor private final class ApplicationsList {
  var handler: (@MainActor () -> Void)?
  var stops = 0
  var observer: RunningApplicationsObserver {
    { [self] handler in
      self.handler = handler
      return { [self] in
        stops += 1
        self.handler = nil
      }
    }
  }
}

private final class ReadCount {
  var value = 0
}

@MainActor private final class QuietAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}
