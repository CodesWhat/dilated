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

  public init(settingsURL: URL, executable: URL, tool: AgentHookTool = .claude) {
    self.settingsURL = settingsURL.resolvingSymlinksInPath()
    self.executable = executable
    self.tool = tool
  }

  private var command: String {
    let quoted = "'" + executable.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    return "exec " + quoted + marker + "\"$PPID\""
  }

  private func read() throws -> (Data?, [String: Any]) {
    guard FileManager.default.fileExists(atPath: settingsURL.path) else { return (nil, [:]) }
    let data = try Data(contentsOf: settingsURL)
    guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw InputError("\(tool.title) settings must be a JSON object. The file wasn't changed.")
    }
    if let hooks = root["hooks"] {
      guard let events = hooks as? [String: Any] else {
        throw InputError("\(tool.title) hooks must be an object.")
      }
      for value in events.values {
        guard let groups = value as? [[String: Any]],
          groups.allSatisfy({ $0["hooks"] is [[String: Any]] })
        else {
          throw InputError("\(tool.title) hook entries must contain an array of handlers.")
        }
      }
    }
    return (data, root)
  }

  private func owns(_ handler: [String: Any]) -> Bool {
    guard handler["type"] as? String == "command",
      let text = handler["command"] as? String
    else { return false }
    return text.hasPrefix("exec '") && text.hasSuffix(marker + "\"$PPID\"")
  }

  public func health() throws -> Health {
    let (_, root) = try read()
    let events = root["hooks"] as? [String: [[String: Any]]] ?? [:]
    var found = 0
    var valid = 0
    for (event, groups) in events {
      for group in groups {
        for handler in group["hooks"] as? [[String: Any]] ?? [] where owns(handler) {
          found += 1
          if tool.events.contains(event), handler["command"] as? String == command,
            handler["async"] as? Bool != true,
            handler["timeout"] as? Int == tool.timeout(for: event),
            hasExpectedMatcher(group["matcher"], for: event)
          {
            valid += 1
          }
        }
      }
    }
    guard found > 0 else { return .missing }
    let complete = tool.events.allSatisfy { event in
      (events[event] ?? []).contains { group in
        (group["hooks"] as? [[String: Any]] ?? []).contains { $0["command"] as? String == command }
      }
    }
    return complete && found == tool.events.count && valid == found
      && (tool != .claude || root["disableAllHooks"] as? Bool != true) ? .installed : .drifted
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
    if install, tool == .claude, root["disableAllHooks"] as? Bool == true {
      throw InputError(
        "Claude settings disable all hooks. Enable hooks in Claude settings, then repair.")
    }
    var events = root["hooks"] as? [String: [[String: Any]]] ?? [:]
    for (event, groups) in events {
      let retained = groups.compactMap { group -> [String: Any]? in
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
      for event in tool.events {
        var group: [String: Any] = [
          "hooks": [["type": "command", "command": command, "timeout": tool.timeout(for: event)]]
        ]
        if let matcher = tool.matcher(for: event) { group["matcher"] = matcher }
        events[event, default: []].append(group)
      }
    }
    if events.isEmpty { root.removeValue(forKey: "hooks") } else { root["hooks"] = events }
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
        "\(tool.title) settings changed while editing. Nothing was written. Try again.")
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
  public static func command(data: Data, pid: Int32, tool: AgentHookTool) throws -> AgentCommand {
    guard data.count <= 1_048_576,
      let input = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let run = input["session_id"] as? String, let event = input["hook_event_name"] as? String,
      tool.events.contains(event)
    else { throw InputError("Invalid \(tool.title) hook input.") }
    let verb: AgentCommand.Verb
    var waiting = false
    switch event {
    case "UserPromptSubmit": verb = .begin
    case "PreToolUse", "PostToolUse", "PromptReplied": verb = .renew
    case "PermissionRequest", "PromptWaiting":
      verb = .renew
      waiting = true
    case "Notification":
      guard let kind = input["notification_type"] as? String,
        AgentHookTool.waitingNotifications.contains(kind)
      else { throw InputError("Invalid Claude Code notification type.") }
      verb = .renew
      waiting = true
    default: verb = .end
    }
    try AgentCommand.validate(agent: tool.rawValue, run: run)
    var command = AgentCommand(
      verb: verb, agent: tool.rawValue, run: run, json: false,
      pid: verb == .end ? nil : pid, decidedByHook: true)
    command.waiting = waiting
    return command
  }
}
