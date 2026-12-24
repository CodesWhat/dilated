import AppKit
import DilatedCore
import Observation
import SwiftUI

/// The rows on screen. A row is only saved once it's valid, so a half-typed one never runs.
@MainActor @Observable final class EventActionEditor {
  @ObservationIgnored let model: AppModel
  private(set) var rows: [EventAction]
  private(set) var scripts: [String] = []

  init(model: AppModel) {
    self.model = model
    rows = model.settings.eventActions
  }

  var canAdd: Bool { rows.count < EventAction.limit }

  func add() {
    guard canAdd else { return }
    rows.append(EventAction(event: .holdStarted, kind: .shortcut, name: ""))
  }
  func remove(_ id: UUID) {
    rows.removeAll { $0.id == id }
    save()
  }
  func row(_ id: UUID) -> EventAction? { rows.first { $0.id == id } }
  func setEvent(_ id: UUID, _ event: EventAction.Event) {
    change(id) { $0.event = event }
    save()
  }
  /// A Shortcut's name isn't a file name, so switching kind starts the name over.
  func setKind(_ id: UUID, _ kind: EventAction.Kind) {
    guard row(id)?.kind != kind else { return }
    change(id) {
      $0.kind = kind
      $0.name = ""
    }
    save()
  }
  /// Typing only changes the row. `save()` runs on Return and when the field loses focus.
  func setName(_ id: UUID, _ name: String) { change(id) { $0.name = name } }
  func chooseScript(_ id: UUID, _ name: String) {
    setName(id, name)
    save()
  }
  /// The folder's files, plus the saved one when it has gone missing so the picker can show it.
  func choices(for row: EventAction) -> [String] {
    row.name.isEmpty || scripts.contains(row.name) ? scripts : scripts + [row.name]
  }
  func save() {
    for index in rows.indices where rows[index].kind == .shortcut {
      let trimmed = rows[index].name.trimmingCharacters(in: .whitespacesAndNewlines)
      if trimmed != rows[index].name { rows[index].name = trimmed }
    }
    let valid = rows.filter { $0.validationMessage == nil }
    guard valid != model.settings.eventActions else { return }
    model.settings.eventActions = valid
  }
  func run(_ id: UUID) {
    save()
    guard let row = row(id), row.validationMessage == nil else { return }
    model.runEventAction(row)
  }
  func reloadScripts() { scripts = model.eventScripts() }
  func openFolder() {
    model.openEventScriptsFolder()
    reloadScripts()
  }
  private func change(_ id: UUID, _ edit: (inout EventAction) -> Void) {
    guard let index = rows.firstIndex(where: { $0.id == id }) else { return }
    edit(&rows[index])
  }
}

@MainActor struct EventActionSettings: View {
  @State private var editor: EventActionEditor

  init(model: AppModel) { _editor = State(initialValue: EventActionEditor(model: model)) }

  var body: some View { EventActionGroup(editor: editor) }
}

@MainActor struct EventActionGroup: View {
  let editor: EventActionEditor
  @FocusState private var focused: UUID?

  var body: some View {
    VStack(spacing: 0) { group }
      .onChange(of: focused) { editor.save() }
      .onAppear { editor.reloadScripts() }
      .onDisappear { editor.save() }
      // Someone adds a script in Finder and comes back.
      .onReceive(
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
      ) { _ in editor.reloadScripts() }
  }

  private var group: some View {
    SettingsGroup(
      eyebrow: "WHEN SOMETHING HAPPENS",
      footer:
        "Scripts get three arguments: the event, the hold or agent name, and why it ended. Shortcuts get no input."
    ) {
      if editor.rows.isEmpty {
        SettingsNote(text: "No actions yet. Add one to run a Shortcut or script.")
      }
      ForEach(Array(editor.rows.enumerated()), id: \.element.id) { index, row in
        actionRow(row, number: index + 1)
      }
      HStack(spacing: 8) {
        Button("Add action") { editor.add() }.disabled(!editor.canAdd).fixedSize()
          .accessibilityLabel("Add event action")
        Button("Open scripts folder") { editor.openFolder() }.fixedSize()
          .accessibilityLabel("Open scripts folder")
        Spacer(minLength: 0)
      }
      if let issue = editor.model.eventActionIssue {
        SettingsNote(verbatim: issue, tone: DesignPalette.danger)
      }
    }
  }

  private func actionRow(_ row: EventAction, number: Int) -> some View {
    let id = row.id
    return VStack(alignment: .leading, spacing: 6) {
      SettingsRow(title: "Action \(number)") {
        Picker(
          "Event for action \(number)",
          selection: Binding(
            get: { editor.row(id)?.event ?? row.event }, set: { editor.setEvent(id, $0) })
        ) {
          ForEach(EventAction.Event.offered, id: \.self) { Text(verbatim: $0.title).tag($0) }
        }.labelsHidden().fixedSize().accessibilityLabel("Event for action \(number)")
        Picker(
          "Type of action \(number)",
          selection: Binding(
            get: { editor.row(id)?.kind ?? row.kind }, set: { editor.setKind(id, $0) })
        ) {
          ForEach(EventAction.Kind.allCases, id: \.self) { Text(verbatim: $0.title).tag($0) }
        }.labelsHidden().fixedSize().accessibilityLabel("Type of action \(number)")
      }
      HStack(spacing: 8) {
        let name = Binding(
          get: { editor.row(id)?.name ?? "" },
          set: {
            row.kind == .shortcut ? editor.setName(id, $0) : editor.chooseScript(id, $0)
          })
        if row.kind == .shortcut {
          TextField("Shortcut name", text: name).focused($focused, equals: id)
            .onSubmit { editor.save() }
            .accessibilityLabel("Shortcut name for action \(number)")
        } else {
          Picker("Script for action \(number)", selection: name) {
            Text("Choose a script").tag("")
            ForEach(editor.choices(for: row), id: \.self) { Text(verbatim: $0).tag($0) }
          }.labelsHidden().accessibilityLabel("Script for action \(number)")
          Spacer(minLength: 0)
        }
        Button("Run now") { editor.run(id) }.disabled(row.validationMessage != nil).fixedSize()
          .accessibilityLabel("Run action \(number) now")
        Button("Remove") { editor.remove(id) }.fixedSize()
          .accessibilityLabel("Remove action \(number)")
      }
      if !row.name.isEmpty, let problem = row.validationMessage {
        SettingsNote(verbatim: problem, tone: DesignPalette.danger)
      }
    }
  }
}
