import DilatedCore
import SwiftUI
import WidgetKit

@main struct DilatedControls: WidgetBundle {
  var body: some Widget {
    AwakeControl()
    AwakeWidget()
  }
}

struct AwakeControl: ControlWidget {
  var body: some ControlWidgetConfiguration {
    StaticControlConfiguration(
      kind: AwakeControlStateStore.controlKind, provider: AwakeControlValueProvider()
    ) { state in
      ControlWidgetToggle(isOn: state.awake, action: SetAwakeControlIntent()) {
        Label("Keep Awake", systemImage: "eye")
      } valueLabel: { awake in
        Text(awake ? "On" : state.paused ? "Paused" : "Off")
      }
    }
    .displayName("Keep Awake")
    .description(
      "Start a 15-minute hold. Turning off stops everything and pauses automation. Resume automation in Dilated."
    )
  }
}

struct AwakeControlValue: Sendable {
  var awake = false
  var paused = false
}

struct AwakeControlValueProvider: ControlValueProvider {
  var previewValue: AwakeControlValue { .init() }

  func currentValue() async throws -> AwakeControlValue {
    guard let state = AwakeControlStateStore.shared()?.read() else { return .init() }
    return AwakeControlValue(
      awake: state.isAwake(at: Date(), hostIsRunning: state.hostIsRunning),
      paused: state.automationPaused)
  }
}
