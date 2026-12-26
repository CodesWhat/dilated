import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

@MainActor struct RunningApplicationsObservationTests {
  private final class Observation {
    var handler: (@MainActor () -> Void)?
    var starts = 0
    var stops = 0
    var observer: RunningApplicationsObserver {
      { [self] handler in
        starts += 1
        self.handler = handler
        return { [self] in
          stops += 1
          self.handler = nil
        }
      }
    }
  }

  private static let appRule = TriggerRule(
    name: "Menu bar app",
    criteria: [.application(bundleID: "com.example.menubar", frontmostOnly: false)])

  @Test func applicationCriterionRefreshesFromRunningApplicationsChange() {
    let observation = Observation()
    var changes = 0
    let monitor = TriggerMonitor(
      readPower: { .init() }, workspaceNotifications: NotificationCenter(),
      observeRunningApplications: observation.observer, scheduleChange: { _, work in work() },
      changed: { changes += 1 })
    defer { monitor.stop() }
    monitor.configure(rules: [Self.appRule])
    #expect(monitor.pollingInterval == nil)
    #expect(observation.starts == 1)
    #expect(changes == 0)
    observation.handler?()
    #expect(changes == 1)
  }

  @Test func observationIsSharedAcrossReconfigureAndRemovedWithTheLastApplicationRule() {
    let observation = Observation()
    let monitor = TriggerMonitor(
      readPower: { .init() }, workspaceNotifications: NotificationCenter(),
      observeRunningApplications: observation.observer, changed: {})
    defer { monitor.stop() }
    monitor.configure(rules: [Self.appRule])
    monitor.configure(rules: [Self.appRule])
    #expect(observation.starts == 1 && observation.stops == 0)
    var disabled = Self.appRule
    disabled.enabled = false
    monitor.configure(rules: [disabled])
    #expect(observation.stops == 1 && observation.handler == nil)
  }

  @Test func rulesWithoutAnApplicationCriterionNeverObserve() {
    let observation = Observation()
    let monitor = TriggerMonitor(
      readPower: { .init() }, workspaceNotifications: NotificationCenter(),
      observeRunningApplications: observation.observer, changed: {})
    defer { monitor.stop() }
    monitor.configure(rules: [TriggerRule(name: "Power", criteria: [.power(onBattery: false)])])
    #expect(observation.starts == 0)
  }

  @Test func stopRemovesTheObservation() {
    let observation = Observation()
    let monitor = TriggerMonitor(
      readPower: { .init() }, workspaceNotifications: NotificationCenter(),
      observeRunningApplications: observation.observer, changed: {})
    monitor.configure(rules: [Self.appRule])
    monitor.stop()
    #expect(observation.stops == 1)
  }

  @Test func workspaceObservationStartsAndCancels() {
    let cancel = observeWorkspaceRunningApplications {}
    cancel()
  }

  @Test func applicationCriterionSetsOnlyTheApplicationRequirement() {
    var expected = TriggerRequirements()
    expected.applications = true
    #expect(
      TriggerRequirements(criteria: [.application(bundleID: "a", frontmostOnly: true)]) == expected)
  }
}
