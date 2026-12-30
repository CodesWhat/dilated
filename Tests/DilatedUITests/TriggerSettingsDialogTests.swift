import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor struct TriggerSettingsDialogTests {
    /// The Triggers page on its own, so its dialog state can be read back.
    @MainActor private final class Page {
      private final class Box { var value: TriggersSettings? }
      let model: AppModel
      private let box = Box()
      private var host: NSHostingView<TriggersSettings>?

      init(directory: URL) throws {
        _ = NSApplication.shared
        FontRegistry.registerBundledFonts()
        model = AppModel(endpoint: .init(stateDirectory: directory), power: { .init() })
        var page = TriggersSettings(model: model)
        let box = box
        page.didAppear = { box.value = $0 }
        host = NSHostingView(rootView: page)
        host?.frame = NSRect(x: 0, y: 0, width: 760, height: 600)
        try render()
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
      func close() {
        host = nil
        box.value = nil
        model.shutdown()
      }
    }

    private func makeDirectory() -> URL {
      FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    private func rule(_ name: String) -> TriggerRule {
      TriggerRule(name: name, criteria: [.power(onBattery: false)])
    }

    @Test(arguments: [false, true])
    func deletingFromTheListAsksFirst(confirm: Bool) throws {
      let directory = makeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let stored = rule("Studio")
      try TriggerStore(directory: directory).save([stored])
      let page = try Page(directory: directory)
      defer { page.close() }
      #expect((try? page.live().find(ViewType.ConfirmationDialog.self)) == nil)
      try page.live().find(button: "Delete trigger…").tap()
      try page.render()
      #expect(page.model.triggerRules == [stored])
      let dialog = try page.live().find(ViewType.ConfirmationDialog.self)
      #expect(try dialog.title().string() == "Delete this trigger?")
      _ = try dialog.message().find(text: "Studio")
      try dialog.actions().find(button: confirm ? "Delete trigger" : "Cancel").tap()
      #expect(page.model.triggerRules == (confirm ? [] : [stored]))
    }

    /// Saved rules whose current file is unreadable, with a backup to restore.
    private func breakRules(in directory: URL) throws -> TriggerRule {
      let stored = rule("Studio")
      try TriggerStore(directory: directory).save([stored])
      try Data("not json".utf8).write(to: directory.appendingPathComponent("triggers-v2.json"))
      return stored
    }

    private func restoreAlert(_ page: Page) throws -> InspectableView<ViewType.Alert> {
      #expect((try? page.live().find(ViewType.Alert.self)) == nil)
      try page.live().find(button: "Restore last good…").tap()
      try page.render()
      let alert = try page.live().find(ViewType.Alert.self)
      #expect(try alert.title().string() == "Restore automation rules?")
      return alert
    }

    @Test(arguments: [false, true])
    func restoringABackupAsksFirst(confirm: Bool) throws {
      let directory = makeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let stored = try breakRules(in: directory)
      let page = try Page(directory: directory)
      defer { page.close() }
      let recovery = try #require(page.model.triggerRecovery)
      let alert = try restoreAlert(page)
      _ = try alert.message().find(text: recovery.confirmation)
      #expect(page.model.triggerRules.isEmpty)
      try alert.actions().find(button: confirm ? "Restore" : "Cancel").tap()
      #expect(page.model.triggerRules == (confirm ? [stored] : []))
      #expect((page.model.triggerRecovery == nil) == confirm)
    }

    @Test func aFailedRestoreShowsItsError() throws {
      let directory = makeDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      _ = try breakRules(in: directory)
      let page = try Page(directory: directory)
      defer { page.close() }
      let alert = try restoreAlert(page)
      try FileManager.default.removeItem(
        at: directory.appendingPathComponent("trigger-backups"))
      var expected = ""
      do {
        _ = try TriggerStore(directory: directory).restoreLastGood(confirmed: true)
      } catch { expected = error.localizedDescription }
      try #require(!expected.isEmpty)
      #expect((try? page.live().find(text: expected)) == nil)
      try alert.actions().find(button: "Restore").tap()
      try page.render()
      _ = try page.live().find(text: expected)
      #expect(page.model.triggerRecovery != nil && page.model.triggerRules.isEmpty)
    }
  }
#endif
