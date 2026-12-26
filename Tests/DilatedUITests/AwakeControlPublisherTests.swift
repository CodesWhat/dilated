import AppKit
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct AwakeControlPublisherTests {
  @Test func liveFactoryRejectsForeignHostsBeforeAccessingSharedContainer() {
    var accesses = 0
    let publisher = AwakeControlPublisher.live(
      bundleID: "foreign.app",
      makeStore: {
        accesses += 1
        return nil
      }, reload: {})
    #expect(publisher == nil)
    #expect(accesses == 0)
    #expect(
      AwakeControlPublisher.live(bundleID: "com.codeswhat.dilated", makeStore: { nil }, reload: {})
        == nil)
  }

  @Test func liveFactoryPublishesForBothDistributionChannels() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = AwakeControlStateStore(directory: directory)
    for bundleID in ["com.codeswhat.dilated", "com.codeswhat.dilated.appstore"] {
      var reloads = 0
      let publisher = try #require(
        AwakeControlPublisher.live(
          bundleID: bundleID, makeStore: { store }, reload: { reloads += 1 }))
      publisher.publish(.init())
      #expect(store.read()?.appPID == ProcessInfo.processInfo.processIdentifier)
      #expect(reloads == 1)
    }
  }

  @Test func publishesOnlyChangedStateAndRetainsStopPause() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = AwakeControlStateStore(directory: directory)
    var reloads = 0
    let publisher = AwakeControlPublisher(store: store, appPID: 42) { reloads += 1 }
    var engine = WakeEngine()
    publisher.publish(engine.snapshot)
    #expect(reloads == 1)
    publisher.publish(engine.snapshot)
    #expect(reloads == 1)
    _ = try engine.start(source: .manual, label: "Manual", duration: 60)
    publisher.publish(engine.snapshot)
    #expect(reloads == 2)
    #expect(store.read()?.isAwake(at: Date(), hostIsRunning: true) == true)
    engine.stopAll()
    publisher.publish(engine.snapshot)
    #expect(reloads == 3)
    #expect(store.read()?.automationPaused == true)
    #expect(store.read()?.isAwake(at: Date(), hostIsRunning: true) == false)
  }

  @Test func aRenewalThatMovesOnlyTheEndTimeLeavesTheControlAlone() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = AwakeControlStateStore(directory: directory)
    var both = 0
    var widgetOnly = 0
    let publisher = AwakeControlPublisher(
      store: store, appPID: 42, reloadWidget: { widgetOnly += 1 }, reload: { both += 1 })
    var engine = WakeEngine()
    let run = try engine.start(source: .runner, label: "build", duration: 30)
    publisher.publish(engine.snapshot)
    #expect(both == 1 && widgetOnly == 0)
    try engine.renew(id: run.id, duration: 30, now: Date().addingTimeInterval(10))
    publisher.publish(engine.snapshot)
    // The widget counts down to the lease's end, which moved.
    #expect(both == 1 && widgetOnly == 1)
    #expect(store.read()?.latestExpiry == engine.holds.first?.expiry)
    engine.stopAll()
    publisher.publish(engine.snapshot)
    #expect(both == 2 && widgetOnly == 1)
  }

  @Test func aRenewalBehindALaterOrEndlessHoldReloadsNothing() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = AwakeControlStateStore(directory: directory)
    for longer in [3600, nil] as [TimeInterval?] {
      var reloads = 0
      let publisher = AwakeControlPublisher(
        store: store, appPID: 42, reloadWidget: { reloads += 1 }, reload: { reloads += 1 })
      var engine = WakeEngine()
      _ = try engine.start(source: .manual, label: "Manual", duration: longer)
      let run = try engine.start(source: .runner, label: "build", duration: 30)
      publisher.publish(engine.snapshot)
      try engine.renew(id: run.id, duration: 30, now: Date().addingTimeInterval(10))
      publisher.publish(engine.snapshot)
      #expect(reloads == 1)
    }
  }

  @Test func aHoldFollowingALapsedOneReloadsTheControlToo() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var both = 0
    var widgetOnly = 0
    let publisher = AwakeControlPublisher(
      store: .init(directory: directory), appPID: 42, reloadWidget: { widgetOnly += 1 },
      reload: { both += 1 })
    var old = WakeEngine()
    _ = try old.start(
      source: .manual, label: "Old", duration: 60, now: Date().addingTimeInterval(-120))
    publisher.publish(old.snapshot)
    var new = WakeEngine()
    _ = try new.start(source: .manual, label: "New", duration: 60)
    publisher.publish(new.snapshot)
    #expect(both == 2 && widgetOnly == 0)
  }

  @Test func aHoldThatExpiresToNothingReloadsTheControl() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    var both = 0
    var widgetOnly = 0
    let publisher = AwakeControlPublisher(
      store: .init(directory: directory), appPID: 42, reloadWidget: { widgetOnly += 1 },
      reload: { both += 1 })
    let start = Date()
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Manual timer", duration: 60, now: start)
    publisher.publish(engine.snapshot, now: start)
    #expect(both == 1 && widgetOnly == 0)
    let later = start.addingTimeInterval(61)
    engine.tick(now: later)
    publisher.publish(engine.snapshot, now: later)
    #expect(both == 2 && widgetOnly == 0)
  }

  @Test func failedWriteCanRetryWithoutReloadingStaleState() throws {
    let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: file) }
    try Data().write(to: file)
    var reloads = 0
    let store = AwakeControlStateStore(directory: file)
    let publisher = AwakeControlPublisher(store: store, appPID: 42) { reloads += 1 }
    publisher.publish(.init())
    #expect(reloads == 0)
    try FileManager.default.removeItem(at: file)
    publisher.publish(.init())
    #expect(reloads == 1)
    #expect(store.read() != nil)
  }

  @Test func quittingClearsIndefiniteStateWithoutPausingAutomation() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = AwakeControlStateStore(directory: directory)
    let publisher = AwakeControlPublisher(store: store, appPID: 42, reload: {})
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Indefinite")
    publisher.publish(engine.snapshot)
    engine.quit()
    publisher.publish(engine.snapshot)
    #expect(store.read()?.hasIndefiniteHold == false)
    #expect(store.read()?.automationPaused == false)
  }

  @Test func reloadsTheControlAndTheWidget() {
    var control: [String] = []
    var widget: [String] = []
    AwakeControlPublisher.reloadSurfaces(
      control: { control.append($0) }, widget: { widget.append($0) })
    #expect(control == [AwakeControlStateStore.controlKind])
    #expect(widget == [AwakeControlStateStore.widgetKind])
    #expect(
      AwakeControlStateStore.widgetKind == AwakeControlStateStore.hostBundleID + ".awake-widget")
  }

  @Test func quitPublishesNeitherAwakeNorPausedAndNothingAfterwards() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = AwakeControlStateStore(directory: directory)
    var reloads = 0
    let publisher = AwakeControlPublisher(store: store, appPID: 42) { reloads += 1 }
    publisher.publish(.init(automationPaused: true))
    publisher.quit()
    #expect(reloads == 2)
    #expect(store.read() == AwakeControlState(snapshot: .init(), appPID: 42))
    publisher.publish(.init(automationPaused: true))
    publisher.quit()
    #expect(reloads == 2)
    #expect(store.read()?.automationPaused == false)
  }

  @Test func terminatingPublishesTheQuitState() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = AwakeControlStateStore(directory: directory)
    let delegate = ApplicationDelegate()
    delegate.awakeControlPublisher = AwakeControlPublisher(store: store, appPID: 42, reload: {})
    delegate.started = true
    delegate.awakeControlPublisher?.publish(.init(automationPaused: true))
    delegate.applicationWillTerminate(.init(name: NSApplication.willTerminateNotification))
    #expect(store.read()?.automationPaused == false)
  }
}
