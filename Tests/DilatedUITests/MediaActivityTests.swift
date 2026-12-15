import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor private final class FakeMediaSource: MediaActivitySource {
  var usage: MediaUsage? = MediaUsage(cameraInUse: false, microphoneInUse: false)
  var changed: (() -> Void)?
  var starts = 0
  var stops = 0
  var reads = 0
  func start(changed: @escaping () -> Void) {
    starts += 1
    self.changed = changed
  }
  func stop() {
    stops += 1
    changed = nil
  }
  func read() -> MediaUsage? {
    reads += 1
    return usage
  }
}

@MainActor struct MediaActivityTests {
  @Test func monitorReadsMediaOnlyWhileARuleNeedsItAndSeesFakeChanges() {
    let source = FakeMediaSource()
    var notified = 0
    let monitor = TriggerMonitor(
      readPower: { .init() }, mediaSource: source, workspaceNotifications: NotificationCenter(),
      changed: { notified += 1 })
    defer { monitor.stop() }
    #expect(monitor.read().mediaUsage == nil && source.reads == 0)
    let rule = TriggerRule(name: "Call", criteria: [.mediaInUse(source: .either)])
    monitor.configure(rules: [rule])
    #expect(source.starts == 1 && monitor.pollingInterval == nil)
    #expect(!rule.matches(monitor.read(), now: Date()))
    source.usage = MediaUsage(cameraInUse: true, microphoneInUse: false)
    source.changed?()
    #expect(notified == 1)
    #expect(rule.matches(monitor.read(), now: Date()))
    source.usage = nil
    #expect(!rule.matches(monitor.read(), now: Date()))
    var paused = rule
    paused.pausedUntil = Date().addingTimeInterval(3_600)
    monitor.configure(rules: [paused])
    let reads = source.reads
    #expect(monitor.read().mediaUsage == nil && source.reads == reads && source.stops >= 1)
  }

  @Test func nativeReaderRegistersListenersOnStartOnceAndRemovesThemOnStop() {
    let native = NativeMediaActivity()
    defer { native.stop() }
    #expect(native.listenerCount == 0)
    native.start {}
    let registered = native.listenerCount
    #expect(registered > 0)
    native.start {}
    #expect(native.listenerCount == registered)
    native.stop()
    #expect(native.listenerCount == 0)
  }
}
