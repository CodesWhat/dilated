import AppKit
import DilatedControl
import SwiftUI

typealias ClaudeHooksSettings = AgentHooksSettings

@MainActor struct AgentHooksSettings: View {
  var report: (String) -> Void
  var installation: AgentHookInstallation
  let tool: AgentHookTool
  var active: Bool

  init(
    report: @escaping (String) -> Void, installation: AgentHookInstallation? = nil,
    tool: AgentHookTool = .claude, active: Bool = false
  ) {
    self.active = active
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
        tool: tool,
        executable: installation.executable,
        overview: overview,
        placement: String(
          localized:
            "Install Dilated in Applications before setting up an agent. After moving the app, use Repair to update the paths."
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
        removedMessage: String(localized: "Removed Dilated's \(tool.title) hooks.")),
      active: active)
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
          "Keeps your Mac awake during a Claude Code turn. With Claude Code 2.1.335 or later, pressing Esc releases the hold. With older versions, an interrupted turn's hold can last up to 70 minutes without more hook activity. Stop pauses automation. Existing Claude settings and hooks are kept; edits get a private backup. These hooks need Claude Code 2.1.101 or later: older versions ignore their whole settings file. Restart existing Claude sessions after changing hooks."
      )
    case .antigravity:
      String(
        localized:
          "Keeps your Mac awake while Antigravity works, in the CLI, the app and the IDE. Antigravity doesn't report a cancelled turn, so the hold can last up to 40 minutes after the last hook event. Existing hooks are kept and edits get a private backup. Restart Antigravity after changing hooks."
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
    case .missing: return String(localized: "Not set up")
    case .installed:
      return tool == .codex
        ? String(localized: "Set up. Review and trust the hooks in Codex before use.")
        : String(localized: "Ready")
    case .drifted:
      return tool == .codex
        ? String(localized: "Needs repair. Its hooks changed or are incomplete.")
        : String(
          localized: "Needs repair. Check for incomplete or disabled hooks in \(tool.title).")
    case .off:
      return String(localized: "Off. Turn on Dilated's entry in Antigravity's hooks.json.")
    }
  }
}
