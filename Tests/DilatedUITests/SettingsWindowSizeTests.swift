import AppKit
import Testing

@testable import DilatedUI

@MainActor struct SettingsWindowSizeTests {
  @Test func keepsThePreferredSizeWhenItFits() {
    let visible = NSSize(width: 1280, height: 900)
    #expect(
      SettingsTheme.fitted(SettingsTheme.windowSize, visible: visible) == SettingsTheme.windowSize)
    #expect(
      SettingsTheme.fitted(SettingsTheme.windowSize, visible: nil) == SettingsTheme.windowSize)
  }

  @Test func shrinksEachSideToTheVisibleFrame() {
    #expect(
      SettingsTheme.fitted(SettingsTheme.windowSize, visible: NSSize(width: 1024, height: 900))
        == NSSize(width: 1024, height: 820))
    #expect(
      SettingsTheme.fitted(SettingsTheme.minimumSize, visible: NSSize(width: 800, height: 560))
        == NSSize(width: 800, height: 560))
  }

  @Test(arguments: [
    // The window, then the panel in it.
    (CGSize(width: 1200, height: 820), CGRect(x: 100, y: 70, width: 1000, height: 680)),
    (CGSize(width: 1600, height: 1000), CGRect(x: 300, y: 160, width: 1000, height: 680)),
    // Centering would put the panel under the window buttons, so it moves down.
    (CGSize(width: 1200, height: 750), CGRect(x: 100, y: 48, width: 1000, height: 680)),
    (CGSize(width: 1024, height: 674), CGRect(x: 16, y: 48, width: 992, height: 610)),
    (CGSize(width: 900, height: 620), CGRect(x: 16, y: 48, width: 868, height: 556)),
  ])
  func thePanelStaysBelowTheWindowButtons(window: CGSize, panel: CGRect) {
    #expect(SettingsTheme.panelFrame(in: window) == panel)
  }

  @Test func theWindowOpensOnA1280By800Display() {
    #expect(SettingsTheme.windowSize.width <= 1280 && SettingsTheme.windowSize.height <= 820)
    #expect(SettingsTheme.minimumSize.width <= SettingsTheme.windowSize.width)
    #expect(SettingsTheme.minimumSize.height <= SettingsTheme.windowSize.height)
  }
}
