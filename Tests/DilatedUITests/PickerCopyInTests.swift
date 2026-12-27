import AppKit
import DilatedControl
import Foundation
import ImageIO
import Testing

@testable import DilatedUI

@MainActor struct PickerCopyInTests {
  private func pngData() throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: 32, height: 30, bitsPerComponent: 8, bytesPerRow: 128,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue
          | CGImageAlphaInfo.premultipliedLast.rawValue))
    context.clear(CGRect(x: 0, y: 0, width: 32, height: 30))
    context.setFillColor(CGColor(gray: 0, alpha: 1))
    context.fill(CGRect(x: 8, y: 7, width: 8, height: 15))
    let data = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
    try #require(CGImageDestinationFinalize(destination))
    return data as Data
  }

  @Test func aPickedGlyphIsCopiedIntoTheStateDirectoryAndNoPathIsStored() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let outside = root.appendingPathComponent("picked", isDirectory: true)
    let state = root.appendingPathComponent("state", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let model = AppModel(endpoint: .init(stateDirectory: state), power: { .init() })
    defer { model.shutdown() }
    let source = outside.appendingPathComponent("icon.png")
    try pngData().write(to: source)
    try await model.importCustomGlyph(from: source)
    let glyph = try #require(model.settings.customGlyph)
    try FileManager.default.removeItem(at: source)
    #expect(try CustomGlyphStore(directory: state).image(glyph).size.width > 0)
    let copied = try FileManager.default.contentsOfDirectory(
      atPath: state.appendingPathComponent("glyphs").path)
    #expect(copied.count == 1)
    let saved = try String(
      contentsOf: state.appendingPathComponent("settings.json"), encoding: .utf8)
    #expect(!saved.contains(outside.path))
  }

  @Test func aPickedSoundIsCopiedIntoTheStateDirectoryAndNoPathIsStored() async throws {
    _ = NSApplication.shared
    let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    let outside = root.appendingPathComponent("picked", isDirectory: true)
    let state = root.appendingPathComponent("state", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
    let model = AppModel(endpoint: .init(stateDirectory: state), power: { .init() })
    defer { model.shutdown() }
    let source = outside.appendingPathComponent("chime.wav")
    try FeedbackSoundStore(directory: state).data(for: .awake).write(to: source)
    try await model.importFeedbackSound(from: source, for: .end)
    let sound = model.settings.feedback.endChoice
    let id = try #require(sound.customID)
    try FileManager.default.removeItem(at: source)
    #expect(!(try FeedbackSoundStore(directory: state).data(for: sound)).isEmpty)
    #expect(
      FileManager.default.fileExists(
        atPath: state.appendingPathComponent("sounds/\(id.uuidString).sound").path))
    let saved = try String(
      contentsOf: state.appendingPathComponent("settings.json"), encoding: .utf8)
    #expect(!saved.contains(outside.path))
  }
}
