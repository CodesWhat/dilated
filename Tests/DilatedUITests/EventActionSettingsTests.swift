import AppKit
import DilatedCore
import Foundation
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

@MainActor struct EventActionSettingsTests {
  private let secret = EventAction(event: .holdEnded, kind: .shortcut, name: "Quiet Zebra Lamp")

  private func reload(_ fixture: EventFixture) -> AppModel {
    AppModel(
      endpoint: .init(stateDirectory: fixture.directory), power: { .init() },
      assertions: EventAssertions(), closedLid: inertClosedLid(),
      closedLidPermission: readyPermissionModel(), eventRunner: FakeEventRunner())
  }

  @Test func actionsSurviveARelaunch() {
    let fixture = EventFixture()
    defer { fixture.close() }
    #expect(fixture.model.settings.eventActions.isEmpty)
    fixture.model.settings.eventActions = actionPerEvent
    let again = reload(fixture)
    defer { again.shutdown() }
    #expect(again.settings.eventActions == actionPerEvent)
  }

  @Test func olderSettingsHaveNoActionsAndABadEntryKeepsTheRest() throws {
    #expect(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)).eventActions == [])
    var saved = AppSettings()
    saved.defaultMinutes = 45
    saved.eventActions = [secret]
    var object = try #require(
      try JSONSerialization.jsonObject(with: JSONEncoder().encode(saved)) as? [String: Any])
    let entries = try #require(object["eventActions"] as? [Any])
    object["eventActions"] = [["event": "hold-ended"], "junk"] + entries
    let decoded = try JSONDecoder().decode(
      AppSettings.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(decoded.eventActions == [secret] && decoded.defaultMinutes == 45)
  }

  @Test func savingRefusesAnInvalidList() {
    let fixture = EventFixture()
    defer { fixture.close() }
    var bad = secret
    bad.name = ""
    fixture.model.settings.eventActions = [bad]
    #expect(fixture.model.settings.eventActions.isEmpty)
    #expect(fixture.model.message?.hasPrefix("Couldn't save settings: ") == true)
  }

  @Test func thePreferencesFileLeavesActionsOutAndKeepsTheLocalOnes() throws {
    var local = AppSettings()
    local.eventActions = [secret]
    let data = try SettingsProfile(settings: local).encoded()
    #expect(!String(decoding: data, as: UTF8.self).contains(secret.name))
    #expect(!String(decoding: data, as: UTF8.self).contains("eventActions"))
    let applied = try SettingsProfile.decode(data).applying(to: local)
    #expect(applied.eventActions == [secret])
  }

