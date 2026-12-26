// Adapted from CodesWhat/Mouthtype, authored by Scott Benson, relicensed under MIT.
import AppKit
import SwiftUI

extension EnvironmentValues {
  /// A lone button in a row's control column takes the column's width.
  @Entry var designFillsColumn = false
  /// The page behind the Settings panel is disabled, but only the scrim should dim it.
  @Entry var designBehindPanel = false
}

extension View {
  func designColumnControl() -> some View { environment(\.designFillsColumn, true) }
}

/// Secondary (surface with a hairline), primary (yellow) and quiet (bare text) buttons.
struct DesignButtonStyle: ButtonStyle {
  enum Kind { case secondary, primary, quiet }
  var kind = Kind.secondary

  func makeBody(configuration: Configuration) -> some View {
    Face(kind: kind, configuration: configuration)
  }

  private struct Face: View {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.designFillsColumn) private var fillsColumn
    @Environment(\.controlSize) private var controlSize
    @Environment(\.designBehindPanel) private var behindPanel
    let kind: Kind
    let configuration: ButtonStyleConfiguration

    private var ink: Color {
      if configuration.role == .destructive { return DesignPalette.danger }
      switch kind {
      case .primary: return DesignPalette.onAccent
      case .secondary: return DesignPalette.ink
      case .quiet: return DesignPalette.ink2
      }
    }
    private var fill: Color {
      switch kind {
      case .primary: DesignPalette.accent
      case .secondary: DesignPalette.surface
      case .quiet: .clear
      }
    }

    var body: some View {
      let shape = RoundedRectangle(cornerRadius: SettingsTheme.cornerRadius)
      configuration.label
        .font(DesignFont.sans(SettingsFont.control, kind == .primary ? .semibold : .medium))
        .foregroundStyle(ink)
        .multilineTextAlignment(.center)
        .padding(.horizontal, controlSize == .large ? 26 : kind == .quiet ? 9 : 14)
        .padding(.vertical, 4)
        .frame(
          minWidth: fillsColumn ? SettingsTheme.controlColumn : nil,
          minHeight: controlSize == .large ? 48 : SettingsTheme.controlHeight
        )
        .background(fill, in: shape)
        .overlay {
          if kind == .secondary { shape.strokeBorder(DesignPalette.hair, lineWidth: 1) }
        }
        .overlay { if configuration.isPressed { shape.fill(DesignPalette.sel) } }
        .contentShape(shape)
        .opacity(isEnabled || behindPanel ? 1 : 0.45)
    }
  }
}

extension ButtonStyle where Self == DesignButtonStyle {
  static var design: DesignButtonStyle { DesignButtonStyle() }
  static var designPrimary: DesignButtonStyle { DesignButtonStyle(kind: .primary) }
  static var designQuiet: DesignButtonStyle { DesignButtonStyle(kind: .quiet) }
}

/// The 46 x 27 switch. The knob's side and colour both change, so state doesn't rest on colour alone.
/// A button underneath, so Space toggles it; VoiceOver gets a native toggle.
struct DesignSwitchStyle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View { Switch(configuration: configuration) }

  private struct Switch: View {
    @Environment(\.labelsVisibility) private var labels
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.designBehindPanel) private var behindPanel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let configuration: ToggleStyleConfiguration

    var body: some View {
      Button {
        configuration.isOn.toggle()
      } label: {
        HStack(spacing: 12) {
          if labels != .hidden {
            configuration.label.fixedSize(horizontal: false, vertical: true)
              .frame(maxWidth: .infinity, alignment: .leading)
          }
          track
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityRepresentation {
        Toggle(isOn: configuration.$isOn) { configuration.label }.toggleStyle(.switch)
      }
    }

    private var track: some View {
      ZStack(alignment: configuration.isOn ? .trailing : .leading) {
        // The dark edge is a second fill: a stroked capsule draws stray ticks at its ends.
        Capsule().fill(configuration.isOn ? DesignPalette.mark : DesignPalette.switchOff)
        if configuration.isOn { Capsule().fill(DesignPalette.accent).padding(1.5) }
        Circle().fill(configuration.isOn ? DesignPalette.onAccent : .white)
          .frame(width: 23, height: 23)
          .shadow(color: .black.opacity(0.3), radius: 1, y: 1).padding(2)
      }
      .frame(width: 46, height: 27)
      .opacity(isEnabled || behindPanel ? 1 : 0.45)
      .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: configuration.isOn)
    }
  }
}

struct DesignChoice<Value: Hashable> {
  let label: String
  let value: Value
  init(_ label: String, _ value: Value) {
    self.label = label
    self.value = value
  }
}

