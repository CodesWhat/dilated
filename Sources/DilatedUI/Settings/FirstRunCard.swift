import DilatedControl
import SwiftUI

/// The four glyph choices, shared by the Menu Bar page and the first-run card.
struct GlyphPicker: View {
  @Bindable var model: AppModel
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 10) {
      ForEach(Glyph.allCases, id: \.rawValue) { glyph in
        Button {
          var settings = model.settings
          settings.glyph = glyph
          settings.useCustomGlyph = false
          model.settings = settings
        } label: {
          VStack(spacing: 10) {
            if !reduceMotion {
              TimelineView(.periodic(from: .now, by: 0.75)) { context in
                let frame = glyph.previewFrame(
                  elapsed: context.date.timeIntervalSinceReferenceDate,
                  reduceMotion: reduceMotion)
                if let image = glyph.image(frame: frame) {
                  Image(nsImage: image).resizable().interpolation(.none).frame(
                    width: 32, height: 30)
                }
              }
            } else if let image = glyph.image(frame: glyph.stillFrame) {
              Image(nsImage: image).resizable().interpolation(.none).frame(
                width: 32, height: 30)
            }
            Text(glyph.label).font(DesignFont.sans(11))
          }.padding(12).frame(maxWidth: .infinity)
            .background(
              !model.settings.useCustomGlyph && model.settings.glyph == glyph
                ? Color.primary.opacity(0.08) : .clear,
              in: RoundedRectangle(cornerRadius: 10)
            )
            .overlay(
              RoundedRectangle(cornerRadius: 10).stroke(
                !model.settings.useCustomGlyph && model.settings.glyph == glyph
                  ? SettingsTheme.control : .clear))
        }.buttonStyle(.plain).accessibilityLabel(glyph.label)
          .accessibilityAddTraits(
            !model.settings.useCustomGlyph && model.settings.glyph == glyph ? .isSelected : [])
      }
    }
  }
}

/// Which mouse button opens the menu, shared by General and the first-run card.
struct ClickBehaviorPicker: View {
  @Bindable var model: AppModel

  var body: some View {
    Picker("Menu bar clicks", selection: $model.settings.swapClicks) {
      Text("Left opens menu").tag(false)
      Text("Right opens menu").tag(true)
    }.labelsHidden().fixedSize()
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
        return "The command line tool isn't available in this copy of Dilated."
      }
      var installed: [String] = []
      var failures: [String] = []
      for tool in tools {
        do {
          switch tool {
          case .claude:
            try AgentHookInstallation(
              settingsURL: home.appendingPathComponent(".claude/settings.json"),
              executable: executable, tool: .claude
            ).install()
          case .codex:
            try AgentHookInstallation(
              settingsURL: home.appendingPathComponent(".codex/hooks.json"),
              executable: executable, tool: .codex
            ).install()
          case .opencode:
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
        parts.append(
          "Installed hooks for \(installed.joined(separator: ", ")). Restart those tools to load them."
        )
      }
      parts.append(contentsOf: failures)
      return parts.joined(separator: " ")
    }
  }
#endif

/// The one first-run card on Overview. Every row is optional and does nothing until it is acted on, so
/// showing the card never triggers a permission or admin prompt. "Get started" dismisses it for good.
struct FirstRunCard: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
  #endif
  @Bindable var model: AppModel
  var navigation: SettingsNavigation
  var close: () -> Void = {}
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

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Meet your awake button").font(DesignFont.heading(28))
      Text(introText).fixedSize(horizontal: false, vertical: true)
      VStack(alignment: .leading, spacing: 8) {
        Text("Menu bar icon").font(DesignFont.sans(13))
        GlyphPicker(model: model)
      }
      SettingsRow(title: "Menu bar clicks") { ClickBehaviorPicker(model: model) }
      SettingsRow(title: "Launch at login", detail: loginDetail) {
        Toggle(
          "Launch at login",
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
      DisclosureGroup("More setup options") {
        #if !MAS_CHANNEL
          SettingsRow(title: "Using coding agents?", detail: agentDetail) {
            Button("Install hooks") { installHooks() }.disabled((agents ?? []).isEmpty)
          }
        #endif
        SettingsRow(title: "Keep working with the lid closed", detail: closedLidDetail) {
          Button("Set up closed-lid…") { navigation.show(.closedLid) }
        }
      }
      Button("Done") {
        model.settings.onboardingComplete = true
        close()
      }.buttonStyle(.borderedProminent)
    }
    .padding(18).frame(maxWidth: .infinity, alignment: .leading)
    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 4))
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

  private var introText: String {
    let clicks =
      model.settings.swapClicks
      ? "Click the Dilated icon in the menu bar to start or stop. Right-click to open Dilated."
      : "Click the Dilated icon in the menu bar to open Dilated. Right-click to start or stop."
    return
      "\(clicks) Everything below is optional, and you can change it later in Settings."
  }

  private var loginDetail: String {
    #if MAS_CHANNEL
      return switch loginState ?? loginItem.menuState {
      case .on: "Dilated starts when you log in, so triggers work right away."
      case .mixed: "Waiting for approval in System Settings → Login Items."
      default: "Triggers only work while Dilated is running."
      }
    #else
      return switch loginState ?? loginItem.menuState {
      case .on: "Dilated starts when you log in, so triggers and agent hooks work right away."
      case .mixed: "Waiting for approval in System Settings → Login Items."
      default: "Triggers and agent hooks only work while Dilated is running."
      }
    #endif
  }

  private var closedLidDetail: String {
    #if MAS_CHANNEL
      "Closed-lid mode needs the Dilated Closed-Lid Setup companion, a separate download. Dilated doesn't install anything itself. Arm closed-lid for each run of the app."
    #else
      "Needs a one-time administrator password, and only when you choose to set it up. Arm closed-lid for each run of the app."
    #endif
  }

  #if !MAS_CHANNEL
    private var agentDetail: String {
      if let agentResult { return agentResult }
      let names = (agents ?? []).map(\.title)
      guard !names.isEmpty else {
        return "No coding agents found. You can add hooks later in Automation."
      }
      return
        "Found \(ListFormatter.localizedString(byJoining: names)). Install hooks to keep your Mac awake while they work."
    }

    private func installHooks() {
      let result = agentSetup.install(agents ?? [])
      agentResult = result
      model.message = result
    }
  #endif
}
