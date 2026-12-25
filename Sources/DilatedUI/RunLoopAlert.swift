import AppKit

enum MainRunLoop {
  /// Runs `body` as a run loop callback rather than a main-queue block. A modal loop or a
  /// `terminate` entered from there leaves the main queue free, so main-actor tasks keep running.
  static func perform(_ body: @escaping @MainActor @Sendable () -> Void) {
    RunLoop.main.perform(inModes: [.common]) { MainActor.assumeIsolated { body() } }
    CFRunLoopWakeUp(CFRunLoopGetMain())
  }
}

/// Every alert a task can reach goes through here. `runModal` inside a main-actor task stalls all
/// other main-actor work until it's answered, and a quit that waits on that work never finishes.
@MainActor enum RunLoopAlert {
  static func present(
    _ make: @escaping @MainActor @Sendable () -> NSAlert,
    runModal: @escaping @MainActor @Sendable (NSAlert) -> NSApplication.ModalResponse = showModal,
    then: @escaping @MainActor @Sendable (NSApplication.ModalResponse) -> Void
  ) {
    MainRunLoop.perform {
      let alert = make()
      // A logout doesn't come through the Quit command, and mustn't be held up by an alert.
      alert.window.preventsApplicationTerminationWhenModal = false
      then(runModal(alert))
    }
  }
  static func run(
    _ make: @escaping @MainActor @Sendable () -> NSAlert,
    runModal: @escaping @MainActor @Sendable (NSAlert) -> NSApplication.ModalResponse = showModal
  ) async -> NSApplication.ModalResponse {
    await withCheckedContinuation { continuation in
      present(make, runModal: runModal) { continuation.resume(returning: $0) }
    }
  }
  static func showModal(_ alert: NSAlert) -> NSApplication.ModalResponse {
    NSApp.activate()
    return alert.runModal()
  }
}
