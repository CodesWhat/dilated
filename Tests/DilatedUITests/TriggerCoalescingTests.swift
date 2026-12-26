import AppKit
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct TriggerCoalescingTests {
  @MainActor private final class Fixture {
    let workspace = NotificationCenter()
    var applicationsChanged: (@MainActor () -> Void)?
    var scheduled: [(delay: TimeInterval, work: @MainActor () -> Void)] = []
    var changes = 0
    var duringChange: (@MainActor () -> Void)?
    lazy var monitor = TriggerMonitor(
      readPower: { .init() }, workspaceNotifications: workspace,
      observeRunningApplications: {
        self.applicationsChanged = $0
        return {}
      }, installNetworkCallback: { _ in },
      scheduleChange: { self.scheduled.append(($0, $1)) },
      changed: {
        self.changes += 1
        let action = self.duringChange
        self.duringChange = nil
        action?()
      })

    init() {
      monitor.configure(rules: [
        TriggerRule(
          name: "App", criteria: [.application(bundleID: "com.example.app", frontmostOnly: false)])
      ])
    }

    func launchApp() {
      workspace.post(name: NSWorkspace.didLaunchApplicationNotification, object: nil)
      workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
      applicationsChanged?()
    }

    func runScheduled() {
      let pending = scheduled
      scheduled = []
      for item in pending { item.work() }
    }
  }

  @Test func oneAppLaunchIsOneEvaluation() {
    let fixture = Fixture()
    defer { fixture.monitor.stop() }
    fixture.launchApp()
    #expect(fixture.changes == 0)
    #expect(fixture.scheduled.map(\.delay) == [TriggerMonitor.coalescingDelay])
    #expect(TriggerMonitor.coalescingDelay <= 0.1)
    fixture.runScheduled()
    #expect(fixture.changes == 1)
  }

  @Test func aChangeDuringOrAfterAnEvaluationGetsItsOwn() {
    let fixture = Fixture()
    defer { fixture.monitor.stop() }
    fixture.duringChange = { fixture.launchApp() }
    fixture.launchApp()
    fixture.runScheduled()
    #expect(fixture.changes == 1 && fixture.scheduled.count == 1)
    fixture.runScheduled()
    #expect(fixture.changes == 2 && fixture.scheduled.isEmpty)
    fixture.launchApp()
    fixture.runScheduled()
    #expect(fixture.changes == 3)
  }

  @Test func flushingRunsAPendingChangeOnce() {
    let fixture = Fixture()
    defer { fixture.monitor.stop() }
    fixture.monitor.flushPendingChange()
    #expect(fixture.changes == 0)
    fixture.launchApp()
    fixture.monitor.flushPendingChange()
    #expect(fixture.changes == 1)
    fixture.runScheduled()
    #expect(fixture.changes == 1)
  }

  @Test func stoppingDropsAPendingChange() {
    let fixture = Fixture()
    fixture.launchApp()
    fixture.monitor.stop()
    fixture.runScheduled()
    #expect(fixture.changes == 0)
  }

  @Test func aPendingChangeDoesNotKeepTheMonitorAlive() {
    let workspace = NotificationCenter()
    var scheduled: [@MainActor () -> Void] = []
    var changes = 0
    weak var released: TriggerMonitor?
    do {
      let monitor = TriggerMonitor(
        readPower: { .init() }, workspaceNotifications: workspace,
        installNetworkCallback: { _ in }, scheduleChange: { scheduled.append($1) },
        changed: { changes += 1 })
      released = monitor
      workspace.post(name: NSWorkspace.didMountNotification, object: nil)
    }
    #expect(released == nil && scheduled.count == 1)
    scheduled.first?()
    #expect(changes == 0)
  }

  @Test func theDefaultSchedulerRunsOnTheMainRunLoop() async throws {
    let workspace = NotificationCenter()
    var changes = 0
    let monitor = TriggerMonitor(
      readPower: { .init() }, workspaceNotifications: workspace,
      installNetworkCallback: { _ in }, changed: { changes += 1 })
    defer { monitor.stop() }
    workspace.post(name: NSWorkspace.didMountNotification, object: nil)
    workspace.post(name: NSWorkspace.didUnmountNotification, object: nil)
    #expect(changes == 0)
    #expect(try await stallTolerantWait { changes == 1 })
    #expect(changes == 1)
  }
}
