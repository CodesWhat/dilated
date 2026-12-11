import AppKit
import Foundation
import os

/// The idle choices for starting the screen saver while a hold keeps the display awake.
enum ScreenSaverIdle {
  static let choices = [1, 2, 5, 10, 15, 30, 60]
  static let defaultMinutes = 5
  static func normalized(_ minutes: Int) -> Int {
    choices.contains(minutes) ? minutes : defaultMinutes
  }
}

/// Starts the screen saver once when the user has been idle for the chosen time while a hold keeps the display awake.
/// A display-awake hold also stops macOS from starting the saver on idle. Locking is left to the system:
/// the Mac locks as the saver starts when "Require password after screen saver begins or display is turned
/// off" is on and set to "Immediately".
///
/// There's no polling. Each check schedules the next one for the time left until the threshold, so activity
/// only pushes the next check back. After a launch it checks once a minute (never longer than the
/// threshold, which is at least a minute) until it sees idle drop below the threshold, then launches again
/// the next time idle reaches it.
@MainActor final class ScreenSaverController {
  typealias Schedule = DriveAliveController.Schedule
  static let engineURL = URL(fileURLWithPath: "/System/Library/CoreServices/ScreenSaverEngine.app")
  static let lockScreenSettingsURL =
    "x-apple.systempreferences:com.apple.Lock-Screen-Settings.extension"
  static let recheckSeconds: TimeInterval = 60
  private nonisolated static let log = Logger(
    subsystem: "com.codeswhat.dilated", category: "ScreenSaver")

  private let readIdle: @MainActor () -> TimeInterval?
  /// Starts the saver. Calls `failed` if the system couldn't, so the next check tries again.
  private let launch: @MainActor (_ failed: @escaping @MainActor () -> Void) -> Void
  private let clock: @MainActor () -> TimeInterval
  private let isRunning: @MainActor () -> Bool
  private let schedule: Schedule
  private var enabled = false
  private var minutes = ScreenSaverIdle.defaultMinutes
  private var displayHeld = false
  private var launched = false
  /// Uptime and idle reading of the last successful check.
  private var lastRead: (uptime: TimeInterval, idle: TimeInterval)?
  private var stopped = false
  private var cancelTimer: (@MainActor () -> Void)?

  init(
    readIdle: @escaping @MainActor () -> TimeInterval? = { NativeActivityInputs.idleSeconds() },
    launch: @escaping @MainActor (_ failed: @escaping @MainActor () -> Void) -> Void = {
      ScreenSaverController.launchEngine(failed: $0)
    },
    clock: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    isRunning: @escaping @MainActor () -> Bool = { ScreenSaverController.engineIsRunning() },
    schedule: @escaping Schedule = { seconds, fire in
      let timer = Timer(timeInterval: seconds, repeats: false) { _ in
        MainActor.assumeIsolated { fire() }
      }
      timer.tolerance = min(5, seconds / 10)
      RunLoop.main.add(timer, forMode: .common)
      return { timer.invalidate() }
    }
  ) {
    self.readIdle = readIdle
    self.launch = launch
    self.clock = clock
    self.isRunning = isRunning
    self.schedule = schedule
  }

  /// True while a check is scheduled.
  var isArmed: Bool { cancelTimer != nil }

  /// Applies the setting and whether a hold is keeping the display awake. A hold that allows display sleep
  /// is not "held": macOS starts the saver itself then.
  func configure(enabled: Bool, minutes: Int, displayHeld: Bool) {
    let minutes = ScreenSaverIdle.normalized(minutes)
    let active = enabled && displayHeld
    guard
      enabled != self.enabled || minutes != self.minutes || displayHeld != self.displayHeld
        || (active && !isArmed && !stopped)
    else { return }
    self.enabled = enabled
    self.minutes = minutes
    self.displayHeld = displayHeld
    evaluate()
  }

  /// The uptime clock stops during sleep while the idle counter may not, so the last reading can't be
  /// compared with one taken after wake. Drops it and the launched flag. Call before anything on the
  /// wake path that can configure the saver, then `systemDidWake()` once.
  func resetForWake() {
    launched = false
    lastRead = nil
  }

  /// The single check after wake. A check that already ran since `resetForWake()` has set `launched`
  /// and `lastRead`, so this one can't request a second launch.
  func systemDidWake() { evaluate() }

  func stop() {
    stopped = true
    cancelTimer?()
    cancelTimer = nil
  }

  private var threshold: TimeInterval { TimeInterval(minutes) * 60 }

  private func arm(_ seconds: TimeInterval) {
    cancelTimer = schedule(max(1, seconds)) { [weak self] in
      guard let self else { return }
      self.cancelTimer = nil
      self.evaluate()
    }
  }

  private func evaluate() {
    cancelTimer?()
    cancelTimer = nil
    guard enabled, displayHeld, !stopped else { return }
    guard let idle = readIdle() else {
      arm(Self.recheckSeconds)
      return
    }
    // Idle grows one second per second, so uninterrupted it reads the last idle plus the time since.
    // Anything less means input arrived in between, even when idle is already back over the threshold.
    let uptime = clock()
    if launched, let lastRead, idle < lastRead.idle + (uptime - lastRead.uptime) - 1 {
      launched = false
    }
    lastRead = (uptime, idle)
    guard idle >= threshold else {
      launched = false
      arm(threshold - idle)
      return
    }
    if !launched {
      launched = true
      if !isRunning() {
        launch { [weak self] in self?.launched = false }
      }
    }
    arm(min(Self.recheckSeconds, threshold))
  }

  static func launchEngine(failed: @escaping @MainActor () -> Void) {
    let configuration = NSWorkspace.OpenConfiguration()
    NSWorkspace.shared.openApplication(at: engineURL, configuration: configuration) { _, error in
      if let error {
        log.error("Couldn't start the screen saver: \(error.localizedDescription)")
        Task { @MainActor in failed() }
      }
    }
  }

  static func engineIsRunning() -> Bool {
    !NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenSaver.Engine")
      .isEmpty
  }
}
