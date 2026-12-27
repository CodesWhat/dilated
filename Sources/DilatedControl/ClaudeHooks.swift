import CoreFoundation
import DilatedCore
import Foundation

public typealias ClaudeHookInstallation = AgentHookInstallation

public struct AgentHookInstallation {
  public enum Health: String, Sendable { case missing, installed, drifted }
  public let settingsURL: URL
  public let executable: URL
  public let tool: AgentHookTool
  /// Hook edits keep this many private backups; older ones are pruned.
  public static let backupsToKeep = 5
  /// Test seam: runs between the snapshot read and the concurrent-edit check.
  var beforeWriteCheck: (() throws -> Void)?
  private var marker: String { " agent " + tool.commandName + " --pid " }
  private var usesNeutralWrapper: Bool { tool == .gemini || tool == .grok || tool.usesFlatHooks }
  private var wrapperSuffix: String {
    " >/dev/null 2>&1 || :" + (tool == .copilot || tool == .grok ? "" : "; printf '{}\\n'")
  }

  public init(settingsURL: URL, executable: URL, tool: AgentHookTool = .claude) {
    self.settingsURL = settingsURL.resolvingSymlinksInPath()
    self.executable = executable
    self.tool = tool
  }

  /// Grok Build refuses to run a command with a plain `$NAME` that isn't an environment variable.
  /// It leaves a reference with a modifier for `sh -c` to expand.
  private var pidArgument: String { tool == .grok ? "\"${PPID:-}\"" : "\"$PPID\"" }
  /// Grok's earlier commands are still Dilated's, so repair and removal find them.
  private var ownedPidArguments: [String] {
    tool == .grok ? [pidArgument, "\"$PPID\""] : [pidArgument]
  }

  private var command: String {
    let quoted = "'" + executable.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    if usesNeutralWrapper {
      return quoted + marker + pidArgument + wrapperSuffix
    }
    return "exec " + quoted + marker + pidArgument
  }

