import AppIntents
import Foundation

#if !DILATED_CONTROL_EXTENSION
  import DilatedUI
#endif

struct SetAwakeWidgetIntent: AppIntent {
  static let title: LocalizedStringResource = "Set Keep Awake widget"
  static let description = IntentDescription(
    "Start a 15-minute hold. Turning off stops everything Dilated is keeping awake and pauses automation until you resume in Dilated."
  )
  static var supportedModes: IntentModes { .foreground }
  static let isDiscoverable = false
  @Parameter(title: "Keep awake") var value: Bool

  init() {}
  init(value: Bool) { self.value = value }

  @MainActor func perform() async throws -> some IntentResult {
    #if DILATED_CONTROL_EXTENSION
      throw NSError(
        domain: "com.codeswhat.dilated.control", code: 1,
        userInfo: [
          NSLocalizedDescriptionKey: String(localized: "Open Dilated to change its awake state.")
        ])
    #else
      // not localized: saved hold label
      try await AutomationService.shared.setAwakeFromControl(value, label: "Widget")
    #endif
    return .result()
  }
}
