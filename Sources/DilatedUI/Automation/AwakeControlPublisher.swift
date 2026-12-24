import DilatedCore
import Foundation
import WidgetKit
import os

@MainActor final class AwakeControlPublisher {
  private let store: AwakeControlStateStore
  private let appPID: Int32
  private let reload: () -> Void
  private var lastPublished: AwakeControlState?
  private var reportedFailure = false
  private var quitting = false

  init(store: AwakeControlStateStore, appPID: Int32, reload: @escaping () -> Void) {
    self.store = store
    self.appPID = appPID
    self.reload = reload
  }

  static func live(
    bundleID: String? = Bundle.main.bundleIdentifier,
    makeStore: () -> AwakeControlStateStore? = { AwakeControlStateStore.shared() },
    reload: @escaping () -> Void = { AwakeControlPublisher.reloadSurfaces() }
  ) -> AwakeControlPublisher? {
    guard bundleID == "com.codeswhat.dilated" || bundleID == "com.codeswhat.dilated.appstore",
      let store = makeStore()
    else { return nil }
    return Self(store: store, appPID: ProcessInfo.processInfo.processIdentifier, reload: reload)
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
    do {
      try store.write(state)
      lastPublished = state
      reportedFailure = false
      reload()
    } catch {
      if !reportedFailure {
        Logger(subsystem: "com.codeswhat.dilated", category: "control").error(
          "Couldn't publish awake state: \(error.localizedDescription, privacy: .public)")
        reportedFailure = true
      }
    }
  }
}
