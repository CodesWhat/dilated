import AppKit

/// Answers `applicationShouldTerminate`.
///
/// A quit with nothing of ours to restore is finished before returning. One that has to restore sleep
/// first can't use `.terminateLater` when `terminate` was called from a menu, shortcut or task: the
/// task that would reply never runs from there. So it cancels, restores, then terminates again. A
/// logout or other Apple event arrives on the run loop, where replying later works and doesn't cancel
/// the logout.
@MainActor final class QuitController {
  var isSystemQuit: @MainActor () -> Bool = {
    QuitController.isQuitEvent(NSAppleEventManager.shared().currentAppleEvent)
  }
  var reply: @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }
  var terminate: @MainActor () -> Void = { MainRunLoop.perform { NSApp.terminate(nil) } }
  /// One deadline for the whole restore.
  var deadline = Duration.seconds(5)
  private let confirmQuitAnyway: @MainActor (String) async -> Bool
  private let stayedOpen: @MainActor () -> Void
  private var pending = false

  init(
    confirmQuitAnyway: @escaping @MainActor (String) async -> Bool,
    stayedOpen: @escaping @MainActor () -> Void
  ) {
    self.confirmQuitAnyway = confirmQuitAnyway
    self.stayedOpen = stayedOpen
  }

  /// Logout, restart, shutdown, the Dock and scripts all quit with this Apple event.
  static func isQuitEvent(_ event: NSAppleEventDescriptor?) -> Bool {
    event?.eventClass == AEEventClass(kCoreEventClass)
      && event?.eventID == AEEventID(kAEQuitApplication)
  }

  func shouldTerminate(_ model: AppModel) -> NSApplication.TerminateReply {
    // A second quit doesn't wait for the first one's restore. The marker stays for the watchdog,
    // the repair agent or the next launch.
    guard !model.isStopped, !pending else { return .terminateNow }
    if model.updater.blocksNewWork { return quitForUpdate(model) }
    guard model.quitNeedsRestore else {
      model.quitNow()
      return .terminateNow
    }
    pending = true
    if isSystemQuit() {
      Task {
        // Failed or not, the session ends. An unconfirmed restore keeps its marker.
        _ = await model.prepareToQuit(deadline: deadline)
        pending = false
        reply(true)
      }
      return .terminateLater
    }
    Task {
      defer { pending = false }
      if await model.prepareToQuit(deadline: deadline) {
        terminate()
        return
      }
      let reason =
        model.quitFailure ?? String(localized: "macOS hasn't confirmed normal sleep.")
      if await confirmQuitAnyway(reason) {
        model.shutdown()
        terminate()
      } else {
        stayedOpen()
      }
    }
    return .terminateCancel
  }

  /// The updater's relaunch keeps its meaning: it goes ahead only once the update is prepared.
  private func quitForUpdate(_ model: AppModel) -> NSApplication.TerminateReply {
    if isSystemQuit() {
      pending = true
      Task {
        let safe = await model.prepareToUpdate()
        pending = false
        if !safe { stayedOpen() }
        reply(safe)
      }
      return .terminateLater
    }
    switch model.prepareToUpdateNow() {
    case true?: return .terminateNow
    case false?:
      stayedOpen()
      return .terminateCancel
    case nil:
      pending = true
      Task {
        defer { pending = false }
        if await model.prepareToUpdate() { terminate() } else { stayedOpen() }
      }
      return .terminateCancel
    }
  }
}
