import AppKit
import Testing

@testable import DilatedUI

@MainActor struct GlyphTests {
  @Test func pickerPreviewLoopsThroughEveryAvailableState() {
    for glyph in Glyph.allCases {
      for loop in 0..<3 {
        for (index, frame) in glyph.frames.enumerated() {
          let elapsed = Double(loop * glyph.frames.count + index) * 0.75 + 0.1
          #expect(glyph.previewFrame(elapsed: elapsed, reduceMotion: false) == frame)
          #expect(glyph.previewFrame(elapsed: elapsed, reduceMotion: true) == glyph.stillFrame)
        }
      }
    }
  }

  @Test func canFrameChangesAreBoundedByNextFrameChange() {
    let glyph = Glyph.can
    let expected: [(after: TimeInterval, next: TimeInterval)] = [
      (0, 0.15), (0.1, 0.15), (0.15, 0.3), (0.3, 0.45), (0.45, 8), (4, 8), (7.99, 8),
      (8, 8.25), (8.1, 8.25), (8.25, 16), (15.9, 16), (16.1, 16.25),
    ]
    for (after, next) in expected {
      let change = glyph.nextFrameChange(after: after)
      #expect(change != nil && abs(change! - next) < 1e-9, "after \(after)")
    }
    for other in Glyph.allCases where other != .can {
      #expect(other.nextFrameChange(after: 0) == nil)
    }
    #expect(glyph.nextFrameChange(after: .infinity) == nil)
  }

  @Test func canFramesSampledAtBoundariesMatchTheOldFixedCadence() {
    let glyph = Glyph.can
    func frame(_ elapsed: TimeInterval) -> String {
      glyph.frame(awake: true, elapsed: elapsed, motion: .subtle, reduceMotion: false)
    }
    // Every burst starts at a multiple of the 8 s period and runs 2 s.
    for start in stride(from: 0.0, through: 40, by: 8) {
      var sampled: [TimeInterval: String] = [:]
      var elapsed = start
      while elapsed < start + 2 {
        sampled[elapsed] = frame(elapsed)
        elapsed += 0.125
      }
      var shown = frame(start)
      var cursor = start
      var boundaries: [(TimeInterval, String)] = []
      while let next = glyph.nextFrameChange(after: cursor), next < start + 2 {
        boundaries.append((next, frame(next)))
        cursor = next
      }
      // The frame in force at each 0.125 s step is the latest boundary frame at or before it.
      for (time, frame) in sampled.sorted(by: { $0.key < $1.key }) {
        let latest = boundaries.last { $0.0 <= time }?.1 ?? shown
        #expect(frame == latest, "burst \(start) at \(time)")
        shown = latest
      }
    }
  }

  @Test func awakeEyesGlanceBothWaysThenRest() {
    let glyph = Glyph.bugEyes
    func frame(_ elapsed: TimeInterval, _ motion: Motion = .subtle) -> String {
      glyph.frame(awake: true, elapsed: elapsed, motion: motion, reduceMotion: false)
    }
    #expect(frame(0) == glyph.stillFrame)
    #expect(frame(0.4) == "look-left")
    #expect(frame(1.2) == "look-right")
    #expect(frame(2.5) == glyph.stillFrame)
    #expect(frame(5.4) == glyph.stillFrame)
    #expect(frame(5.4, .lively) == "look-left")
    #expect(frame(10.4) == "look-left")
    for elapsed in [0.4, 1.2, 5.4, 10.4] {
      #expect(
        glyph.frame(awake: false, elapsed: elapsed, motion: .lively, reduceMotion: false) == "off")
      #expect(
        glyph.frame(awake: true, elapsed: elapsed, motion: .off, reduceMotion: false)
          == glyph.stillFrame)
      #expect(
        glyph.frame(awake: true, elapsed: elapsed, motion: .lively, reduceMotion: true)
          == glyph.stillFrame)
    }
  }

  @Test func everyGlyphLoadsAtBothResolutionsAndHonorsReduceMotion() throws {
    for glyph in Glyph.allCases {
      for frame in glyph.frames {
        let image = try #require(glyph.image(frame: frame))
        #expect(image.isTemplate)
        #expect(image.size == NSSize(width: 16, height: 15))
        #expect(image.representations.count == 2)
      }
      #expect(
        glyph.frame(awake: false, elapsed: 1, motion: .lively, reduceMotion: false).contains("off"))
      #expect(
        glyph.frame(awake: true, elapsed: 0, motion: .lively, reduceMotion: true)
          == glyph.stillFrame)
      #expect(
        glyph.frame(awake: true, elapsed: 0.2, motion: .off, reduceMotion: false)
          == glyph.stillFrame)
    }
  }

  @Test func repeatedImageRequestsReturnIndependentImages() throws {
    for glyph in Glyph.allCases {
      for frame in glyph.frames {
        let first = try #require(glyph.image(frame: frame))
        let second = try #require(glyph.image(frame: frame))
        #expect(first !== second)
      }
    }
  }

  @Test func callerMutationCannotChangeTheCachedGlyph() throws {
    let first = try #require(Glyph.can.image(frame: "off"))
    let bitmap = try #require(first.representations.first as? NSBitmapImageRep)
    let pixels = try #require(bitmap.bitmapData)
    let originalByte = pixels[0]
    let originalSize = first.size
    let representationSize = bitmap.size
    defer {
      first.size = originalSize
      first.isTemplate = true
      bitmap.size = representationSize
      pixels[0] = originalByte
    }
    first.size = NSSize(width: 50, height: 40)
    first.isTemplate = false
    bitmap.size = NSSize(width: 25, height: 20)
    pixels[0] ^= 0xff
    let next = try #require(Glyph.can.image(frame: "off"))
    let nextBitmap = try #require(next.representations.first as? NSBitmapImageRep)
    #expect(next.isTemplate)
    #expect(next.size == originalSize)
    #expect(nextBitmap.size == representationSize)
    #expect(nextBitmap.bitmapData?[0] == originalByte)
  }

  @Test func animatesOnlyWhenMotionIsOnAndTheGlyphHasMoreThanOneAwakeFrame() {
    let elapsedValues: [TimeInterval] = [0, 0.2, 0.5, 1.2, 4.1, 8.1, 100]
    for glyph in Glyph.allCases {
      for motion in Motion.allCases {
        for reduceMotion in [false, true] {
          let animates = glyph.animates(motion: motion, reduceMotion: reduceMotion)
          let expected = motion != .off && !reduceMotion && glyph != .catCans
          #expect(animates == expected)
          if !animates {
            let frames = Set(
              elapsedValues.map {
                glyph.frame(awake: true, elapsed: $0, motion: motion, reduceMotion: reduceMotion)
              })
            #expect(frames.count == 1)
          }
        }
      }
    }
    for glyph in [Glyph.bugEyes, .can, .spiralEyes] {
      #expect(glyph.animates(motion: .subtle, reduceMotion: false))
      #expect(glyph.animates(motion: .lively, reduceMotion: false))
    }
  }
}
