import AppKit
import DilatedCore
import Foundation
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  /// A settings page hosted off screen, so its state can be driven and read back.
  @MainActor final class MountedPage<Page: View> {
    private final class Box { var value: Page? }
    private let box = Box()
    private var host: NSHostingView<Page>?

    init(_ page: Page, seam: (inout Page, @escaping (Page) -> Void) -> Void) async throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      var page = page
      let box = box
      seam(&page) { box.value = $0 }
      host = NSHostingView(rootView: page)
      host?.frame = NSRect(x: 0, y: 0, width: 760, height: 900)
      try render()
      #expect(try await stallTolerantWait { box.value != nil })
    }
    func render() throws {
      let view = try #require(host)
      view.layoutSubtreeIfNeeded()
      let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
      view.cacheDisplay(in: view.bounds, to: bitmap)
    }
    func live() throws -> InspectableView<ViewType.ClassifiedView> {
      try #require(box.value).inspect()
    }
    func texts() throws -> [String] {
      try live().findAll(ViewType.Text.self).compactMap { try? $0.string() }
    }
    func button(_ title: String) throws -> InspectableView<ViewType.Button> {
      try live().find(button: title)
    }
    func hasButton(_ title: String) -> Bool { (try? button(title)) != nil }
    func toggle(_ label: String) throws -> InspectableView<ViewType.Toggle> {
      try live().find(ViewType.Toggle.self) { try $0.labelView().text().string() == label }
    }
    /// The picker inside the popup with this accessibility label.
    func popup(_ title: String) throws -> InspectableView<ViewType.Picker> {
      try live().find(ViewType.Menu.self) { try $0.accessibilityLabel().string() == title }
        .find(ViewType.Picker.self)
    }
    func close() {
      host = nil
      box.value = nil
    }
  }

  @MainActor private final class IdleAssertions: AssertionControlling {
    var activeTypes: Set<String> = []
    func synchronize(holds: [Hold], now: Date) throws {}
    func releaseAll() {}
  }

  /// A model that only touches `directory`, with nothing native behind its power controls.
  @MainActor func pageModel(_ directory: URL) -> AppModel {
    AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: IdleAssertions(), closedLid: inertClosedLid(),
      helperMigration: inertMigration(directory),
      closedLidPermission: missingPermissionModel())
  }

  func pageDirectory() throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return directory
  }

  /// A folder where the settings file goes makes every settings save fail.
  func blockSettings(in directory: URL) throws {
    let file = directory.appendingPathComponent("settings.json")
    if FileManager.default.fileExists(atPath: file.path) {
      try FileManager.default.removeItem(at: file)
    }
    try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
  }
#endif
