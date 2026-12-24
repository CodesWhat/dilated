import DilatedCore
import Foundation

extension AppModel {
  /// Run now in Settings. A fresh attempt clears the last issue.
  func runEventAction(_ action: EventAction) {
    eventActionIssue = nil
    eventDispatcher.run(action)
    onChange?()
  }
  func eventScripts() -> [String] { eventRunner.scripts() }
  func openEventScriptsFolder() {
    do { try eventRunner.openScriptsFolder() } catch {
      eventActionIssue = String(
        localized: "Couldn't open the scripts folder: \(error.localizedDescription)")
      onChange?()
    }
  }
}
