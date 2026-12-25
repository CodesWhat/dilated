#if !MAS_CHANNEL
  import AppKit
  import DilatedControl
  import SwiftUI

  typealias ClaudeHooksSettings = AgentHooksSettings

  @MainActor struct AgentHooksSettings: View {
    var report: (String) -> Void
    var installation: AgentHookInstallation
    let tool: AgentHookTool

    init(
      report: @escaping (String) -> Void, installation: AgentHookInstallation? = nil,
      tool: AgentHookTool = .claude
    ) {
      self.report = report
      self.tool = installation?.tool ?? tool
      guard let path = self.tool.settingsPath else {
        preconditionFailure("Use OpenCodeHooksSettings for plugins.")
      }
      self.installation =
        installation
        ?? AgentHookInstallation(
          settingsURL: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
            path),
          executable: Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/dilated"),
          tool: tool)
    }

    var body: some View {
      AgentIntegrationPanel(
        report: report,
        adapter: AgentIntegrationAdapter(
          tool: tool, noun: String(localized: "hooks"),
          rowTitle: String(localized: "\(tool.title) hooks"),
          executable: installation.executable,
          overview: overview,
          placement: String(
            localized:
              "Install Dilated in Applications before installing hooks. After moving the app, use Repair hooks to update their paths."
          ),
          health: installation.health, install: installation.install,
          remove: installation.remove, detail: detail,
          installedMessage: tool == .codex
            ? String(
              localized: "Configured Codex hooks. Review and trust them in Codex before use.")
            : tool == .claude
              ? String(localized: "Installed Claude Code hooks. Restart existing Claude sessions.")
              : String(
                localized: "Installed \(tool.title) hooks. Restart \(tool.title) to load them."),
          removedMessage: String(localized: "Removed Dilated's \(tool.title) hooks.")))
    }

    private var overview: String {
      switch tool {
      case .codex:
        String(
          localized:
            "Configure hooks, then review and trust them in Codex /hooks or Settings > Hooks. Configuration and policy can disable hooks. Stop pauses automation. Existing hooks are kept and edits get a private backup. Quiet turns need hook activity at least once an hour."
        )
      case .claude:
        String(
          localized:
            "Keeps your Mac awake during a Claude Code turn. After an interruption, the hold can last up to 70 minutes without more hook activity. Stop pauses automation. Existing Claude settings and hooks are kept; edits get a private backup. Restart existing Claude sessions after changing hooks."
        )
      default:
        String(
          localized:
            "A prompt starts an awake hold. Tool calls renew it until the turn ends. Restart \(tool.title) after editing hooks. Check that your settings allow hooks."
        )
      }
    }

    private func detail(_ health: AgentHookInstallation.Health) -> String {
      switch health {
      case .missing:
        return String(localized: "Missing. Install to keep awake while \(tool.title) works.")
      case .installed:
        return tool == .codex
          ? String(localized: "Configured. Review and trust these hooks in Codex before use.")
          : String(localized: "Installed. \(tool.title) turns can request awake holds.")
      case .drifted:
        return tool == .codex
          ? String(localized: "Drifted. Hook commands changed or are incomplete.")
          : String(localized: "Drifted. Check for incomplete or disabled hooks in \(tool.title).")
      }
    }
  }
#endif