  private func read() throws -> (Data?, [String: Any]) {
    guard FileManager.default.fileExists(atPath: settingsURL.path) else { return (nil, [:]) }
    let data = try Data(contentsOf: settingsURL)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw InputError(
        String(localized: "\(tool.title) settings must be a JSON object. The file wasn't changed."))
    }
    if let hooks = root["hooks"] {
      guard let events = hooks as? [String: Any] else {
        throw InputError(String(localized: "\(tool.title) hooks must be an object."))
      }
      for value in events.values {
        guard let groups = value as? [[String: Any]],
          tool.usesFlatHooks || groups.allSatisfy({ $0["hooks"] is [[String: Any]] })
        else {
          throw InputError(
            String(localized: "\(tool.title) hook entries must contain an array of handlers."))
        }
      }
    }
    if tool.usesFlatHooks, let version = root["version"] {
      guard let number = version as? NSNumber,
        CFGetTypeID(number) != CFBooleanGetTypeID(), number.doubleValue == 1
      else {
        throw InputError(String(localized: "\(tool.title) hook configuration must use version 1."))
      }
    }
    return (data, root)
  }

  private func owns(_ handler: [String: Any]) -> Bool {
    guard handler["type"] as? String == "command" || (tool == .cursor && handler["type"] == nil),
      let text = handler[tool.commandField] as? String
    else { return false }
    let prefix = usesNeutralWrapper ? "'" : "exec '"
    let suffix = usesNeutralWrapper ? wrapperSuffix : ""
    return text.hasPrefix(prefix)
      && ownedPidArguments.contains { text.hasSuffix(marker + $0 + suffix) }
  }

  private func hooksDisabled(in root: [String: Any]) -> Bool {
    if tool == .claude || tool == .copilot { return root["disableAllHooks"] as? Bool == true }
    guard tool == .gemini, let configuration = root["hooksConfig"] as? [String: Any] else {
      return false
    }
    let disabled = configuration["disabled"] as? [String] ?? []
    return configuration["enabled"] as? Bool == false || disabled.contains("Dilated")
      || disabled.contains(command)
  }

  public func health() throws -> Health {
    let (_, root) = try read()
    let events = root["hooks"] as? [String: [[String: Any]]] ?? [:]
    var found = 0
    var validEvents = Set<String>()
    for (event, groups) in events {
      for group in groups {
        let handlers = tool.usesFlatHooks ? [group] : group["hooks"] as? [[String: Any]] ?? []
        for handler in handlers where owns(handler) {
          found += 1
          if tool.events.contains(event), handler[tool.commandField] as? String == command,
            handler["async"] as? Bool != true,
            handler[tool.timeoutField] as? Int == tool.timeout(for: event),
            hasExpectedMatcher(group["matcher"], for: event),
            tool != .cursor || handler["failClosed"] as? Bool == false,
            tool != .gemini || handler["name"] as? String == "Dilated",
            tool != .copilot || (handler["exec"] == nil && handler["powershell"] == nil)
          {
            validEvents.insert(event)
          }
        }
      }
    }
    guard found > 0 else { return .missing }
    return validEvents == Set(tool.events) && found == tool.events.count
      && (!tool.usesFlatHooks || root["version"] as? Int == 1)
      && !hooksDisabled(in: root) ? .installed : .drifted
  }

  public func install() throws {
    if try health() == .installed { return }
    try change(install: true)
  }

  public func remove() throws { try change(install: false) }

  private func hasExpectedMatcher(_ matcher: Any?, for event: String) -> Bool {
    if let expected = tool.matcher(for: event) { return matcher as? String == expected }
    return matcher == nil || matcher as? String == "*"
  }

  private func change(install: Bool) throws {
    let (original, initial) = try read()
    var root = initial
    if install, hooksDisabled(in: root) {
      throw InputError(
        String(
          localized: "\(tool.title) settings disable Dilated hooks. Enable them there, then repair."
        ))
    }
    var events = root["hooks"] as? [String: [[String: Any]]] ?? [:]
    for (event, groups) in events {
      let retained = groups.compactMap { group -> [String: Any]? in
        if tool.usesFlatHooks { return owns(group) ? nil : group }
        let handlers = group["hooks"] as? [[String: Any]] ?? []
        let kept = handlers.filter { !owns($0) }
        if kept.count == handlers.count { return group }
        guard !kept.isEmpty else { return nil }
        var result = group
        result["hooks"] = kept
        return result
      }
      if retained.isEmpty { events.removeValue(forKey: event) } else { events[event] = retained }
    }
    if install {
      if tool.usesFlatHooks { root["version"] = 1 }
      for event in tool.events {
        var handler: [String: Any] = [
          "type": "command", tool.commandField: command,
          tool.timeoutField: tool.timeout(for: event),
        ]
        if tool == .gemini { handler["name"] = "Dilated" }
        if tool == .cursor { handler["failClosed"] = false }
        var group = tool.usesFlatHooks ? handler : ["hooks": [handler]]
        if let matcher = tool.matcher(for: event) { group["matcher"] = matcher }
        events[event, default: []].append(group)
      }
    }
    let keepsEmptyHooks = tool.usesFlatHooks || tool == .grok
    if events.isEmpty, !keepsEmptyHooks || initial["hooks"] == nil {
      root.removeValue(forKey: "hooks")
    } else {
      root["hooks"] = events
    }
    if NSDictionary(dictionary: root) == NSDictionary(dictionary: initial) { return }
    let parent = settingsURL.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: parent, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let data = try JSONSerialization.data(
      withJSONObject: root, options: [.prettyPrinted, .sortedKeys])
    try beforeWriteCheck?()
    // Narrow the overwrite window: refuse if the file changed since we read it.
    let current =
      FileManager.default.fileExists(atPath: settingsURL.path)
      ? try Data(contentsOf: settingsURL) : nil
    guard current == original else {
      throw InputError(
        String(
          localized: "\(tool.title) settings changed while editing. Nothing was written. Try again."
        ))
    }
    if let original {
      let backup = parent.appendingPathComponent("dilated-settings-\(UUID().uuidString).backup")
      try PrivateFile.write(original, to: backup)
      pruneBackups(in: parent)
    }
    try PrivateFile.write(data, to: settingsURL)
  }
}

