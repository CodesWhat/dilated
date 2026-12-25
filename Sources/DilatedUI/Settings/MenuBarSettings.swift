import SwiftUI

extension Motion {
  var title: LocalizedStringResource {
    switch self {
    case .subtle: "Subtle"
    case .lively: "Lively"
    case .off: "Off"
    }
  }
}

@MainActor struct MenuBarSettings: View {
  @Bindable var model: AppModel
  @State private var sample = Date()

  @ViewBuilder private func icon(idle: Bool) -> some View {
    let settings = model.settings
    let dim = settings.useCustomGlyph ? settings.customGlyphDimIdle : settings.lowOpacityIdle
    if let image = previewImage(idle: idle) {
      Image(nsImage: image).opacity(idle && dim ? 0.4 : 1).accessibilityHidden(true)
    }
  }
  private func previewImage(idle: Bool) -> NSImage? {
    let settings = model.settings
    if settings.useCustomGlyph, let active = settings.customGlyph {
      let store = CustomGlyphStore(directory: model.endpoint.stateDirectory)
      if idle, let custom = settings.customIdleGlyph, let image = try? store.image(custom) {
        return image
      }
      if let image = try? store.image(active) { return image }
    }
    return settings.glyph.image(frame: idle ? "off" : settings.glyph.stillFrame)
  }
  var body: some View {
    VStack(spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "MENU BAR") {
        SettingsRow(title: "Menu bar clicks") { ClickBehaviorPicker(model: model) }
        SettingsRow(title: "Preview") {
          HStack(spacing: 8) {
            Text("Idle")
            icon(idle: true)
            Divider().frame(height: 16)
            Text("Active")
            icon(idle: false)
            if model.settings.countdown {
              Text(
                verbatim: model.settings.countdownFormat.remaining(
                  until: sample.addingTimeInterval(5400), now: sample,
                  seconds: model.settings.countdownSeconds,
                  hourCycle: model.settings.countdownHourCycle)
              ).font(.system(size: model.settings.countdownTextSize.pointSize)).monospacedDigit()
            }
          }
        }
      }
      SettingsGroup(eyebrow: "GLYPH") {
        GlyphPicker(model: model).padding(.vertical, 10)
      }
      if model.settings.customGlyph != nil || model.settings.customIdleGlyph != nil
        || model.settings.useCustomGlyph
      {
        CustomGlyphSettingsView(model: model)
      } else {
        DisclosureGroup("Use custom PNGs") { CustomGlyphSettingsView(model: model) }
      }
      if let issue = model.customGlyphCleanupIssue {
        SettingsNote(verbatim: issue, tone: DesignPalette.danger)
      }
      SettingsGroup(eyebrow: "APPEARANCE") {
        SettingsRow(
          title: "Animation",
          detail: "Custom and Cat cans icons stay still. Reduce Motion always uses a still frame."
        ) {
          Picker("Animation", selection: $model.settings.motion) {
            ForEach(Motion.allCases, id: \.rawValue) {
              Text(verbatim: String(localized: $0.title)).tag($0)
            }
          }.labelsHidden().fixedSize().disabled(
            model.settings.useCustomGlyph || model.settings.glyph == .catCans)
        }
        SettingsRow(title: "Show session time") {
          Toggle("Show session time", isOn: $model.settings.countdown).labelsHidden()
        }
        if model.settings.countdown {
          SettingsRow(title: "Time format") {
            Picker("Time format", selection: $model.settings.countdownFormat) {
              ForEach(CountdownFormat.allCases, id: \.rawValue) {
                Text(verbatim: $0.label(seconds: model.settings.countdownSeconds)).tag($0)
              }
            }.labelsHidden().fixedSize()
          }
          SettingsRow(
            title: "Seconds",
            detail:
              "Format default preserves the usual display. Clock without seconds uses hours:minutes."
          ) {
            Picker("Seconds", selection: $model.settings.countdownSeconds) {
              ForEach(CountdownSeconds.allCases, id: \.rawValue) {
                Text(verbatim: $0.label).tag($0)
              }
            }.labelsHidden().fixedSize()
          }
          if model.settings.countdownFormat == .endTime {
            SettingsRow(
              title: "End-time clock", detail: "Only changes end time, not countdown durations."
            ) {
              Picker("End-time clock", selection: $model.settings.countdownHourCycle) {
                ForEach(CountdownHourCycle.allCases, id: \.rawValue) {
                  Text(verbatim: $0.label).tag($0)
                }
              }.labelsHidden().fixedSize()
            }
          }
          SettingsRow(title: "Time text size", detail: "Time beside the menu bar icon.") {
            Picker("Time text size", selection: $model.settings.countdownTextSize) {
              ForEach(CountdownTextSize.allCases, id: \.rawValue) {
                Text(verbatim: $0.label).tag($0)
              }
            }.labelsHidden().fixedSize()
          }
        }
        SettingsRow(title: "Dim the glyph when idle") {
          Toggle(
            "Dim the glyph when idle",
            isOn: Binding(
              get: {
                model.settings.useCustomGlyph
                  ? model.settings.customGlyphDimIdle : model.settings.lowOpacityIdle
              },
              set: { value in
                if model.settings.useCustomGlyph {
                  model.settings.customGlyphDimIdle = value
                } else {
                  model.settings.lowOpacityIdle = value
                }
              })
          ).labelsHidden()
        }
      }
    }
  }
}
