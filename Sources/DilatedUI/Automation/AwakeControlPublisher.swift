import DilatedCore
import Foundation
import WidgetKit
import os

@MainActor final class AwakeControlPublisher {
  /// Runs `action` after `delay` seconds unless the returned closure is called first.
  typealias Scheduler =
    @MainActor (_ delay: TimeInterval, _ action: @escaping @MainActor () -> Void) ->
    @MainActor () -> Void
  /// Only a model change publishes, and an idle app has none, so a failed write is tried again
  /// after each of these.
  static let retryDelays: [TimeInterval] = [1, 5, 30]

  private let store: AwakeControlStateStore
  private let appPID: Int32
  private let reload: () -> Void
  private let reloadWidget: () -> Void
  private var lastPublished: AwakeControlState?
  /// Whether the last publish read as awake. A hold can expire with no publish in between, so
  /// reading `lastPublished` again later doesn't say what the control still shows.
  private var controlShowsAwake: Bool?
  private var reportedFailure = false
  private var quitting = false
  private let schedule: Scheduler
  private var cancelRetry: (@MainActor () -> Void)?

  /// `reload` refreshes the control and the widget, `reloadWidget` only the widget. Without one,
  /// every change refreshes both.
  init(
    store: AwakeControlStateStore, appPID: Int32,
    schedule: @escaping Scheduler = AwakeControlPublisher.sleep,
    reloadWidget: (() -> Void)? = nil, reload: @escaping () -> Void
  ) {
    self.schedule = schedule
    self.store = store
    self.appPID = appPID
    self.reload = reload
    self.reloadWidget = reloadWidget ?? reload
  }

  static func live(
    bundleID: String? = Bundle.main.bundleIdentifier,
    makeStore: () -> AwakeControlStateStore? = { AwakeControlStateStore.shared() },
    reload: @escaping () -> Void = { AwakeControlPublisher.reloadSurfaces() },
    reloadWidget: @escaping () -> Void = {
      AwakeControlPublisher.reloadSurfaces(control: { _ in })
    }
  ) -> AwakeControlPublisher? {
    guard bundleID == "com.codeswhat.dilated", let store = makeStore()
    else { return nil }
    return Self(
      store: store, appPID: ProcessInfo.processInfo.processIdentifier, reloadWidget: reloadWidget,
      reload: reload)
  }

  static func reloadSurfaces(
    control: (String) -> Void = { ControlCenter.shared.reloadControls(ofKind: $0) },
    widget: (String) -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: $0) }
  ) {
    control(AwakeControlStateStore.controlKind)
    widget(AwakeControlStateStore.widgetKind)
  }

  static func sleep(
    _ delay: TimeInterval, then action: @escaping @MainActor () -> Void
  ) -> @MainActor () -> Void {
    let task = Task { @MainActor in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      action()
    }
    return { task.cancel() }
  }

  func publish(_ snapshot: EngineSnapshot, now: Date = Date()) {
    guard !quitting else { return }
    write(AwakeControlState(snapshot: snapshot, appPID: appPID), now: now)
  }

  /// Call only once the quit is certain. A paused flag would outlive the app, so it's cleared too.
  func quit() {
    quitting = true
    write(AwakeControlState(snapshot: .init(), appPID: appPID))
  }

  private func write(
    _ state: AwakeControlState, now: Date = Date(),
    retries: ArraySlice<TimeInterval> = AwakeControlPublisher.retryDelays[...]
  ) {
    // This state is newer than any waiting to be written, even when it's the one already there.
    cancelRetry?()
    cancelRetry = nil
    guard state != lastPublished else { return }
    // The control shows on, off or paused, never the end time. A renewed lease moves only that.
    let awake = state.isAwake(at: now, hostIsRunning: true)
    let endTimeOnly =
      lastPublished.map {
        $0.automationPaused == state.automationPaused && awake == controlShowsAwake
          && $0.isAwake(at: now, hostIsRunning: true) == awake
      } ?? false
    do {
      try store.write(state)
      lastPublished = state
      controlShowsAwake = awake
      reportedFailure = false
      if endTimeOnly { reloadWidget() } else { reload() }
    } catch {
      if !reportedFailure {
        Logger(subsystem: "com.codeswhat.dilated", category: "control").error(
          "Couldn't publish awake state: \(error.localizedDescription, privacy: .public)")
        reportedFailure = true
      }
      guard !quitting, let delay = retries.first else { return }
      cancelRetry = schedule(delay) { [weak self] in
        self?.write(state, retries: retries.dropFirst())
      }
    }
  }
}
