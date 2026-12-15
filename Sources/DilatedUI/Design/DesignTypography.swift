// Adapted from CodesWhat/Mouthtype, authored by Scott Benson, relicensed under MIT.
import AppKit
import SwiftUI

/// Barlow Condensed headlines, Barlow text, and monospaced labels for the Gas Station identity.
@MainActor
enum DesignFont {
  static let headline: CGFloat = 28
  static let display: CGFloat = 22
  static let body: CGFloat = 13
  static let detail: CGFloat = 12
  static let caption: CGFloat = 11.5
  /// Smallest size anywhere. 9 is for chart axis labels only.
  static let axis: CGFloat = 9

  enum Weight { case regular, medium, semibold }

  private static func installed(_ family: String) -> Bool {
    (FontRegistry.registered ?? FontRegistry.registerBundledFonts()).contains(family)
  }

  static func heading(_ size: CGFloat) -> Font {
    installed("Barlow Condensed")
      ? .custom(FontRegistry.displayName, size: size) : .system(size: size, weight: .heavy)
  }

  static func wordmark(_ size: CGFloat) -> Font {
    installed("Barlow Condensed")
      ? .custom(FontRegistry.wordmarkName, size: size) : .system(size: size, weight: .heavy)
  }

  static func sans(_ size: CGFloat, _ weight: Weight = .regular) -> Font {
    guard installed("Barlow") else {
      return .system(
        size: size, weight: weight == .regular ? .regular : weight == .medium ? .medium : .semibold)
    }
    return .custom(
      FontRegistry.sansNames[weight == .regular ? 0 : weight == .medium ? 1 : 2], size: size)
  }

  static func mono(_ size: CGFloat) -> Font {
    installed("JetBrains Mono")
      ? .custom(FontRegistry.monoName, size: size) : .system(size: size, design: .monospaced)
  }
}
