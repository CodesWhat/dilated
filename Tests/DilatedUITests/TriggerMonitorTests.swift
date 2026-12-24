#if !MAS_CHANNEL
  import AppKit
  import Darwin
  import DilatedCore
  import Foundation
  import Testing

  @testable import DilatedUI

  @MainActor struct TriggerMonitorTests {
    @Test func nativeProcessExitIsObservedAndNoZombieMatchesRemain() async throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sleep")
      process.arguments = ["120"]
      try process.run()
      defer {
        if process.isRunning {
          process.terminate()
          waitForExit(process)
        }
      }
      #expect(
        ProcessCatalog.read().contains { $0.id == process.processIdentifier && $0.name == "sleep" })
      var changes = 0
      let monitor = TriggerMonitor(readPower: { .init() }, changed: { changes += 1 })
      defer { monitor.stop() }
      monitor.configure(rules: [
        TriggerRule(name: "Sleep test", criteria: [.process(name: "/bin/sleep")])
      ])
      try await settle { monitor.read().processNames.contains("/bin/sleep") }
      #expect(monitor.read().processNames.contains("/bin/sleep"))
      changes = 0
      let exitsBefore = monitor.exitEventsHandled
      process.terminate()
      // The 5 second poll timer also calls `changed`, so wait on the exit watcher itself.
      try await settle { monitor.exitEventsHandled > exitsBefore }
      #expect(monitor.exitEventsHandled > exitsBefore)
      #expect(changes > 0)
      #expect(waitForExit(process), "The child did not exit.")
      #expect(!ProcessCatalog.read().contains { $0.id == process.processIdentifier })
    }

    private final class ScanProbe: @unchecked Sendable {
      private let lock = NSLock()
      private let gate = DispatchSemaphore(value: 0)
      private var _scans = 0
      private var _processes: [NativeProcess]
      init(_ processes: [NativeProcess]) { _processes = processes }
      var scans: Int { lock.withLock { _scans } }
      func set(_ processes: [NativeProcess]) { lock.withLock { _processes = processes } }
      func release() { gate.signal() }
      func scan() -> [NativeProcess] {
        lock.withLock { _scans += 1 }
        gate.wait()
        return lock.withLock { _processes }
      }
    }

    /// `pid` only seeds the identity. The process id is this test process, which stays alive, so the
    /// monitor's exit watcher never fires for a pid that doesn't exist.
    private static func fake(_ pid: Int32, _ name: String) -> NativeProcess {
      NativeProcess(
        id: getpid(), name: name, path: "/bin/\(name)",
        identity: ProcessIdentity(pid: pid, startedAtMicroseconds: UInt64(pid)))
    }

    private func settle(_ condition: @MainActor () -> Bool) async throws {
      if try await !stallTolerantWait(condition) {
        Issue.record("condition not met within 30 seconds")
      }
    }

    @Test func processScansCoalesceAndApplyResultsInOrder() async throws {
      let probe = ScanProbe([Self.fake(900_001, "make")])
      var changes = 0
      let monitor = TriggerMonitor(
        readPower: { .init() }, readProcesses: { probe.scan() },
        workspaceNotifications: NotificationCenter(), changed: { changes += 1 })
      defer { monitor.stop() }
      monitor.configure(rules: [TriggerRule(name: "Make", criteria: [.process(name: "make")])])
      #expect(monitor.read().processNames.isEmpty)
      try await settle { probe.scans == 1 }
      for _ in 0..<10 { _ = monitor.read() }
      #expect(probe.scans == 1)
      probe.release()
      try await settle { probe.scans == 2 }
      #expect(probe.scans == 2)
      probe.set([Self.fake(900_002, "make")])
      probe.release()
      try await settle { changes >= 2 }
      #expect(changes >= 2)
      #expect(monitor.read().processNames.contains("make"))
      probe.release()
      probe.release()
    }

    @Test func readInsideChangeNotificationDoesNotStartAScan() async throws {
      let probe = ScanProbe([Self.fake(900_004, "make")])
      var monitor: TriggerMonitor?
      var changes = 0
      var guardedCallbacks = 0
      // The 5 second poll timer can also fire `changed` and queue its own follow-up scan on a loaded
      // machine, so compare the started-scan count around the read itself instead of counting every scan.
      var scansStartedByRead = 0
      monitor = TriggerMonitor(
        readPower: { .init() }, readProcesses: { probe.scan() },
        workspaceNotifications: NotificationCenter(),
        changed: {
          changes += 1
          // Only callbacks fired while a scan result is applied are under test. The poll timer
          // calls `changed` too, and a read from that callback legitimately starts a scan.
          guard monitor?.applyingScan == true else { return }
          guardedCallbacks += 1
          let before = monitor?.scansStarted ?? 0
          _ = monitor?.read()
          scansStartedByRead += (monitor?.scansStarted ?? 0) - before
        })
      defer { monitor?.stop() }
      monitor?.configure(rules: [TriggerRule(name: "Make", criteria: [.process(name: "make")])])
      _ = monitor?.read()
      probe.release()
      try await settle { guardedCallbacks >= 1 }
      // `scansStartedByRead` is measured synchronously inside the callback, so no further wait is needed.
      #expect(guardedCallbacks >= 1)
      #expect(scansStartedByRead == 0)
      probe.release()
      probe.release()
    }

    @Test func unchangedProcessListDoesNotNotify() async throws {
      let probe = ScanProbe([Self.fake(900_003, "make")])
      // Count only callbacks fired while a scan result is applied. The 5 second poll timer calls
      // `changed` too, and on a loaded machine it can land inside the window below.
      var changes = 0
      var monitorRef: TriggerMonitor?
      let monitor = TriggerMonitor(
        readPower: { .init() }, readProcesses: { probe.scan() },
        workspaceNotifications: NotificationCenter(),
        changed: { if monitorRef?.applyingScan == true { changes += 1 } })
      monitorRef = monitor
      defer { monitor.stop() }
      monitor.configure(rules: [TriggerRule(name: "Make", criteria: [.process(name: "make")])])
      _ = monitor.read()
      probe.release()
      try await settle { changes == 1 }
      _ = monitor.read()
      try await settle { probe.scans == 2 }
      let before = changes
      let appliedBefore = monitor.scansApplied
      probe.release()
      try await settle { monitor.scansApplied > appliedBefore }
      #expect(monitor.scansApplied > appliedBefore)
      #expect(changes == before)
      let input = monitor.read()
      #expect(input.processNames.contains("make") && input.processNames.contains("/bin/make"))
      probe.release()
    }

    @Test func execInPlaceNameChangeNotifies() async throws {
      let identity = ProcessIdentity(pid: 900_010, startedAtMicroseconds: 1)
      func record(_ name: String) -> NativeProcess {
        NativeProcess(id: getpid(), name: name, path: "/bin/\(name)", identity: identity)
      }
      let probe = ScanProbe([record("make")])
      // Count only scan-result callbacks so the 5 second poll can't satisfy the assertion.
      var changes = 0
      var monitorRef: TriggerMonitor?
      let monitor = TriggerMonitor(
        readPower: { .init() }, readProcesses: { probe.scan() },
        workspaceNotifications: NotificationCenter(),
        changed: { if monitorRef?.applyingScan == true { changes += 1 } })
      monitorRef = monitor
      defer { monitor.stop() }
      monitor.configure(rules: [TriggerRule(name: "Make", criteria: [.process(name: "make")])])
      _ = monitor.read()
      probe.release()
      try await settle { changes == 1 }
      _ = monitor.read()
      try await settle { probe.scans == 2 }
      let before = changes
      probe.set([record("ninja")])
      probe.release()
      try await settle { changes > before }
      #expect(changes > before)
      probe.release()
    }

    @Test func processExitDropsThePidAndDoesNotStormCallbacks() async throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sleep")
      process.arguments = ["120"]
      try process.run()
      defer {
        if process.isRunning {
          process.terminate()
          waitForExit(process)
        }
      }
      let pid = process.processIdentifier
      var changes = 0
      let monitor = TriggerMonitor(
        readPower: { .init() }, readProcesses: { ProcessCatalog.read().filter { $0.id == pid } },
        workspaceNotifications: NotificationCenter(), installNetworkCallback: { _ in },
        changed: { changes += 1 })
      defer { monitor.stop() }
      monitor.configure(rules: [TriggerRule(name: "Sleep", criteria: [.process(name: "sleep")])])
      try await settle { monitor.read().processNames.contains("sleep") }
      #expect(monitor.read().processNames.contains("sleep"))
      changes = 0
      process.terminate()
      waitForExit(process)
      try await settle { !monitor.read().processNames.contains("sleep") }
      try await Task.sleep(for: .milliseconds(500))
      #expect(!monitor.read().processInstances.contains { $0.pid == pid })
      #expect(!monitor.read().processNames.contains("sleep"))
      #expect(changes <= 6, "exit callbacks stormed: \(changes)")
    }

    /// Reads and reconciles on every change, as the app does.
    @MainActor private final class Automation {
      let rule = TriggerRule(name: "No make", criteria: [.not(.process(name: "make"))])
      var monitor: TriggerMonitor?
      var evaluator = TriggerEvaluator()
      var engine = WakeEngine(now: Date())
      func evaluate() {
        guard let monitor else { return }
        evaluator.reconcile(rules: [rule], inputs: monitor.read(), engine: &engine)
      }
    }

    enum AfterWake: CaseIterable {
      case stillAbsent, running, failed
    }

    /// The poll timer and system notifications also call `changed`, so scans start at any time and
    /// scan numbers aren't fixed. `scanInFlight` forces one that began before the wake.
    @Test(arguments: AfterWake.allCases, [false, true])
    func aHeldNegatedRuleSurvivesTheScanAfterAWake(_ after: AfterWake, scanInFlight: Bool)
      async throws
    {
      let probe = ScanProbe([Self.fake(900_020, "bash")])
      let workspace = NotificationCenter()
      let automation = Automation()
      let monitor = TriggerMonitor(
        readPower: { .init() }, readProcesses: { probe.scan() },
        workspaceNotifications: workspace, changed: { automation.evaluate() })
      automation.monitor = monitor
      defer {
        monitor.stop()
        for _ in 0..<4 { probe.release() }
      }
      monitor.configure(rules: [automation.rule])
      #expect(monitor.read().processesPending)
      probe.release()
      try await settle { automation.engine.holds.count == 1 }
      let held = automation.engine.holds.map(\.id)
      #expect(!monitor.read().processesPending)
      // The read above started another scan. Let it finish, then start one more if it has to be
      // running across the wake.
      try await settle { probe.scans >= 2 }
      probe.release()
      try await settle { monitor.scansApplied >= 2 }
      if scanInFlight { _ = monitor.read() }

      workspace.post(name: NSWorkspace.didWakeNotification, object: nil)
      try await settle { monitor.read().processesPending }
      #expect(monitor.read().processesPending)
      automation.evaluate()
      #expect(automation.engine.holds.map(\.id) == held)
      switch after {
      case .stillAbsent: break
      case .running: probe.set([Self.fake(900_021, "make")])
      case .failed: probe.set([])
      }
      // Any number of older scans can come back first, so release until a current one has.
      try await settle {
        probe.release()
        return !monitor.read().processesPending
      }
      #expect(!monitor.read().processesPending)
      automation.evaluate()
      if after == .stillAbsent {
        #expect(automation.engine.holds.map(\.id) == held)
        #expect(automation.engine.takeHistoryEvents().count == 1)
      } else {
        #expect(automation.engine.holds.isEmpty)
        #expect(automation.engine.takeHistoryEvents().count == 2)
      }
    }

    @Test func pickerListSortsByNaturalNameThenPid() {
      func native(_ id: Int32, _ name: String) -> NativeProcess {
        NativeProcess(
          id: id, name: name, path: "",
          identity: ProcessIdentity(pid: id, startedAtMicroseconds: 1))
      }
      let sorted = ProcessCatalog.pickerList([
        native(5, "b"), native(9, "a10"), native(3, "a9"), native(7, "a"), native(2, "a"),
      ])
      #expect(sorted.map(\.id) == [2, 7, 3, 9, 5])
    }

    @Test func pickerListContainsLiveProcessWithItsCatalogIdentity() throws {
      let process = Process()
      process.executableURL = URL(fileURLWithPath: "/bin/sleep")
      process.arguments = ["15"]
      try process.run()
      defer {
        if process.isRunning {
          process.terminate()
          waitForExit(process)
        }
      }
      let pid = process.processIdentifier
      let identity = try #require(ProcessCatalog.read().first { $0.id == pid }?.identity)
      #expect(ProcessCatalog.pickerList().contains { $0.identity == identity })
    }
  }
#endif