  @Test func diagnosticsNeverCarryTheNames() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.begin([secret])
    fixture.runner.failure = "Nope"
    fixture.model.runEventAction(secret)
    try await eventually { fixture.model.eventActionIssue != nil }
    let export = fixture.model.diagnosticsExport()
    let text = String(decoding: try export.encoded(), as: UTF8.self)
    #expect(!text.contains(secret.name))
  }

  @Test func aRowIsSavedOnlyOnceItIsValid() throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    let editor = EventActionEditor(model: fixture.model)
    editor.add()
    let id = try #require(editor.rows.first?.id)
    editor.setEvent(id, .holdEnded)
    editor.setName(id, "  Lamp ")
    #expect(fixture.model.settings.eventActions.isEmpty)
    editor.save()
    #expect(
      fixture.model.settings.eventActions == [
        EventAction(id: id, event: .holdEnded, kind: .shortcut, name: "Lamp")
      ])
    #expect(editor.row(id)?.name == "Lamp")
    editor.setKind(id, .shortcut)
    #expect(editor.row(id)?.name == "Lamp")
    editor.setKind(id, .script)
    #expect(editor.row(id)?.name == "" && fixture.model.settings.eventActions.isEmpty)
    editor.chooseScript(id, "notify.sh")
    #expect(fixture.model.settings.eventActions.map(\.name) == ["notify.sh"])
    editor.remove(id)
    #expect(editor.rows.isEmpty && fixture.model.settings.eventActions.isEmpty)
    editor.setName(UUID(), "nobody")
    #expect(editor.rows.isEmpty)
  }

  @Test func theListStopsAtTwenty() {
    let fixture = EventFixture()
    defer { fixture.close() }
    let editor = EventActionEditor(model: fixture.model)
    for _ in 0..<EventAction.limit { editor.add() }
    #expect(!editor.canAdd)
    editor.add()
    #expect(editor.rows.count == 20)
  }

  @Test func runNowSavesFirstAndSkipsAnUnfinishedRow() async throws {
    let fixture = EventFixture()
    defer { fixture.close() }
    let editor = EventActionEditor(model: fixture.model)
    editor.add()
    let id = try #require(editor.rows.first?.id)
    editor.run(id)
    editor.run(UUID())
    #expect(fixture.model.eventDispatcher.isIdle)
    editor.setName(id, "Lamp")
    editor.run(id)
    try await eventually { fixture.runner.runs.count == 1 }
    #expect(fixture.runner.runs.first?.arguments == ["hold-started", "", ""])
    #expect(fixture.model.settings.eventActions.map(\.name) == ["Lamp"])
  }

  @Test func theScriptListComesFromTheFolderAndKeepsAMissingChoice() {
    let fixture = EventFixture()
    defer { fixture.close() }
    let editor = EventActionEditor(model: fixture.model)
    #expect(editor.scripts.isEmpty)
    fixture.runner.files = ["a.sh"]
    editor.openFolder()
    #expect(fixture.runner.folderOpens == 1 && editor.scripts == ["a.sh"])
    var row = EventAction(event: .holdStarted, kind: .script, name: "")
    #expect(editor.choices(for: row) == ["a.sh"])
    row.name = "a.sh"
    #expect(editor.choices(for: row) == ["a.sh"])
    row.name = "gone.sh"
    #expect(editor.choices(for: row) == ["a.sh", "gone.sh"])
  }

  private func button(
    _ view: EventActionGroup, _ label: String
  ) throws -> InspectableView<ViewType.Button> {
    try view.inspect().find(ViewType.Button.self) {
      try $0.accessibilityLabel().string() == label
    }
  }
  private func picker(
    _ view: EventActionGroup, _ label: String
  ) throws -> InspectableView<ViewType.Picker> {
    try view.inspect().find(ViewType.Picker.self) {
      try $0.accessibilityLabel().string() == label
    }
  }

  @Test func theGroupStartsEmptyAndItsControlsEditTheRows() async throws {
    _ = NSApplication.shared
    let fixture = EventFixture()
    defer { fixture.close() }
    fixture.runner.files = ["notify.sh"]
    let editor = EventActionEditor(model: fixture.model)
    editor.reloadScripts()
    let view = EventActionGroup(editor: editor)
    _ = try view.inspect().find(text: "When something happens")
    _ = try view.inspect().find(text: "No actions yet. Add one to run a Shortcut or script.")
    try button(view, "Add event action").tap()
    let id = try #require(editor.rows.first?.id)
    #expect(try button(view, "Run action 1 now").isDisabled())
    let field = try view.inspect().find(ViewType.TextField.self)
    #expect(try field.accessibilityLabel().string() == "Shortcut name for action 1")
    try field.setInput("Lamp")
    #expect(try field.input() == "Lamp")
    try field.callOnSubmit()
    #expect(fixture.model.settings.eventActions.map(\.name) == ["Lamp"])
    try picker(view, "Event for action 1").select(value: EventAction.Event.holdEnded)
    let chosen = try picker(view, "Event for action 1").selectedValue(EventAction.Event.self)
    #expect(chosen == .holdEnded)
    try button(view, "Run action 1 now").tap()
    try await eventually { fixture.runner.runs.count == 1 }
    try picker(view, "Type of action 1").select(value: EventAction.Kind.script)
    #expect(try picker(view, "Type of action 1").selectedValue(EventAction.Kind.self) == .script)
    try picker(view, "Script for action 1").select(value: "notify.sh")
    #expect(try picker(view, "Script for action 1").selectedValue(String.self) == "notify.sh")
    #expect(fixture.model.settings.eventActions.map(\.name) == ["notify.sh"])
    #expect(editor.row(id)?.kind == .script)
    try button(view, "Open scripts folder").tap()
    #expect(fixture.runner.folderOpens == 1)
    try button(view, "Remove action 1").tap()
    #expect(editor.rows.isEmpty && fixture.model.settings.eventActions.isEmpty)
  }

  @Test func theGroupShowsProblemsAndTheLastIssue() throws {
    _ = NSApplication.shared
    let fixture = EventFixture()
    defer { fixture.close() }
    let editor = EventActionEditor(model: fixture.model)
    editor.add()
    editor.setName(try #require(editor.rows.first?.id), String(repeating: "a", count: 201))
    fixture.model.eventActionIssue = "Lamp: Nope"
    let view = EventActionGroup(editor: editor)
    _ = try view.inspect().find(text: "Use a name of 1 to 200 characters.")
    _ = try view.inspect().find(text: "Lamp: Nope")
  }

  @Test func typedNamesAreKeptWhenThePageGoesAway() throws {
    _ = NSApplication.shared
    let fixture = EventFixture()
    defer { fixture.close() }
    let editor = EventActionEditor(model: fixture.model)
    editor.add()
    let id = try #require(editor.rows.first?.id)
    let view = EventActionGroup(editor: editor)
    let group = try view.inspect().find(ViewType.VStack.self)
    fixture.runner.files = ["new.sh"]
    try group.callOnAppear()
    #expect(editor.scripts == ["new.sh"])
    editor.setName(id, "Lamp")
    try group.callOnChange(oldValue: UUID?.some(id), newValue: UUID?.none)
    #expect(fixture.model.settings.eventActions.map(\.name) == ["Lamp"])
    editor.setName(id, "Fan")
    try group.callOnDisappear()
    #expect(fixture.model.settings.eventActions.map(\.name) == ["Fan"])
  }
}
