@testable import DilatedUI

extension SettingsNavigation {
  /// What the window hands its content once presented, for tests that host the content themselves.
  static func loaded() -> SettingsNavigation {
    let navigation = SettingsNavigation()
    navigation.loadPage()
    return navigation
  }
}
