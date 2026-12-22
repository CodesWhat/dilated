import Foundation
import Testing

@testable import DilatedUI

struct ExpirySettingsTests {
  @Test func olderSettingsKeepExpiryWarningsOff() throws {
    let defaults = FeedbackSettings()
    #expect(!defaults.expiryWarnings)
    #expect(defaults.expiryMinutes == 5)

    let saved = try JSONDecoder().decode(
      FeedbackSettings.self, from: Data(#"{"notifications":true,"reminderMinutes":30}"#.utf8))
    #expect(saved.notifications)
    #expect(saved.reminderMinutes == 30)
    #expect(!saved.expiryWarnings)
    #expect(saved.expiryMinutes == 5)
  }

  @Test func expiryPreferencesRoundTrip() throws {
    var settings = FeedbackSettings()
    settings.expiryWarnings = true
    settings.expiryMinutes = 12
    let saved = try JSONDecoder().decode(
      FeedbackSettings.self, from: JSONEncoder().encode(settings))
    #expect(saved == settings)
  }

  @Test(arguments: [0, 1, 5, 1440, 1441])
  func expiryMinutesMustBeInRange(minutes: Int) {
    var settings = FeedbackSettings()
    settings.expiryMinutes = minutes
    #expect((settings.validationMessage == nil) == (1...1440).contains(minutes))
  }
}
