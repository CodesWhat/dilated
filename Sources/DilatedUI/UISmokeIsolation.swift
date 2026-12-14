import Foundation

/// The CI UI smoke run's isolation switch. `DILATED_UI_SMOKE=1` counts only together with
/// `DILATED_STATE_DIR`, so a stray variable can't switch off the real app's system checks.
enum UISmokeIsolation {
  static let key = "DILATED_UI_SMOKE"

  static func isActive(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    guard environment[key] == "1", let directory = environment["DILATED_STATE_DIR"],
      !directory.isEmpty
    else { return false }
    return true
  }
}