/// A popup in the control column: 184 wide and 36 high, wider when its value is longer.
struct DesignPopup<Value: Hashable>: View {
  @Environment(\.isEnabled) private var isEnabled
  @Environment(\.designBehindPanel) private var behindPanel
  /// The accessibility label. The current choice is its value.
  let title: String
  @Binding var selection: Value
  let choices: [DesignChoice<Value>]

  private var current: String { choices.first { $0.value == selection }?.label ?? "" }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: SettingsTheme.cornerRadius)
    Menu {
      Picker(title, selection: $selection) {
        ForEach(choices, id: \.value) { Text(verbatim: $0.label).tag($0.value) }
      }
      .pickerStyle(.inline).labelsHidden().accessibilityLabel(title)
    } label: {
      HStack(spacing: 10) {
        Text(verbatim: current).font(DesignFont.sans(SettingsFont.control))
          .foregroundStyle(DesignPalette.ink)
        Spacer(minLength: 0)
        Image(systemName: "chevron.up.chevron.down").font(.system(size: 10, weight: .semibold))
          .foregroundStyle(DesignPalette.ink2).accessibilityHidden(true)
      }
      .padding(.leading, 12).padding(.trailing, 10)
      .frame(minWidth: SettingsTheme.controlColumn, minHeight: SettingsTheme.controlHeight)
      .background(DesignPalette.surface, in: shape)
      .overlay(shape.strokeBorder(DesignPalette.hair, lineWidth: 1))
      .contentShape(shape)
    }
    .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
    .opacity(isEnabled || behindPanel ? 1 : 0.45)
    .accessibilityLabel(title).accessibilityValue(current)
  }
}

extension View {
  /// A text field in the same frame as the popups and buttons.
  func designField() -> some View {
    let shape = RoundedRectangle(cornerRadius: SettingsTheme.cornerRadius)
    return textFieldStyle(.plain).font(DesignFont.sans(SettingsFont.control))
      .padding(.horizontal, 11).frame(minHeight: SettingsTheme.controlHeight)
      .background(DesignPalette.surface, in: shape)
      .overlay(shape.strokeBorder(DesignPalette.hair, lineWidth: 1))
  }

  /// Sheets are their own windows, so they ask for the window's control styles again.
  func designSheet() -> some View {
    padding(24).font(DesignFont.sans(SettingsFont.body)).foregroundStyle(DesignPalette.ink)
      .tint(SettingsTheme.control).toggleStyle(DesignSwitchStyle()).buttonStyle(.design)
      .menuStyle(.button).background(DesignPalette.panel)
  }
}

/// A shortcut as one cap per key.
struct Keycaps: View {
  let shortcut: String

  static func keys(_ shortcut: String) -> [String] {
    let modifiers = shortcut.prefix { "⌃⌥⇧⌘".contains($0) }
    let key = String(shortcut.dropFirst(modifiers.count))
    return modifiers.map(String.init) + (key.isEmpty ? [] : [key])
  }

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 6)
    HStack(spacing: 6) {
      ForEach(Array(Self.keys(shortcut).enumerated()), id: \.offset) { _, key in
        Text(verbatim: key).font(DesignFont.mono(SettingsFont.minimum))
          .padding(.horizontal, 8).frame(minWidth: 28, minHeight: 27)
          .background(DesignPalette.surface, in: shape)
          .overlay(shape.strokeBorder(DesignPalette.hair, lineWidth: 1))
      }
    }
    .accessibilityElement(children: .ignore).accessibilityLabel(shortcut)
  }
}

/// A page or pane title, its summary line, and room for the page's main action.
struct DesignPageHeader<Trailing: View>: View {
  let title: String
  var detail: String?
  let identifier: String
  @ViewBuilder var trailing: () -> Trailing

  var body: some View {
    HStack(alignment: .top, spacing: 16) {
      VStack(alignment: .leading, spacing: 6) {
        Text(verbatim: title).font(DesignFont.heading(SettingsFont.title))
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityAddTraits(.isHeader).accessibilityIdentifier(identifier)
        if let detail {
          Text(verbatim: detail).font(DesignFont.sans(SettingsFont.headerDescription))
            .foregroundStyle(DesignPalette.ink2).fixedSize(horizontal: false, vertical: true)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      trailing()
    }
  }
}

/// The round close control in the panel's corner.
struct DesignCloseButton: View {
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "xmark").font(.system(size: 11, weight: .bold))
        .foregroundStyle(DesignPalette.ink2).frame(width: 28, height: 28)
        .background(Circle().fill(DesignPalette.sel)).contentShape(Circle())
    }
    .buttonStyle(.plain).keyboardShortcut(.cancelAction)
    .accessibilityLabel(String(localized: "Close"))
    .accessibilityIdentifier("settings.close")
  }
}
