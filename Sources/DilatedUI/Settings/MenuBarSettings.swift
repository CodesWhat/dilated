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
      SettingsGroup(eyebrow: "Icon") {
        GlyphPicker(model: model).settingAnchor(.menuBarIcon)
        if model.settings.customGlyph == nil && model.settings.customIdleGlyph == nil
          && !model.settings.useCustomGlyph
        {
          DisclosureGroup("Use custom PNGs") { CustomGlyphSettingsView(model: model) }
            .settingAnchor(.customPNGs)
        }
      }
      if model.settings.customGlyph != nil || model.settings.customIdleGlyph != nil
        || model.settings.useCustomGlyph
      {
        CustomGlyphSettingsView(model: model)
      }
      if let issue = model.customGlyphCleanupIssue {
        SettingsNote(verbatim: issue, tone: DesignPalette.danger)
      }
      SettingsGroup(eyebrow: "Look") {
        SettingsRow(.animation) {
          DesignPopup(
            title: String(localized: "Animation"), selection: $model.settings.motion,
            choices: Motion.allCases.map { .init(String(localized: $0.title), $0) }
          )
          .disabled(
            model.settings.useCustomGlyph || model.settings.glyph == .catCans)
        }
        SettingsRow(.sessionTime) {
          Toggle(SettingRow.sessionTime.title, isOn: $model.settings.countdown).labelsHidden()
        }
        if model.settings.countdown {
          SettingsRow(.timeFormat) {
            DesignPopup(
              title: String(localized: "Time format"), selection: $model.settings.countdownFormat,
              choices: CountdownFormat.allCases.map {
                .init($0.label(seconds: model.settings.countdownSeconds), $0)
              })
          }
          SettingsRow(.seconds) {
            DesignPopup(
              title: String(localized: "Seconds"), selection: $model.settings.countdownSeconds,
              choices: CountdownSeconds.allCases.map { .init($0.label, $0) })
          }
          if model.settings.countdownFormat == .endTime {
            SettingsRow(.endTimeClock) {
              DesignPopup(
                title: String(localized: "End-time clock"),
                selection: $model.settings.countdownHourCycle,
                choices: CountdownHourCycle.allCases.map { .init($0.label, $0) })
            }
          }
          SettingsRow(.timeTextSize) {
            DesignPopup(
              title: String(localized: "Time text size"),
              selection: $model.settings.countdownTextSize,
              choices: CountdownTextSize.allCases.map { .init($0.label, $0) })
          }
        }
        SettingsRow(.dimIdle) {
          Toggle(
            SettingRow.dimIdle.title,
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
      SettingsGroup(eyebrow: "Clicks and preview") {
        SettingsRow(.menuBarClicks) { ClickBehaviorPicker(model: model) }
        SettingsRow(.preview) {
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
    }
  }
}
