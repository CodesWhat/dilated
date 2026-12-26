import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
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

  @Test func aWindowNobodyCanSeeStopsAskingForPerSecondTicks() throws {
    _ = NSApplication.shared
    FontRegistry.registerBundledFonts()
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
    defer { model.shutdown() }
    let controller = SettingsWindow(model: model)
    defer { controller.close() }
    model.start()
    controller.markPresented()
    #expect(model.scheduledTickInterval == 1)

    for (miniaturized, occlusion) in [(true, NSWindow.OcclusionState.visible), (false, [])] {
      controller.visibilityChanged(miniaturized: miniaturized, occlusion: occlusion)
      #expect(!model.settingsWindowOpen && !controller.navigation.windowVisible)
      #expect(model.nextTickInterval() > 1)
      let before = model.now
      controller.visibilityChanged(miniaturized: false, occlusion: .visible)
      #expect(model.settingsWindowOpen && controller.navigation.windowVisible)
      #expect(model.scheduledTickInterval == 1)
      #expect(model.now > before)
    }

    // The window was never put on screen, so AppKit reports it as not visible.
    controller.windowDidChangeOcclusionState(
      .init(name: NSWindow.didChangeOcclusionStateNotification, object: controller.window))
    #expect(!model.settingsWindowOpen)

    controller.windowWillClose(.init(name: NSWindow.willCloseNotification))
    controller.visibilityChanged(miniaturized: false, occlusion: .visible)
    #expect(!model.settingsWindowOpen && !controller.navigation.windowVisible)
  }

  @Test func aPausedScheduleDrawsOnceAndThenWaits() {
    let start = Date(timeIntervalSince1970: 1_000_000)
    let base = PeriodicTimelineSchedule(from: start, by: 1)
    let paused = PausableSchedule(base: base, paused: true).entries(from: start, mode: .normal)
    #expect(Array(paused.prefix(3)) == [start])
    let running = PausableSchedule(base: base, paused: false).entries(from: start, mode: .normal)
    #expect(Array(running.prefix(3)).count == 3)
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
