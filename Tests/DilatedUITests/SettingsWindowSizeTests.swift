import AppKit
import Testing

@testable import DilatedUI

@MainActor struct SettingsWindowSizeTests {
  @Test func keepsThePreferredSizeWhenItFits() {
    let visible = NSSize(width: 1280, height: 775)
    #expect(
      SettingsTheme.fitted(SettingsTheme.windowSize, visible: visible) == SettingsTheme.windowSize)
    #expect(
      SettingsTheme.fitted(SettingsTheme.windowSize, visible: nil) == SettingsTheme.windowSize)
  }

  @Test func shrinksEachSideToTheVisibleFrame() {
    #expect(
      SettingsTheme.fitted(SettingsTheme.windowSize, visible: NSSize(width: 1024, height: 900))
        == NSSize(width: 1024, height: 760))
    #expect(
      SettingsTheme.fitted(SettingsTheme.minimumSize, visible: NSSize(width: 800, height: 560))
        == NSSize(width: 800, height: 560))
  }

  @Test func theWindowOpensOnA1280By800Display() {
    #expect(SettingsTheme.windowSize.width <= 1280 && SettingsTheme.windowSize.height <= 800)
    #expect(SettingsTheme.minimumSize.width <= SettingsTheme.windowSize.width)
    #expect(SettingsTheme.minimumSize.height <= SettingsTheme.windowSize.height)
  }
}
