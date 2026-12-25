import AppKit
import Testing

@testable import DilatedUI

@MainActor struct BrandTests {
  @Test func nativeTypeUsesTheGasStationFamiliesWithoutFallback() throws {
    FontRegistry.resetForTesting()
    let families = FontRegistry.registerBundledFonts()
    #expect(families.contains("Barlow"))
    #expect(families.contains("Barlow Condensed"))
    for name in [
      "Barlow-Regular", "Barlow-Medium", "Barlow-SemiBold", "BarlowCondensed-ExtraBold",
      "BarlowCondensed-ExtraBoldItalic",
    ] {
      let font = try #require(NSFont(name: name, size: 16))
      #expect(font.familyName?.hasPrefix("Barlow") == true)
    }
    #expect(
      !FontRegistry.fontURLs(in: .module).contains { $0.lastPathComponent.hasPrefix("Instrument") })
  }

  @Test func textAndControlsKeepContrastInBothAppearances() throws {
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      let appearance = try #require(NSAppearance(named: name))
      appearance.performAsCurrentDrawingAppearance {
        for ground in [DesignPalette.NS.bg, DesignPalette.NS.surface] {
          #expect(contrast(DesignPalette.NS.ink, ground) >= 4.5)
          #expect(contrast(DesignPalette.NS.ink2, ground) >= 4.5)
          #expect(contrast(DesignPalette.NS.danger, ground) >= 4.5)
        }
        #expect(contrast(SettingsTheme.controlNS, DesignPalette.NS.surface) >= 3)
        #expect(contrast(DesignPalette.NS.onAccent, DesignPalette.NS.accent) >= 4.5)
      }
    }
  }

  @Test func offCheckboxesKeepAVisibleEdgeInBothAppearances() throws {
    for name in [NSAppearance.Name.aqua, .darkAqua] {
      let appearance = try #require(NSAppearance(named: name))
      appearance.performAsCurrentDrawingAppearance {
        for ground in [DesignPalette.NS.bg, DesignPalette.NS.surface] {
          #expect(contrast(EdgedCheckboxStyle.edgeNS, ground) >= 3)
        }
      }
    }
  }

  @Test func nothingReadAsTextIsSmallerThanTheMinimum() {
    #expect(SettingsFont.all.allSatisfy { $0 >= SettingsFont.minimum })
    #expect(SettingsFont.chartAxis >= 10)
  }

  private func contrast(_ a: NSColor, _ b: NSColor) -> Double {
    func luminance(_ color: NSColor) -> Double {
      let rgb = color.usingColorSpace(.sRGB)!
      func channel(_ value: CGFloat) -> Double {
        let value = Double(value)
        return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
      }
      return 0.2126 * channel(rgb.redComponent) + 0.7152 * channel(rgb.greenComponent) + 0.0722
        * channel(rgb.blueComponent)
    }
    let values = [luminance(a), luminance(b)].sorted()
    return (values[1] + 0.05) / (values[0] + 0.05)
  }
}