extension AgentHookInstallation {
  /// Deletes all but the newest `backupsToKeep` Dilated backups next to the settings file.
  /// Only files matching `dilated-settings-*.backup` are touched.
  func pruneBackups(in parent: URL) {
    let fm = FileManager.default
    guard
      let urls = try? fm.contentsOfDirectory(
        at: parent, includingPropertiesForKeys: [.contentModificationDateKey])
    else { return }
    let backups = urls.filter {
      $0.lastPathComponent.hasPrefix("dilated-settings-") && $0.pathExtension == "backup"
    }.map { url -> (URL, Date) in
      let date =
        (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?
        .contentModificationDate ?? .distantPast
      return (url, date)
    }.sorted { $0.1 > $1.1 }
    for (url, _) in backups.dropFirst(Self.backupsToKeep) { try? fm.removeItem(at: url) }
  }
}

public enum ClaudeHookInput {
  public static func command(data: Data, pid: Int32) throws -> AgentCommand {
    try AgentHookInput.command(data: data, pid: pid, tool: .claude)
  }
}

public enum AgentHookInput {
  public static func command(
    data: Data, pid: Int32, tool: AgentHookTool,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) throws -> AgentCommand {
    let invalid = InputError.commandLine("Invalid \(tool.title) hook input.")
    guard data.count <= 1_048_576,
      let input = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let name = input[tool == .grok ? "hookEventName" : "hook_event_name"] as? String
    else { throw invalid }
    // Cursor also runs Claude Code hooks; its own hooks already count these turns.
    if tool == .claude, input["cursor_version"] != nil { throw invalid }
    // Grok Build runs them too, and one turn mustn't start two holds. It marks its hook calls with
    // these. GROK_SESSION_ID isn't one: a Claude Code run started from Grok's shell inherits it.
    if tool == .claude,
      input["hookEventName"] != nil || environment["GROK_HOOK_EVENT"]?.isEmpty == false
    {
      throw invalid
    }
    // A subagent's turn isn't the session's, and the parent's hold covers it.
    if tool == .grok, (input["subagentType"] as? String)?.isEmpty == false { throw invalid }
    let event: String
    if tool == .grok {
      // Grok Build sends snake_case names such as user_prompt_submit. Any spelling is accepted.
      let folded = { (text: String) in text.lowercased().filter { $0 != "_" && $0 != "-" } }
      event = tool.events.first { folded($0) == folded(name) } ?? name
    } else {
      event = tool == .copilot && name == "Notification" ? "notification" : name
    }
    let identity: Any?
    switch tool {
    case .cursor:
      if let conversation = input["conversation_id"] as? String, !conversation.isEmpty {
        identity = conversation
      } else {
        identity = event == "sessionEnd" ? input["session_id"] : nil
      }
    case .copilot:
      identity = event == "notification" ? input["sessionId"] : input["session_id"]
    case .grok:
      identity = input["sessionId"]
    default:
      identity = input["session_id"]
    }
    guard let run = identity as? String, tool.events.contains(event)
    else { throw invalid }
    let verb: AgentCommand.Verb
    var waiting = false
    switch event {
    case "UserPromptSubmit", "BeforeAgent", "beforeSubmitPrompt": verb = .begin
    case "PreToolUse", "PostToolUse", "PostToolUseFailure", "PromptReplied", "AfterTool",
      "postToolUse":
      verb = .renew
    case "PermissionRequest", "PromptWaiting":
      verb = .renew
      waiting = true
    case "Notification", "notification":
      let key = tool == .grok ? "notificationType" : "notification_type"
      guard let kind = input[key] as? String else { throw invalid }
      // Grok Build sends this once a session settles, so it ends turns that report no other end.
      if tool == .grok, kind == "idle_prompt" {
        verb = .end
        break
      }
      let recognized =
        switch tool {
        case .claude: AgentHookTool.waitingNotifications.contains(kind)
        case .gemini: kind == "ToolPermission"
        case .copilot: AgentHookTool.copilotWaitingNotifications.contains(kind)
        case .grok: AgentHookTool.grokWaitingNotifications.contains(kind)
        default: false
        }
      guard recognized else { throw invalid }
      verb = .renew
      waiting = true
    default: verb = .end
    }
    try AgentCommand.validate(agent: tool.rawValue, run: run)
    var command = AgentCommand(
      verb: verb, agent: tool.rawValue, run: run, json: false,
      pid: verb == .end ? nil : pid, decidedByHook: true)
    command.waiting = waiting
    // Opaque, and capped so a saved run record stays within its size limit.
    if tool == .grok, let turn = input["promptId"] as? String, !turn.isEmpty, turn.utf8.count <= 128
    {
      command.turn = turn
    }
    return command
  }
}
