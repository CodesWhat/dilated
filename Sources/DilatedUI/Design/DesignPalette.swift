// Adapted from CodesWhat/Mouthtype, authored by Scott Benson, relicensed under MIT.
import AppKit
import SwiftUI

/// Gas Station uses yellow, red and warm paper grounds, with adaptive ink for dark appearance.
enum DesignPalette {
  // MARK: Adaptive colours

  enum NS {
    /// The paper ground under the title bar, the sidebar and the page edge.
    static let bg = pair(light: 0xF1ECDC, dark: 0x17150F)
    /// The page, the Settings panel and sheets.
    static let panel = pair(light: 0xFFFFFF, dark: 0x211F1A)
    /// Buttons and popups.
    static let surface = pair(light: 0xFFFFFF, dark: 0x2D2922)
    /// Side stats, icon tiles and choices.
    static let soft = pair(light: 0xF8F5EA, dark: 0x2D2922)
    static let ink = pair(light: 0x29251C, dark: 0xFFF9E8)
    static let ink2 = pair(
      light: 0x575143, dark: 0xD0C8B4, contrastLight: 0x3A352A, contrastDark: 0xE5DDCC)
    static let hair = pair(
      light: (41, 37, 28, 0.16), dark: (255, 249, 232, 0.16), contrastLight: (0, 0, 0, 0.45),
      contrastDark: (255, 255, 255, 0.5))
    static let hair2 = pair(
      light: (41, 37, 28, 0.10), dark: (255, 249, 232, 0.10), contrastLight: (0, 0, 0, 0.3),
      contrastDark: (255, 255, 255, 0.34))
    static let sel = pair(light: (41, 37, 28, 0.09), dark: (255, 249, 232, 0.11))
    static let track = pair(light: 0xE2DCC9, dark: 0x4A4436)
    static let accent = pair(light: 0xFFDF24, dark: 0xFFDF24)
    /// The edge that keeps yellow visible: switches and chart highlights.
    static let mark = pair(light: 0x29251C, dark: 0xFFDF24)
    static let onAccent = pair(light: 0x272218, dark: 0x272218)
    static let switchOff = pair(light: 0x857E6E, dark: 0x857E6E)
    /// The wordmark.
    static let red = pair(light: 0xB91C27, dark: 0xFF6B63)
    static let orange = pair(light: 0xE37512, dark: 0xF19A4B)
    static let danger = pair(light: 0xA90017, dark: 0xFF9A92)
    static let scrim = pair(light: (41, 37, 28, 0.34), dark: (0, 0, 0, 0.6))
    static let shadow = pair(light: (41, 37, 28, 0.18), dark: (0, 0, 0, 0.5))
  }

  static let bg = Color(nsColor: NS.bg)
  static let panel = Color(nsColor: NS.panel)
  static let surface = Color(nsColor: NS.surface)
  static let soft = Color(nsColor: NS.soft)
  static let ink = Color(nsColor: NS.ink)
  static let ink2 = Color(nsColor: NS.ink2)
  static let hair = Color(nsColor: NS.hair)
  static let hair2 = Color(nsColor: NS.hair2)
  static let sel = Color(nsColor: NS.sel)
  static let track = Color(nsColor: NS.track)
  static let accent = Color(nsColor: NS.accent)
  static let mark = Color(nsColor: NS.mark)
  static let onAccent = Color(nsColor: NS.onAccent)
  static let switchOff = Color(nsColor: NS.switchOff)
  static let red = Color(nsColor: NS.red)
  static let danger = Color(nsColor: NS.danger)
  static let scrim = Color(nsColor: NS.scrim)
  static let shadow = Color(nsColor: NS.shadow)

  // MARK: Builders

  private typealias RGBA = (CGFloat, CGFloat, CGFloat, CGFloat)

  private static func hex(_ value: Int) -> NSColor {
    NSColor(
      srgbRed: CGFloat((value >> 16) & 0xFF) / 255, green: CGFloat((value >> 8) & 0xFF) / 255,
      blue: CGFloat(value & 0xFF) / 255, alpha: 1)
  }

  private static func rgba(_ value: RGBA) -> NSColor {
    NSColor(
      srgbRed: value.0 / 255, green: value.1 / 255, blue: value.2 / 255, alpha: value.3)
  }

  private static func pair(
    light: Int, dark: Int, contrastLight: Int? = nil, contrastDark: Int? = nil
  ) -> NSColor {
    let (l, d) = (hex(light), hex(dark))
    let (cl, cd) = (contrastLight.map(hex) ?? l, contrastDark.map(hex) ?? d)
    return NSColor(name: nil) { appearance in
      let high = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      return appearance.isDarkAqua ? (high ? cd : d) : (high ? cl : l)
    }
  }

  private static func pair(
    light: RGBA, dark: RGBA, contrastLight: RGBA? = nil, contrastDark: RGBA? = nil
  ) -> NSColor {
    let (l, d) = (rgba(light), rgba(dark))
    let (cl, cd) = (contrastLight.map(rgba) ?? l, contrastDark.map(rgba) ?? d)
    return NSColor(name: nil) { appearance in
      let high = NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
      return appearance.isDarkAqua ? (high ? cd : d) : (high ? cl : l)
    }
  }
}

extension NSAppearance {
  var isDarkAqua: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
