import AppKit
import DilatedControl
import SwiftUI

/// What differs between the agent integrations (Claude/Codex hooks, OpenCode plugin). The
/// shared panel supplies the buttons, refresh and error handling around it.
struct AgentIntegrationAdapter {
  var tool: AgentHookTool
  var executable: URL
  var overview: String
  var placement: String
  var health: () throws -> AgentHookInstallation.Health
  var install: () throws -> Void
  var remove: () throws -> Void
  var detail: (AgentHookInstallation.Health) -> String
  var installedMessage: String
  var removedMessage: String
}

@MainActor struct AgentIntegrationPanel: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
  #endif
  var report: (String) -> Void
  let adapter: AgentIntegrationAdapter
  /// True while one of this agent's holds is running.
  var active = false
  @State private var health: AgentHookInstallation.Health = .missing
  @State private var issue: String?
  @State private var showingHelp = false

  func status(_ health: AgentHookInstallation.Health) -> String {
    if let issue { return issue }
    if active && health != .drifted && health != .off {
      return String(localized: "Keeping your Mac awake")
    }
    return adapter.detail(health)
  }

  var body: some View {
    let name = adapter.tool.title
    VStack(alignment: .leading, spacing: 8) {
      SettingsRow(.agent(adapter.tool), title: name, detail: status(health)) {
        Button {
          showingHelp.toggle()
        } label: {
          Image(systemName: "questionmark.circle")
        }
        .buttonStyle(.designQuiet)
        .accessibilityLabel("Setup and troubleshooting for \(name)")
        .accessibilityAddTraits(showingHelp ? .isSelected : [])
        switch health {
        case .missing:
          Button("Set up") { change(remove: false) }
            .buttonStyle(.designPrimary).designColumnControl()
            .accessibilityLabel("Set up \(name)")
        case .drifted:
          Button("Repair") { change(remove: false) }
            .buttonStyle(.designPrimary).designColumnControl()
            .accessibilityLabel("Repair \(name)")
        // Only the user can turn the entry back on, so there's nothing to repair.
        case .off: EmptyView()
        case .installed:
          Button("Remove") { change(remove: true) }.designColumnControl()
            .accessibilityLabel("Remove \(name)")
        }
      }
      if showingHelp {
        Text(verbatim: adapter.overview).secondaryText()
        Text(verbatim: adapter.placement).secondaryText()
        HStack(spacing: 8) {
          Button("Check again", action: refresh)
          if health == .drifted || health == .off {
            Button("Remove") { change(remove: true) }.accessibilityLabel("Remove \(name)")
          }
        }
      }
    }
    .onAppear {
      refresh()
      #if DEBUG
        didAppear?(self)
      #endif
    }
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in refresh() }
  }

  private func refresh() {
    do {
      health = try adapter.health()
      issue = nil
    } catch { issue = error.localizedDescription }
  }

  private func change(remove: Bool) {
    do {
      guard remove || FileManager.default.isExecutableFile(atPath: adapter.executable.path)
      else {
        throw InputError(
          String(localized: "The command line tool isn't available in this copy of Dilated."))
      }
      if remove { try adapter.remove() } else { try adapter.install() }
      refresh()
      report(remove ? adapter.removedMessage : adapter.installedMessage)
    } catch {
      issue = error.localizedDescription
      report(error.localizedDescription)
    }
  }
}
