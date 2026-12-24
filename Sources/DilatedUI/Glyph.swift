// Image loading adapted from CodesWhat/Mouthtype StatusIcon.swift, Scott Benson, MIT.
import AppKit

public enum Motion: String, Codable, CaseIterable, Sendable { case subtle, lively, off }
public enum Glyph: String, Codable, CaseIterable, Sendable {
  case bugEyes = "bug-eyes"
  case can
  case spiralEyes = "spiral-eyes"
  case catCans = "cat-cans"
  public var label: String {
    switch self {
    case .bugEyes: String(localized: "Bug eyes")
    case .can: String(localized: "Can")
    case .spiralEyes: String(localized: "Spiral eyes")
    case .catCans: String(localized: "Cat cans")
    }
  }
  public var frames: [String] {
    switch self {
    case .bugEyes: ["off", "on0", "on1", "look-left", "look-right"]
    case .can: ["off", "wake0", "wake1", "wake2", "on", "blink"]
    case .spiralEyes: ["off", "on0", "on1", "on2", "on3"]
    case .catCans: ["off", "on"]
    }
  }
  public var stillFrame: String { self == .bugEyes || self == .spiralEyes ? "on0" : "on" }
  @MainActor private static var imageCache: [String: NSImage] = [:]
  @MainActor public func image(frame: String) -> NSImage? {
    let key = "\(rawValue)/\(frame)"
    if let cached = Self.imageCache[key] { return Self.independentImage(cached) }
    let image = NSImage(size: NSSize(width: 16, height: 15))
    for suffix in ["", "@2x"] {
      guard
        let url = Bundle.module.url(
          forResource: "\(rawValue)-\(frame)\(suffix)", withExtension: "png",
          subdirectory: "MenuBar/\(rawValue)"),
        let data = try? Data(contentsOf: url), let representation = NSBitmapImageRep(data: data)
      else { return nil }
      representation.size = image.size
      image.addRepresentation(representation)
    }
    image.isTemplate = true
    image.accessibilityDescription = String(localized: "Dilated, \(label)")
    Self.imageCache[key] = image
    return Self.independentImage(image)
  }
  @MainActor private static func independentImage(_ prototype: NSImage) -> NSImage? {
    let image = NSImage(size: prototype.size)
    for representation in prototype.representations {
      guard let copy = representation.copy() as? NSImageRep else { return nil }
      image.addRepresentation(copy)
    }
    image.isTemplate = prototype.isTemplate
    image.accessibilityDescription = prototype.accessibilityDescription
    return image
  }
  public func previewFrame(elapsed: TimeInterval, reduceMotion: Bool) -> String {
    guard !reduceMotion, elapsed.isFinite else { return stillFrame }
    let phase = max(0, elapsed).truncatingRemainder(dividingBy: Double(frames.count) * 0.75)
    return frames[Int(phase / 0.75)]
  }
  public func animates(motion: Motion, reduceMotion: Bool) -> Bool {
    motion != .off && !reduceMotion && self != .catCans
  }
  // The can's frame boundaries. `frame` and `nextFrameChange` both read these, so they can't drift.
  private static let canWakeStep: TimeInterval = 0.15
  private static let canWakeFrames = 3
  private static let canBlinkAfter: TimeInterval = 4
  private static let canBlinkPeriod: TimeInterval = 8
  private static let canBlinkWidth: TimeInterval = 0.25
  /// The first elapsed time after `elapsed` at which `frame` can return a different frame while
  /// awake and animating, or nil when the glyph's frames aren't bounded by fixed boundaries
  /// (every glyph but the can, which keep a fixed sampling cadence).
  public func nextFrameChange(after elapsed: TimeInterval) -> TimeInterval? {
    guard self == .can, elapsed.isFinite else { return nil }
    let elapsed = max(0, elapsed)
    let wakeEnd = Self.canWakeStep * Double(Self.canWakeFrames)
    if elapsed < wakeEnd {
      return (Self.canWakeStep * (floor(elapsed / Self.canWakeStep) + 1)).clamped(upTo: wakeEnd)
    }
    // Blink windows are [k * period, k * period + width) for every k whose window starts after
    // `canBlinkAfter`.
    let cycle = floor(elapsed / Self.canBlinkPeriod)
    var candidates: [TimeInterval] = []
    for k in [cycle, cycle + 1] {
      let start = k * Self.canBlinkPeriod
      guard start > Self.canBlinkAfter else { continue }
      candidates.append(start)
      candidates.append(start + Self.canBlinkWidth)
    }
    return candidates.first { $0 > elapsed }
  }
  public func frame(awake: Bool, elapsed: TimeInterval, motion: Motion, reduceMotion: Bool)
    -> String
  {
    guard awake else { return "off" }
    guard motion != .off && !reduceMotion else { return stillFrame }
    let elapsed = max(0, elapsed)
    switch self {
    case .can:
      if elapsed < Self.canWakeStep * Double(Self.canWakeFrames) {
        return "wake\(min(Self.canWakeFrames - 1, Int(elapsed / Self.canWakeStep)))"
      }
      return elapsed > Self.canBlinkAfter
        && elapsed.truncatingRemainder(dividingBy: Self.canBlinkPeriod) < Self.canBlinkWidth
        ? "blink" : "on"
    case .bugEyes:
      let phase = elapsed.truncatingRemainder(dividingBy: motion == .subtle ? 10 : 5)
      if (0.25..<0.75).contains(phase) { return "look-left" }
      if (1..<1.5).contains(phase) { return "look-right" }
      return stillFrame
    case .spiralEyes:
      let phase = elapsed.truncatingRemainder(dividingBy: motion == .subtle ? 12 : 6)
      return phase < 2 ? "on\(Int(phase * 8) % 4)" : stillFrame
    case .catCans: return "on"
    }
  }
}

extension Comparable {
  fileprivate func clamped(upTo limit: Self) -> Self { min(self, limit) }
}
