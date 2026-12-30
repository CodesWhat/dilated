import AppKit

/// Answers `applicationShouldTerminate`.
///
/// A quit with nothing of ours to restore is finished before returning. One that has to restore sleep
/// first can't use `.terminateLater` when `terminate` was called from a menu, shortcut or task: the
/// task that would reply never runs from there. So it cancels, restores, then terminates again. A
/// logout, restart or shutdown arrives as an Apple event on the run loop, where replying later works
/// and doesn't cancel it.
@MainActor final class QuitController {
  var isSessionEnd: @MainActor () -> Bool = {
    QuitController.isSessionEnd(NSAppleEventManager.shared().currentAppleEvent)
  }
  var reply: @MainActor (Bool) -> Void = { NSApp.reply(toApplicationShouldTerminate: $0) }
  var terminate: @MainActor () -> Void = { MainRunLoop.perform { NSApp.terminate(nil) } }
  /// One deadline for the whole restore.
  var deadline = Duration.seconds(5)
  private let confirmQuitAnyway: @MainActor (String) async -> Bool
  private let stayedOpen: @MainActor () -> Void
  private var pending = false
  private var preparingUpdate = false

  init(
    confirmQuitAnyway: @escaping @MainActor (String) async -> Bool,
    stayedOpen: @escaping @MainActor () -> Void
  ) {
    self.confirmQuitAnyway = confirmQuitAnyway
    self.stayedOpen = stayedOpen
  }

  /// True for the quit of a logout, restart or shutdown, which nothing may cancel. The Dock, scripts
  /// and Homebrew send the same quit event without a reason, and are treated like the Quit command.
  nonisolated static func isSessionEnd(
    _ event: NSAppleEventDescriptor?,
    sender: (NSAppleEventDescriptor) -> String? = QuitController.senderBundleIdentifier
  ) -> Bool {
    guard let event, event.eventClass == AEEventClass(kCoreEventClass),
      event.eventID == AEEventID(kAEQuitApplication)
    else { return false }
    let keyword = AEKeyword(kAEQuitReason)
    let reason =
      event.attributeDescriptor(forKeyword: keyword) ?? event.paramDescriptor(forKeyword: keyword)
    let sessionEnds = [
      kAELogOut, kAEReallyLogOut, kAEShowRestartDialog, kAERestart, kAEShowShutdownDialog,
      kAEShutDown,
    ].map { OSType($0) }
    if let reason,
      sessionEnds.contains(reason.enumCodeValue) || sessionEnds.contains(reason.typeCodeValue)
    {
      return true
    }
    // In case a session end arrives without its reason.
    return sender(event) == "com.apple.loginwindow"
  }

  nonisolated static func senderBundleIdentifier(_ event: NSAppleEventDescriptor) -> String? {
    guard let pid = event.attributeDescriptor(forKeyword: AEKeyword(keySenderPIDAttr))?.int32Value
    else { return nil }
    return NSRunningApplication(processIdentifier: pid)?.bundleIdentifier
  }

  func shouldTerminate(_ model: AppModel) -> NSApplication.TerminateReply {
    guard !model.isStopped else { return .terminateNow }
    // A second quit doesn't wait for the first one's restore. The marker stays for the watchdog
    // or the next launch. Only a session end skips an update being prepared.
    if pending { return preparingUpdate && !isSessionEnd() ? .terminateCancel : .terminateNow }
    if model.updater.blocksNewWork { return quitForUpdate(model) }
    // A staged install goes through the same preparation, unless there's sleep to restore: a quit
    // that has to do that mustn't depend on the update.
    if model.updater.installStaged && model.updateActivity == .idle && !model.quitNeedsRestore {
      model.updater.blockForInstall()
      return quitForUpdate(model)
    }
    guard model.quitNeedsRestore else {
      model.quitNow()
      return .terminateNow
    }
    pending = true
    if isSessionEnd() {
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
    if isSessionEnd() {
      pending = true
      preparingUpdate = true
      Task {
        let safe = await model.prepareToUpdate(deadline: deadline)
        pending = false
        preparingUpdate = false
        if !safe { refuseUpdate(model) }
        reply(safe)
      }
      return .terminateLater
    }
    switch model.prepareToUpdateNow() {
    case true?: return .terminateNow
    case false?:
      refuseUpdate(model)
      return .terminateCancel
    case nil:
      pending = true
      preparingUpdate = true
      Task {
        defer {
          pending = false
          preparingUpdate = false
        }
        if await model.prepareToUpdate(deadline: deadline) {
          terminate()
        } else {
          refuseUpdate(model)
        }
      }
      return .terminateCancel
    }
  }

  private func refuseUpdate(_ model: AppModel) {
    model.updater.relaunchRefused()
    stayedOpen()
  }
}
