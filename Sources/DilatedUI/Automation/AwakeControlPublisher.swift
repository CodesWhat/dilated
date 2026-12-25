import DilatedCore
import Foundation
import WidgetKit
import os

@MainActor final class AwakeControlPublisher {
  private let store: AwakeControlStateStore
  private let appPID: Int32
  private let reload: () -> Void
  private let reloadWidget: () -> Void
  private var lastPublished: AwakeControlState?
  private var reportedFailure = false
  private var quitting = false

  /// `reload` refreshes the control and the widget, `reloadWidget` only the widget. Without one,
  /// every change refreshes both.
  init(
    store: AwakeControlStateStore, appPID: Int32, reloadWidget: (() -> Void)? = nil,
    reload: @escaping () -> Void
  ) {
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
    guard bundleID == "com.codeswhat.dilated" || bundleID == "com.codeswhat.dilated.appstore",
      let store = makeStore()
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

  func publish(_ snapshot: EngineSnapshot) {
    guard !quitting else { return }
    write(AwakeControlState(snapshot: snapshot, appPID: appPID))
  }

  /// Call only once the quit is certain. A paused flag would outlive the app, so it's cleared too.
  func quit() {
    quitting = true
    write(AwakeControlState(snapshot: .init(), appPID: appPID))
  }

  private func write(_ state: AwakeControlState) {
    guard state != lastPublished else { return }
    // The control shows on, off or paused, never the end time. A renewed lease moves only that.
    let now = Date()
    let endTimeOnly =
      lastPublished.map {
        $0.automationPaused == state.automationPaused
          && $0.isAwake(at: now, hostIsRunning: true) == state.isAwake(at: now, hostIsRunning: true)
      } ?? false
    do {
      try store.write(state)
      lastPublished = state
      reportedFailure = false
      if endTimeOnly { reloadWidget() } else { reload() }
    } catch {
      if !reportedFailure {
        Logger(subsystem: "com.codeswhat.dilated", category: "control").error(
          "Couldn't publish awake state: \(error.localizedDescription, privacy: .public)")
        reportedFailure = true
      }
    }
  }
}
