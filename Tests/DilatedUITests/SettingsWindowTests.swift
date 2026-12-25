import AppKit
import DilatedControl
import DilatedCore
import Testing

@testable import DilatedUI

@MainActor struct SettingsWindowTests {
  @Test func successfulPackagePreparationDismissesTheSheetButOtherResponsesKeepIt() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let controller = SettingsWindow(model: model)
    defer {
      controller.close()
    }
    let window = try #require(controller.window)
    for action in [ControlAction.prepareUpdate, .prepareUninstall] {
      let sheet = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
      window.beginSheet(sheet)
      defer { if window.attachedSheet != nil { window.endSheet(sheet) } }
      #expect(window.attachedSheet === sheet)
      controller.dismissSheetForPackage(.init(action: action), response: .init(ok: false))
      #expect(window.attachedSheet === sheet)
      controller.dismissSheetForPackage(.init(action: .status), response: .init(ok: true))
      #expect(window.attachedSheet === sheet)
      controller.dismissSheetForPackage(.init(action: action), response: .init(ok: true))
      #expect(window.attachedSheet == nil)
    }
  }

  @Test func theWindowIsOpaquePaperWithTheContentDirectlyInIt() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let controller = SettingsWindow(model: model)
    defer { controller.close() }
    let window = try #require(controller.window)
    #expect(window.contentView === controller.hostingViewForTesting)
    #expect(window.backgroundColor == DesignPalette.NS.bg)
    #expect(window.isOpaque && window.titlebarAppearsTransparent)
    #expect(window.styleMask.contains(.fullSizeContentView))
  }

  @Test func commandCommaOpensSettingsAndAPaneNeverOpensUnderASheet() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let controller = SettingsWindow(model: model)
    defer { controller.close() }
    let window = try #require(controller.window as? SettingsNSWindow)
    var opened = 0
    window.openSettings = { opened += 1 }
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: ",",
        charactersIgnoringModifiers: ",", isARepeat: false, keyCode: 43))
    #expect(window.performKeyEquivalent(with: event))
    #expect(opened == 1 && !window.isVisible)

    let sheet = NSWindow(contentRect: .zero, styleMask: .titled, backing: .buffered, defer: false)
    window.beginSheet(sheet)
    defer { if window.attachedSheet != nil { window.endSheet(sheet) } }
    controller.navigate(to: .about)
    #expect(controller.navigation.pane == nil)
    window.endSheet(sheet)
    controller.navigate(to: .about)
    #expect(controller.navigation.pane == .about && controller.navigation.page == .overview)
    controller.navigate(to: .closedLid)
    #expect(controller.navigation.pane == nil && controller.navigation.page == .closedLid)
  }
}
