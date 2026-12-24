#if !MAS_CHANNEL
  import DilatedCore
  import Foundation
  import Testing

  @testable import DilatedUI

  /// Runs the real `dilated` executable, built next to the test bundle. The watchdog waits on a
  /// stand-in "app" (a `sleep` child) and is killed before that child, so it never reaches sudo.
  private final class BundleAnchor {}

  struct ClosedLidWatchdogSpawnerTests {
    private static var executable: URL? {
      Bundle(for: BundleAnchor.self).bundleURL.deletingLastPathComponent()
        .appendingPathComponent("dilated")
    }

    private struct Fixture {
      let app: Process
      let launch: ClosedLidWatchdogLaunch

      init() throws {
        app = Process()
        app.executableURL = URL(fileURLWithPath: "/bin/sleep")
        // Long enough that no stall lets it exit first, which would send the watchdog to sudo.
        app.arguments = ["300"]
        // Never inherit the test runner's output pipe, or an orphan holds CI's log open.
        app.standardOutput = FileHandle.nullDevice
        app.standardError = FileHandle.nullDevice
        try app.run()
        do {
          let start = try #require(ProcessStartTime.micros(pid: app.processIdentifier))
          let store = ClosedLidMarkerStore(
            directory: FileManager.default.temporaryDirectory.appendingPathComponent(
              "lid-spawn-\(UUID().uuidString)"))
          let generation = UUID()
          try store.write(
            ClosedLidSessionMarker(
              pid: app.processIdentifier, processStartMicros: start, generation: generation,
              enabledAt: Date()))
          launch = ClosedLidWatchdogLaunch(
            pid: app.processIdentifier, marker: store.file, generation: generation)
        } catch {
          kill(app.processIdentifier, SIGKILL)
          throw error
        }
      }

      func cleanUp(watchdog: pid_t?) {
        if let watchdog { kill(watchdog, SIGKILL) }
        // The marker goes first: a watchdog this test lost track of then has nothing to revert.
        try? FileManager.default.removeItem(at: launch.marker.deletingLastPathComponent())
        if app.isRunning { kill(app.processIdentifier, SIGKILL) }
      }
    }

    @Test func theWatchdogRunsInItsOwnSession() throws {
      let executable = try #require(Self.executable)
      let fixture = try Fixture()
      var watchdog: pid_t?
      defer { fixture.cleanUp(watchdog: watchdog) }
      watchdog = try ClosedLidWatchdogSpawner.spawn(fixture.launch, executable: executable)
      let child = try #require(watchdog)
      #expect(getsid(child) != getsid(0))
      #expect(getsid(child) == child)
    }

    @Test func theWatchdogDoesNotHoldTheAppsPipesOpen() throws {
      let executable = try #require(Self.executable)
      let fixture = try Fixture()
      var watchdog: pid_t?
      defer { fixture.cleanUp(watchdog: watchdog) }
      let pipe = Pipe()
      // Its own record, so a parallel test's spawn doesn't replace and stop this one.
      watchdog = try ClosedLidWatchdogSpawner.spawn(
        fixture.launch, executable: executable, current: ClosedLidWatchdogSpawner.Current())
      let child = try #require(watchdog)
      try pipe.fileHandleForWriting.close()
      // Bounded, so an inherited write end fails the test instead of blocking its thread. The limit
      // allows for a child of a parallel test that is still between fork and exec.
      var end = pollfd(
        fd: pipe.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
      #expect(poll(&end, 1, 5_000) == 1)
      #expect(end.revents & Int16(POLLHUP) != 0)
      #expect(kill(child, 0) == 0)
    }

    @Test func theWatchdogSurvivesItsSpawnerDying() async throws {
      let executable = try #require(Self.executable)
      let fixture = try Fixture()
      var watchdog: pid_t?
      defer { fixture.cleanUp(watchdog: watchdog) }
      // Stand-in for the app: an intermediate that starts the watchdog in a new session (the
      // posix_spawn SETSID flag has no perl equivalent, so setsid() before exec), then gets killed.
      let intermediate = Process()
      let output = Pipe()
      intermediate.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
      intermediate.arguments =
        [
          "-MPOSIX", "-e",
          "my $p = fork; if (!$p) { POSIX::setsid(); exec @ARGV } print \"$p\\n\"; $| = 1; sleep 300",
          executable.path,
        ] + ClosedLidWatchdogCommand.arguments(for: fixture.launch)
      intermediate.standardOutput = output
      intermediate.standardError = FileHandle.nullDevice
      try intermediate.run()
      defer { if intermediate.isRunning { kill(intermediate.processIdentifier, SIGKILL) } }
      let line = String(
        decoding: output.fileHandleForReading.availableData, as: UTF8.self)
      let child = try #require(pid_t(line.trimmingCharacters(in: .whitespacesAndNewlines)))
      watchdog = child
      kill(intermediate.processIdentifier, SIGKILL)
      for _ in 0..<500 where intermediate.isRunning { try await Task.sleep(for: .milliseconds(10)) }
      try await Task.sleep(for: .milliseconds(600))
      #expect(kill(child, 0) == 0)
      #expect(ProcessStartTime.micros(pid: child) != nil)
    }

    @Test func aNewGenerationReplacesTheOldWatchdog() async throws {
      let executable = try #require(Self.executable)
      var older: pid_t?
      var newer: pid_t?
      let first = try Fixture()
      defer { first.cleanUp(watchdog: older) }
      let second = try Fixture()
      defer { second.cleanUp(watchdog: newer) }
      let current = ClosedLidWatchdogSpawner.Current()
      older = try ClosedLidWatchdogSpawner.spawn(
        first.launch, executable: executable, current: current)
      newer = try ClosedLidWatchdogSpawner.spawn(
        second.launch, executable: executable, current: current)
      let oldPID = try #require(older)
      let newPID = try #require(newer)
      #expect(oldPID != newPID)
      // The replaced watchdog is signalled and reaped; exactly one stays.
      for _ in 0..<200 where ProcessStartTime.micros(pid: oldPID) != nil {
        try await Task.sleep(for: .milliseconds(10))
      }
      #expect(ProcessStartTime.micros(pid: oldPID) == nil)
      #expect(ProcessStartTime.micros(pid: newPID) != nil)
      #expect(current.running == newPID)
    }

    @Test func aMissingExecutableIsRefused() {
      #expect(throws: WatchdogSpawnError.self) {
        try ClosedLidWatchdogSpawner.spawn(
          ClosedLidWatchdogLaunch(
            pid: 1, marker: URL(fileURLWithPath: "/tmp/none.json"), generation: UUID()),
          executable: URL(fileURLWithPath: "/nonexistent/dilated"))
      }
    }
  }
#endif
