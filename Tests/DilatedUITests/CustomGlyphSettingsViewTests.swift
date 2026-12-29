import AppKit
import DilatedCore
import Foundation
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor struct CustomGlyphSettingsViewTests {
    private static let unloadable = "The saved PNG couldn't be loaded. Import it again."

    enum Saved: CaseIterable { case nothing, active, both }

    @Test(arguments: Saved.allCases)
    func theButtonsFollowWhichIconsAreSaved(_ saved: Saved) async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = pageModel(directory)
      defer { model.shutdown() }
      if saved != .nothing { model.settings.customGlyph = try glyph("Active", in: directory) }
      if saved == .both { model.settings.customIdleGlyph = try glyph("Idle", in: directory) }
      let page = try await glyphPage(model)
      defer { page.close() }
      #expect(page.hasButton("Remove icons") == (saved != .nothing))
      #expect(page.hasButton("Remove idle PNG") == (saved == .both))
      #expect(try page.button("Import idle PNG…").isDisabled() == (saved == .nothing))
      #expect(try page.toggle("Use imported PNGs").isDisabled() == (saved == .nothing))
    }

    @Test(arguments: ["Remove icons", "Remove idle PNG"])
    func removingDeletesOnlyWhatTheButtonNames(_ title: String) async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = pageModel(directory)
      defer { model.shutdown() }
      let active = try glyph("Active", in: directory)
      model.settings.customGlyph = active
      model.settings.customIdleGlyph = try glyph("Idle", in: directory)
      model.settings.useCustomGlyph = true
      let page = try await glyphPage(model)
      defer { page.close() }

      try page.button(title).tap()
      try page.render()

      let all = title == "Remove icons"
      #expect(model.settings.customGlyph == (all ? nil : active))
      #expect(model.settings.customIdleGlyph == nil)
      #expect(model.settings.useCustomGlyph != all)
      let files = try FileManager.default.contentsOfDirectory(
        atPath: directory.appendingPathComponent("glyphs").path)
      #expect(files == (all ? [] : ["\(active.id.uuidString).png"]))
      #expect(page.hasButton("Remove icons") != all)
      #expect(!page.hasButton("Remove idle PNG"))
    }

    @Test(arguments: ["Remove icons", "Remove idle PNG"])
    func aFailedRemovalShowsItsErrorUntilOneSucceeds(_ title: String) async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = pageModel(directory)
      defer { model.shutdown() }
      model.settings.customGlyph = try glyph("Active", in: directory)
      model.settings.customIdleGlyph = try glyph("Idle", in: directory)
      try blockSettings(in: directory)
      // A save that can't happen changes nothing, so the model names the same error safely.
      var expected = ""
      do { try model.removeCustomIdleGlyph() } catch { expected = error.localizedDescription }
      try #require(!expected.isEmpty)
      let page = try await glyphPage(model)
      defer { page.close() }
      #expect(try !page.texts().contains(expected))

      try page.button(title).tap()
      try page.render()
      #expect(try page.texts().contains(expected))
      #expect(model.settings.customGlyph != nil && model.settings.customIdleGlyph != nil)

      try FileManager.default.removeItem(at: directory.appendingPathComponent("settings.json"))
      try page.button(title).tap()
      try page.render()
      #expect(try !page.texts().contains(expected))
      #expect(model.settings.customIdleGlyph == nil)
    }

    @Test(arguments: [CustomGlyphVariant.active, .idle], [false, true])
    func anUnreadableSavedPNGSaysToImportItAgain(_ variant: CustomGlyphVariant, missing: Bool)
      async throws
    {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = pageModel(directory)
      defer { model.shutdown() }
      let active = try glyph("Active", in: directory)
      let idle = try glyph("Idle", in: directory)
      model.settings.customGlyph = active
      model.settings.customIdleGlyph = idle
      let broken = variant == .active ? active : idle
      let file = directory.appendingPathComponent("glyphs/\(broken.id.uuidString).png")
      if missing {
        try FileManager.default.removeItem(at: file)
      } else {
        try Data("not a png".utf8).write(to: file)
      }
      let page = try await glyphPage(model)
      defer { page.close() }

      #expect(try await stallTolerantWait { try page.texts().contains(Self.unloadable) })
      let texts = try page.texts()
      // Only the broken icon's row swaps its caption for the problem.
      #expect(texts.contains("Active PNG") == (variant == .idle))
      #expect(texts.contains("Idle PNG (optional)") == (variant == .active))
    }

    @Test func theModelsIconProblemIsShown() async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = pageModel(directory)
      defer { model.shutdown() }
      model.settings.useCustomGlyph = true
      model.settings.customGlyph = .init(id: UUID(), name: "Gone")
      _ = model.menuGlyphImage(frame: "off")
      let issue = try #require(model.customGlyphIssue)
      let page = try await glyphPage(model)
      defer { page.close() }
      #expect(try page.texts().contains(issue))

      model.settings.useCustomGlyph = false
      _ = model.menuGlyphImage(frame: "off")
      try page.render()
      #expect(try !page.texts().contains(issue))
    }

    private func glyphPage(_ model: AppModel) async throws
      -> MountedPage<CustomGlyphSettingsView>
    {
      try await MountedPage(CustomGlyphSettingsView(model: model)) { $0.didAppear = $1 }
    }

    private func glyph(_ name: String, in directory: URL) throws -> CustomGlyph {
      _ = NSApplication.shared
      let bundled = try #require(Glyph.bugEyes.image(frame: "on0"))
      let bitmap = try #require(bundled.representations.last as? NSBitmapImageRep)
      let data = try #require(bitmap.representation(using: .png, properties: [:]))
      return try CustomGlyphStore(directory: directory).save(data, name: name)
    }
  }
#endif
