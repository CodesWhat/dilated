import DilatedControl
import SwiftUI

/// The four glyph choices, shared by the Menu Bar page and the first-run card.
struct GlyphPicker: View {
  @Bindable var model: AppModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.settingsWindowVisible) private var windowVisible

  private func art(_ glyph: Glyph) -> some View {
    Group {
      if !reduceMotion {
        TimelineView(
          PausableSchedule(
            base: PeriodicTimelineSchedule(from: .now, by: 0.75), paused: !windowVisible)
        ) { context in
          let frame = glyph.previewFrame(
            elapsed: context.date.timeIntervalSinceReferenceDate, reduceMotion: reduceMotion)
          picture(glyph, frame: frame)
        }
      } else {
        picture(glyph, frame: glyph.stillFrame)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 88)
  }

  @ViewBuilder private func picture(_ glyph: Glyph, frame: String) -> some View {
    if let image = glyph.image(frame: frame) {
      Image(nsImage: image).resizable().interpolation(.none).frame(width: 48, height: 45)
    }
  }

  var body: some View {
    HStack(alignment: .top, spacing: 12) {
      ForEach(Glyph.allCases, id: \.rawValue) { glyph in
        let selected = !model.settings.useCustomGlyph && model.settings.glyph == glyph
        Button {
          var settings = model.settings
          settings.glyph = glyph
          settings.useCustomGlyph = false
          model.settings = settings
        } label: {
          VStack(spacing: 8) {
            art(glyph).settingsSurface()
              .overlay(
                RoundedRectangle(cornerRadius: SettingsTheme.surfaceRadius + 3).strokeBorder(
                  selected ? SettingsTheme.control : .clear, lineWidth: 2
                ).padding(-4))
            Text(verbatim: glyph.label).font(DesignFont.sans(SettingsFont.detail, .medium))
              .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
          }
          .frame(maxWidth: .infinity).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(glyph.label)
          .accessibilityAddTraits(selected ? .isSelected : [])
      }
    }
    .padding(4)
  }
}

/// The bug eyes drawn as squares, so they stay sharp at any size.
private struct PixelEyes: Shape {
  private static let eye = [
    "..###..", ".#...#.", "#.....#", "#.....#", "#.##..#", "#.##..#", "#.....#", "#.....#",
    ".#...#.", "..###..",
  ]

  func path(in rect: CGRect) -> Path {
    let cell = min(rect.width / 16, rect.height / 10)
    var path = Path()
    for offset in [0, 9] {
      for (y, line) in Self.eye.enumerated() {
        for (x, mark) in line.enumerated() where mark == "#" {
          path.addRect(
            CGRect(
              x: rect.midX + CGFloat(offset + x - 8) * cell, y: rect.midY + CGFloat(y - 5) * cell,
              width: cell, height: cell))
        }
      }
    }
    return path
  }
}

/// Which mouse button opens the menu, shared by General and the first-run card.
struct ClickBehaviorPicker: View {
  @Bindable var model: AppModel

  var body: some View {
    DesignPopup(
      title: SettingRow.menuClicks.title, selection: $model.settings.swapClicks,
      choices: [
        .init(String(localized: "Open the menu"), false),
        .init(String(localized: "Start or stop"), true),
      ])
  }
}

#if !MAS_CHANNEL
  /// Finds the coding agents already set up on this Mac and installs Dilated's hooks for them. Looking
  /// only checks that a config folder exists. Nothing is read or written until `install` runs.
  struct FirstRunAgentSetup {
    var home = FileManager.default.homeDirectoryForCurrentUser
    var executable = Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/dilated")

    private func folder(for tool: AgentHookTool) -> URL {
      switch tool {
      case .claude: home.appendingPathComponent(".claude")
      case .codex: home.appendingPathComponent(".codex")
      case .opencode: home.appendingPathComponent(".config/opencode")
      case .gemini: home.appendingPathComponent(".gemini")
      case .cursor: home.appendingPathComponent(".cursor")
      case .copilot: home.appendingPathComponent(".copilot")
      case .grok: home.appendingPathComponent(".grok")
      }
    }

    func detected() -> [AgentHookTool] {
      AgentHookTool.allCases.filter {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(
          atPath: folder(for: $0).path, isDirectory: &isDirectory) && isDirectory.boolValue
      }
    }

    /// Installs for each tool and returns the plain-words result. A failure for one tool doesn't stop the rest.
    func install(_ tools: [AgentHookTool]) -> String {
      guard FileManager.default.isExecutableFile(atPath: executable.path) else {
        return String(
          localized: "The command line tool isn't available in this copy of Dilated.")
      }
      var installed: [String] = []
      var failures: [String] = []
      for tool in tools {
        do {
          if let path = tool.settingsPath {
            try AgentHookInstallation(
              settingsURL: home.appendingPathComponent(path), executable: executable, tool: tool
            ).install()
          } else {
            try OpenCodePluginInstallation(
              file: home.appendingPathComponent(".config/opencode/plugins/dilated.js"),
              executable: executable
            ).install()
          }
          installed.append(tool.title)
        } catch {
          failures.append("\(tool.title): \(error.localizedDescription)")
        }
      }
      var parts: [String] = []
      if !installed.isEmpty {
        let names = installed.joined(separator: ", ")
        parts.append(
          String(localized: "Installed hooks for \(names). Restart those tools to load them."))
      }
      parts.append(contentsOf: failures)
      return parts.joined(separator: " ")
    }
  }
#endif

/// The first launch screen. Every setup choice is optional and does nothing until it is acted on, so showing
/// it never triggers a permission or admin prompt. Either button finishes it for good.
struct FirstRunCard: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
  #endif
  @Bindable var model: AppModel
  var navigation: SettingsNavigation
  var loginItem = LoginItem()
  #if !MAS_CHANNEL
    var agentSetup = FirstRunAgentSetup()
    @State private var agents: [AgentHookTool]?
    @State private var agentResult: String?
  #endif
  @State private var loginState: NSControl.StateValue?
  /// Bumped on every flip so the switch is redrawn from the real status even when a failed
  /// register leaves `loginState` unchanged.
  @State private var loginFlips = 0

  /// The drawn split: words on 46% of the width, the eyes on yellow beside them.
  var body: some View {
    GeometryReader { space in
      HStack(spacing: 0) {
        ScrollView {
          words.padding(.horizontal, 48).padding(.vertical, 56)
            .frame(maxWidth: .infinity, minHeight: space.size.height, alignment: .leading)
        }
        .frame(width: space.size.width * 0.46).background(DesignPalette.panel)
        eyes.frame(maxWidth: .infinity, maxHeight: .infinity).background(DesignPalette.accent)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification))
    {
      _ in loginState = loginItem.menuState
    }
    .onAppear {
      loginState = loginItem.menuState
      #if !MAS_CHANNEL
        if agents == nil { agents = agentSetup.detected() }
      #endif
      #if DEBUG
        didAppear?(self)
      #endif
    }
  }

  private var eyes: some View {
    PixelEyes()
      // Red on yellow in both appearances, so not the adaptive wordmark red.
      .fill(Color(red: 0xB9 / 255, green: 0x1C / 255, blue: 0x27 / 255))
      .aspectRatio(1.6, contentMode: .fit).frame(maxWidth: 340)
      .padding(32).accessibilityHidden(true)
  }

  private var words: some View {
    VStack(alignment: .leading, spacing: 18) {
      Text("Keep your Mac awake while it works")
        .font(DesignFont.heading(SettingsFont.welcome))
        .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("pane.Welcome")
      Text("Dilated lives in your menu bar. Pick a time and your Mac stays up until then.")
        .font(DesignFont.sans(SettingsFont.headerDescription))
        .foregroundStyle(DesignPalette.ink2).fixedSize(horizontal: false, vertical: true)
      Text(verbatim: introText).secondaryText()
      FlowLayout(spacing: 10) {
        Button("Try it for 1 hour") {
          model.start(duration: 3600)
          model.settings.onboardingComplete = true
        }.buttonStyle(.designPrimary)
        Button("Look around") { model.settings.onboardingComplete = true }
          .buttonStyle(.designQuiet)
      }
      .controlSize(.large)
      .padding(.top, 14)
      if let notice = model.attention {
        Text(verbatim: notice).foregroundStyle(DesignPalette.danger)
          .fixedSize(horizontal: false, vertical: true)
      }
      DisclosureGroup("Setup options") { choices.padding(.top, 8) }
    }
  }

  private var choices: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Menu bar icon").font(DesignFont.sans(SettingsFont.body, .semibold))
      GlyphPicker(model: model)
      SettingsRow(data: SettingRow.menuClicks.title) { ClickBehaviorPicker(model: model) }
      SettingsRow(data: SettingRow.launchAtLogin.title, detail: loginDetail) {
        Toggle(
          SettingRow.launchAtLogin.title,
          isOn: Binding(
            get: {
              _ = loginFlips
              return (loginState ?? loginItem.menuState) == .on
            },
            set: { _ in
              loginItem.toggle()
              if let error = loginItem.lastError { model.message = error }
              loginState = loginItem.menuState
              loginFlips += 1
            })
        ).labelsHidden()
      }
      #if !MAS_CHANNEL
        SettingsRow(data: String(localized: "Using coding agents?"), detail: agentDetail) {
          Button("Install hooks") { installHooks() }.disabled((agents ?? []).isEmpty)
        }
      #endif
      SettingsRow(
        data: String(localized: "Keep working with the lid closed"), detail: closedLidDetail
      ) {
        Button("Set up closed-lid…") { navigation.show(.closedLid) }
      }
    }
  }

  private var introText: String {
    model.settings.swapClicks
      ? String(
        localized:
          "Click the Dilated icon in the menu bar to start or stop. Right-click to open Dilated.")
      : String(
        localized:
          "Click the Dilated icon in the menu bar to open Dilated. Right-click to start or stop.")
  }

  private var loginDetail: String {
    #if MAS_CHANNEL
      return switch loginState ?? loginItem.menuState {
      case .on: String(localized: "Dilated starts when you log in, so triggers work right away.")
      case .mixed: String(localized: "Waiting for approval in System Settings → Login Items.")
      default: String(localized: "Triggers only work while Dilated is running.")
      }
    #else
      return switch loginState ?? loginItem.menuState {
      case .on:
        String(
          localized: "Dilated starts when you log in, so triggers and agent hooks work right away.")
      case .mixed: String(localized: "Waiting for approval in System Settings → Login Items.")
      default: String(localized: "Triggers and agent hooks only work while Dilated is running.")
      }
    #endif
  }

  private var closedLidDetail: String {
    #if MAS_CHANNEL
      String(
        localized:
          "Closed-lid mode needs the Dilated Closed-Lid Setup companion, a separate download. Dilated doesn't install anything itself. Turn it on again each time Dilated restarts."
      )
    #else
      String(
        localized:
          "Needs a one-time administrator password, and only when you choose to set it up. Turn it on again each time Dilated restarts."
      )
    #endif
  }

  #if !MAS_CHANNEL
    private var agentDetail: String {
      if let agentResult { return agentResult }
      let names = (agents ?? []).map(\.title)
      guard !names.isEmpty else {
        return String(localized: "No coding agents found. You can add hooks later in Agents.")
      }
      let found = ListFormatter.localizedString(byJoining: names)
      return String(
        localized: "Found \(found). Install hooks to keep your Mac awake while they work.")
    }

    private func installHooks() {
      let result = agentSetup.install(agents ?? [])
      agentResult = result
      model.message = result
    }
  #endif
}
