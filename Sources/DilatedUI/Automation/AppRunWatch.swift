import AppKit
import Foundation

/// One running application as the menu and the watch see it.
struct RunningApp {
  let pid: pid_t
  let name: String
  let bundleID: String?
  let isRegular: Bool
  let isFrontmost: Bool
  var icon: NSImage?

  /// Regular apps only, the frontmost first and the rest by name, capped, without Dilated itself.
  static func menuList(
    _ apps: [RunningApp], limit: Int = 12,
    ownPID: pid_t = ProcessInfo.processInfo.processIdentifier,
    ownBundleID: String? = Bundle.main.bundleIdentifier
  ) -> [RunningApp] {
    let candidates = apps.filter {
      $0.isRegular && !$0.name.isEmpty && $0.pid != ownPID
        && !($0.bundleID != nil && $0.bundleID == ownBundleID)
    }
    let ordered = candidates.sorted {
      if $0.isFrontmost != $1.isFrontmost { return $0.isFrontmost }
      let order = $0.name.localizedCaseInsensitiveCompare($1.name)
      return order == .orderedSame ? $0.pid < $1.pid : order == .orderedAscending
    }
    return Array(ordered.prefix(limit))
  }
}

/// The running-app list and termination events, injectable so tests don't depend on real apps.
@MainActor struct RunningAppSource {
  var list: () -> [RunningApp]
  var isRunning: (pid_t) -> Bool
  /// Registers a handler for one process quitting and returns the call that removes it.
  var observeTermination: (pid_t, @escaping @MainActor @Sendable (pid_t) -> Void) -> () -> Void

  static let live = RunningAppSource(
    list: {
      let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
      return NSWorkspace.shared.runningApplications.compactMap { app in
        guard !app.isTerminated, let name = app.localizedName else { return nil }
        return RunningApp(
          pid: app.processIdentifier, name: name, bundleID: app.bundleIdentifier,
          isRegular: app.activationPolicy == .regular,
          isFrontmost: app.processIdentifier == frontmost, icon: app.icon)
      }
    },
    isRunning: { pid in
      NSRunningApplication(processIdentifier: pid).map { !$0.isTerminated } ?? false
    },
    observeTermination: { pid, handler in
      // Not the workspace's termination notification: an app that hid its Dock icon first never
      // sends one.
      let exit = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
      exit.setEventHandler {
        exit.cancel()
        MainActor.assumeIsolated { handler(pid) }
      }
      exit.resume()
      return { exit.cancel() }
    })
}

/// Ends one hold when one application quits. Watches only its own pid.
@MainActor final class AppRunWatch {
  let pid: pid_t
  private let source: RunningAppSource
  private let finished: @MainActor () -> Void
  private var cancel: (() -> Void)?
  private var active = false

  init(pid: pid_t, source: RunningAppSource, finished: @escaping @MainActor () -> Void) {
    self.pid = pid
    self.source = source
    self.finished = finished
  }

  func start() {
    guard !active else { return }
    active = true
    cancel = source.observeTermination(pid) { [weak self] ended in
      guard let self, self.active, ended == self.pid else { return }
      self.end()
    }
    // The app may have quit between the menu being built and the observer registering.
    if !source.isRunning(pid) { end() }
  }

  func stop() {
    active = false
    cancel?()
    cancel = nil
  }

  private func end() {
    stop()
    finished()
  }

  isolated deinit { stop() }
}
