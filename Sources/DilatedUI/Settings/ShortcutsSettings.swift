import AppKit
import Carbon.HIToolbox
import SwiftUI

@MainActor struct ShortcutsSettings: View {
  @Bindable var model: AppModel
  @State private var editing: ShortcutAction?
  var onDismiss: () -> Void = {}

  init(model: AppModel, editing: ShortcutAction? = nil, onDismiss: @escaping () -> Void = {}) {
    self.onDismiss = onDismiss
    self.model = model
    _editing = State(initialValue: editing)
  }

  static func accessibilityValue(for shortcut: AwakeShortcut?) -> String {
    shortcut?.displayName ?? String(localized: "Not assigned")
  }

  static func passesRecorderKeyThrough(keyCode: UInt16, modifiers: NSEvent.ModifierFlags) -> Bool {
    [UInt16(kVK_Tab), UInt16(kVK_Return), UInt16(kVK_Space)].contains(keyCode)
      && modifiers.isDisjoint(with: [.command, .control, .option])
  }

  /// Plain Command-Q. The recorder leaves it to the Quit command.
  static func isQuitKey(characters: String?, modifiers: NSEvent.ModifierFlags) -> Bool {
    modifiers.intersection([.command, .control, .option, .shift]) == .command
      && characters?.lowercased() == "q"
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      shortcutGroup("Start", [.toggle, .startDefault, .start15, .start60])
      shortcutGroup("End", [.stop])
      shortcutGroup("Display and menu", [.toggleDisplay, .openMenu])
      SettingsNote(
        text:
          "Use Control or Command. No Accessibility permission needed. Manual starts still work while automation is paused."
      )
    }
    .sheet(item: $editing, onDismiss: onDismiss) { action in
      ShortcutRecorderView(model: model, action: action)
    }
  }
  private func shortcutGroup(_ title: LocalizedStringResource, _ actions: [ShortcutAction])
    -> some View
  {
    SettingsGroup(eyebrow: title) {
      ForEach(actions) { action in
        let shortcut = model.settings.shortcuts[action]
        SettingsRow(
          .shortcut(action),
          detail: shortcut == nil
            ? String(localized: "Not assigned") : SettingRow.shortcut(action).detail,
          keys: shortcut?.displayName
        ) {
          Button(
            shortcut == nil ? String(localized: "Record shortcut…") : String(localized: "Change…")
          ) {
            editing = action
          }
          .accessibilityIdentifier("shortcut." + action.rawValue)
          .accessibilityLabel("Shortcut for \(action.label)")
          .accessibilityValue(Self.accessibilityValue(for: shortcut))
          .designColumnControl()
        }
      }
    }

  }
}

@MainActor struct ShortcutRecorderView: View {
  @Bindable var model: AppModel
  let action: ShortcutAction
  @Environment(\.dismiss) private var dismiss
  @State private var draft: AwakeShortcut?
  @State private var recording = true
  @State private var monitor: Any?
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Keyboard shortcut").font(DesignFont.heading(SettingsFont.sheetTitle))
      Text(verbatim: action.label).font(DesignFont.sans(SettingsFont.body, .semibold))
      Button {
        recording = true
        error = nil
      } label: {
        Group {
          if recording {
            Text("Press a key combination…")
          } else if let draft {
            Keycaps(shortcut: draft.displayName)
          } else {
            Text("Not assigned")
          }
        }
        .frame(maxWidth: .infinity, minHeight: 64).settingsSurface().contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(
        recording
          ? String(localized: "Press a key combination…")
          : draft?.displayName ?? String(localized: "Not assigned"))
      Text(
        verbatim: error
          ?? String(
            localized:
              "Include Control or Command, then release the keys. Escape cancels. Dilated's global shortcuts are paused while this sheet is open."
          )
      )
      .fixedSize(horizontal: false, vertical: true).foregroundStyle(
        error == nil ? DesignPalette.ink2 : DesignPalette.danger)
      HStack {
        Button("Clear") {
          draft = nil
          recording = false
          error = nil
        }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save", action: save).buttonStyle(.designPrimary).keyboardShortcut(.defaultAction)
          .disabled(recording)
      }
    }
    .designSheet().frame(width: 480)
    .onAppear {
      draft = model.settings.shortcuts[action]
      model.shortcutRecording = true
      monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
        let consumed = MainActor.assumeIsolated {
          guard recording else { return false }
          if ShortcutsSettings.isQuitKey(
            characters: event.charactersIgnoringModifiers, modifiers: event.modifierFlags)
          {
            return false
          }
          if ShortcutsSettings.passesRecorderKeyThrough(
            keyCode: event.keyCode, modifiers: event.modifierFlags)
          {
            recording = false
            error = nil
            return false
          }
          if event.keyCode == 53 {
            dismiss()
            return true
          }
          if let shortcut = AwakeShortcut(event: event) {
            draft = shortcut
            recording = false
            error = nil
          } else if !event.isARepeat {
            error = String(localized: "Include Control or Command with a key.")
          }
          return true
        }
        return consumed ? nil : event
      }
    }
    .onDisappear {
      if let monitor { NSEvent.removeMonitor(monitor) }
      monitor = nil
      model.shortcutRecording = false
    }
  }
  private func save() {
    model.shortcutRecording = false
    do {
      try model.assignShortcut(draft, to: action)
      dismiss()
    } catch {
      self.error = error.localizedDescription
      model.shortcutRecording = true
    }
  }
}
