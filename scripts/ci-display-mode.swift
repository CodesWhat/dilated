// CI only, for the README pictures. Lists the main display's modes, then switches for this login
// session to the smallest HiDPI mode of at least 1280 x 900 points, else the smallest 1x mode that
// big, else leaves the display alone. It also makes the desktop a plain light color, because the
// menu is translucent. Changes nothing unless CI=true, and always exits 0.
// Usage: swift scripts/ci-display-mode.swift
import AppKit
import CoreGraphics
import Foundation

func describe(_ mode: CGDisplayMode) -> String {
  "\(mode.width) x \(mode.height) points, \(mode.pixelWidth) x \(mode.pixelHeight) pixels, "
    + "\(mode.refreshRate) Hz\(mode.isUsableForDesktopGUI() ? "" : ", not usable for the desktop")"
}

/// Puts a plain light picture behind the menu, so its dim text stays readable.
func lightenDesktop() {
  let side = 64
  guard
    let context = CGContext(
      data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!,
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
  else { return print("Couldn't draw the light desktop.") }
  context.setFillColor(CGColor(srgbRed: 0.96, green: 0.96, blue: 0.96, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: side, height: side))
  let file = FileManager.default.temporaryDirectory.appendingPathComponent("light-desktop.png")
  do {
    guard let image = context.makeImage(),
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    else { return print("Couldn't encode the light desktop.") }
    try png.write(to: file)
    for screen in NSScreen.screens {
      try NSWorkspace.shared.setDesktopImageURL(file, for: screen, options: [:])
    }
    print("The desktop is plain light.")
  } catch {
    print("The desktop stays as it is: \(error.localizedDescription)")
  }
}

let display = CGMainDisplayID()
// Without this option macOS leaves out the HiDPI duplicates.
let options = [kCGDisplayShowDuplicateLowResolutionModes: true] as CFDictionary
let modes = CGDisplayCopyAllDisplayModes(display, options) as? [CGDisplayMode] ?? []
if let current = CGDisplayCopyDisplayMode(display) { print("Current: \(describe(current))") }
for mode in modes { print("Mode: \(describe(mode))") }

let bigEnough = modes.filter {
  $0.isUsableForDesktopGUI() && $0.width >= 1280 && $0.height >= 900
}
func smallest(_ candidates: [CGDisplayMode]) -> CGDisplayMode? {
  candidates.min { ($0.width * $0.height, $0.pixelWidth) < ($1.width * $1.height, $1.pixelWidth) }
}
let chosen =
  smallest(bigEnough.filter { $0.pixelWidth >= 2 * $0.width })
  ?? smallest(bigEnough.filter { $0.pixelWidth == $0.width })

if let chosen {
  print("Chosen: \(describe(chosen))")
} else {
  print("No mode is at least 1280 x 900 points. The display stays as it is.")
}

// Everything above only reads. Nothing below runs outside CI.
guard ProcessInfo.processInfo.environment["CI"] == "true" else {
  print("CI isn't true. The display stays as it is.")
  exit(0)
}

if let chosen {
  var configuration: CGDisplayConfigRef?
  var result = CGBeginDisplayConfiguration(&configuration)
  if result == .success {
    result = CGConfigureDisplayWithDisplayMode(configuration, display, chosen, nil)
    if result == .success {
      result = CGCompleteDisplayConfiguration(configuration, .forSession)
    } else {
      CGCancelDisplayConfiguration(configuration)
    }
  }
  print(
    result == .success
      ? "Switched the display for this login session."
      : "Couldn't switch the display (CGError \(result.rawValue)). It stays as it is.")
}
lightenDesktop()
