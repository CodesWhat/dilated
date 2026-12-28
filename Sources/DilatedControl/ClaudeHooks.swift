import CoreFoundation
import DilatedCore
import Foundation

public typealias ClaudeHookInstallation = AgentHookInstallation

public struct AgentHookInstallation {
  public enum Health: String, Sendable { case missing, installed, drifted, off }
  public let settingsURL: URL
  public let executable: URL
  public let tool: AgentHookTool
  /// Hook edits keep this many private backups; older ones are pruned.
  public static let backupsToKeep = 5
  /// Test seam: runs between the snapshot read and the concurrent-edit check.
  var beforeWriteCheck: (() throws -> Void)?
  private var marker: String { " agent " + tool.commandName + " --pid " }
  private var usesNeutralWrapper: Bool {
    tool == .gemini || tool == .antigravity || tool == .grok || tool.usesFlatHooks
  }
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

  private var quotedExecutable: String {
    "'" + executable.path.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
  }

  private var command: String {
    let quoted = quotedExecutable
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
    if let hooks = root[tool.hooksKey] {
      guard let events = hooks as? [String: Any] else {
        throw InputError(String(localized: "\(tool.title) hooks must be an object."))
      }
      // Antigravity's entry also holds settings such as `enabled`, and a wrongly shaped event of
      // Dilated's is left for repair.
      let checked =
        tool == .antigravity ? tool.events.compactMap { events[$0] } : Array(events.values)
      for value in checked {
        guard let groups = value as? [[String: Any]],
          tool.usesFlatHooks || tool == .antigravity
            || groups.allSatisfy({ $0["hooks"] is [[String: Any]] })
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
    let prefix = usesNeutralWrapper ? "" : "exec "
    let suffix = usesNeutralWrapper ? wrapperSuffix : ""
    guard text.hasPrefix(prefix) else { return false }
    let body = text.dropFirst(prefix.count)
    return ownedPidArguments.contains {
      let ending = marker + $0 + suffix
      return body.hasSuffix(ending) && isQuotedPath(body.dropLast(ending.count))
    }
  }

  /// One single-quoted word, as `command` writes the executable. A command of the user's own joined
  /// in front of Dilated's isn't one.
  private func isQuotedPath(_ text: Substring) -> Bool {
    text.count >= 2 && text.hasPrefix("'") && text.hasSuffix("'")
      && !text.dropFirst().dropLast().replacingOccurrences(of: "'\"'\"'", with: "").contains("'")
  }

  /// A hook of the user's own that also runs this Dilated command. It's theirs to keep, and one of
  /// Dilated's beside it would run Dilated twice for the event.
  private func alsoRuns(_ handler: [String: Any], in group: [String: Any], for event: String)
    -> Bool
  {
    guard !owns(handler), tool.events.contains(event),
      handler["type"] as? String == "command" || (tool == .cursor && handler["type"] == nil),
      handler["async"] as? Bool != true, hasExpectedMatcher(group["matcher"], for: event),
      let text = handler[tool.commandField] as? String,
      let found = text.range(of: quotedExecutable + marker + pidArgument)
    else { return false }
    return alwaysReaches(after: text[..<found.lowerBound])
  }

  /// Words that can end the shell, skip what follows them or end it on their own errors.
  private static let branchingWords: Set<Substring> = [
    ".", ":", "break", "case", "continue", "do", "done", "elif", "else", "esac", "eval", "exec",
    "exit", "export", "fi", "for", "function", "if", "kill", "logout", "readonly", "return",
    "select", "set", "shift", "source", "then", "times", "trap", "unset", "until", "while",
  ]

  /// True when the shell is sure to get to a command written after `prefix`. Anything unsure is
  /// false: running Dilated twice does no harm, and not running it does.
  private func alwaysReaches(after prefix: Substring) -> Bool {
    func isBlank(_ character: Character) -> Bool { character == " " || character == "\t" }
    func trimmed(_ part: Substring, _ drop: (Character) -> Bool) -> Substring {
      var part = part
      while let last = part.last, drop(last) { part = part.dropLast() }
      return part
    }
    var head = trimmed(prefix, isBlank)
    // The `exec` of Dilated's own command ends the shell only once it gets there.
    if head.hasSuffix("exec"), head.dropLast(4).last.map({ " \t\n;&|".contains($0) }) != false {
      head = head.dropLast(4)
    }
    if head.allSatisfy(\.isWhitespace) { return true }
    // A quoted path is one plain word. Other quoting can hide what the shell does.
    let plain = String(head).replacing(/'\/[^']*'|"\/[^"$`\\]*"/, with: "/quoted")
    guard
      plain.allSatisfy({
        $0.isASCII && ($0.isLetter || $0.isNumber) || " \t\n/._-=,:+%@;&|>".contains($0)
      }),
      !plain.split(whereSeparator: { " \t\n;&|>".contains($0) })
        .contains(where: Self.branchingWords.contains)
    else { return false }
    let core = trimmed(plain[...], \.isWhitespace)
    if ["&&", "|", ">"].contains(where: core.hasSuffix) { return false }
    if let last = core.last, last == ";" || last == "&" {
      let rest = trimmed(core.dropLast(), \.isWhitespace)
      return rest.last.map { !";&|>".contains($0) } == true
    }
    return plain[core.endIndex...].contains("\n")
  }

  private func hooksDisabled(in root: [String: Any]) -> Bool {
    if tool == .claude || tool == .copilot { return root["disableAllHooks"] as? Bool == true }
    if tool == .antigravity {
      return (root[tool.hooksKey] as? [String: Any])?["enabled"] as? Bool == false
    }
    guard tool == .gemini, let configuration = root["hooksConfig"] as? [String: Any] else {
      return false
    }
    let disabled = configuration["disabled"] as? [String] ?? []
    return configuration["enabled"] as? Bool == false || disabled.contains("Dilated")
      || disabled.contains(command)
  }

  public func health() throws -> Health {
    let (_, root) = try read()
    let events = (root[tool.hooksKey] as? [String: Any] ?? [:]).compactMapValues {
      $0 as? [[String: Any]]
    }
    var found = 0
    var validEvents = Set<String>()
    var joined = Set<String>()
    for (event, groups) in events {
      let flat = tool.listsHandlers(for: event)
      for group in groups {
        let nested = group["hooks"] as? [[String: Any]] ?? []
        // In Antigravity's entry, a handler in the wrong shape counts as found and never as valid.
        if tool == .antigravity { found += (flat ? nested : [group]).filter(owns).count }
        for handler in flat ? [group] : nested {
          if alsoRuns(handler, in: group, for: event) { joined.insert(event) }
          guard owns(handler) else { continue }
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
    // With none of its own left, Dilated is set up only if the user's commands run it everywhere.
    guard found > 0 || joined.count == tool.events.count else { return .missing }
    if tool == .antigravity, hooksDisabled(in: root) { return .off }
    return validEvents.union(joined) == Set(tool.events)
      && found + joined.count == tool.events.count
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
    var events = root[tool.hooksKey] as? [String: Any] ?? [:]
    var removed = false
    for (event, value) in events {
      guard let groups = value as? [[String: Any]] else { continue }
      let retained = groups.compactMap { group -> [String: Any]? in
        if tool.usesFlatHooks { return owns(group) ? nil : group }
        if tool == .antigravity, owns(group) { return nil }
        let handlers = group["hooks"] as? [[String: Any]] ?? []
        let kept = handlers.filter { !owns($0) }
        if kept.count == handlers.count { return group }
        guard !kept.isEmpty else { return nil }
        var result = group
        result["hooks"] = kept
        return result
      }
      if !(retained as NSArray).isEqual(to: groups) { removed = true }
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
        let present = events[event] as? [[String: Any]] ?? []
        let runsAlready = present.contains { group in
          let handlers =
            tool.listsHandlers(for: event) ? [group] : group["hooks"] as? [[String: Any]] ?? []
          return handlers.contains { alsoRuns($0, in: group, for: event) }
        }
        if runsAlready { continue }
        var group = tool.listsHandlers(for: event) ? handler : ["hooks": [handler]]
        if let matcher = tool.matcher(for: event) { group["matcher"] = matcher }
        events[event] = (events[event] as? [[String: Any]] ?? []) + [group]
      }
    }
    let keepsEmptyHooks = tool.usesFlatHooks || tool == .grok
    if tool == .antigravity {
      // An entry left with only its switch was Dilated's. One that held no handler of ours stays.
      if !install, removed, Set(events.keys).isSubset(of: ["enabled"]) {
        root.removeValue(forKey: tool.hooksKey)
      } else if install || removed {
        root[tool.hooksKey] = events
      }
    } else if events.isEmpty, !keepsEmptyHooks || initial["hooks"] == nil {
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
    // The backup goes first, so nothing slow sits between the check and the write.
    let backup = parent.appendingPathComponent("dilated-settings-\(UUID().uuidString).backup")
    if let original { try PrivateFile.write(original, to: backup) }
    do {
      try beforeWriteCheck?()
      // Narrow the overwrite window: refuse if the file changed since we read it.
      let current =
        FileManager.default.fileExists(atPath: settingsURL.path)
        ? try Data(contentsOf: settingsURL) : nil
      guard current == original else {
        throw InputError(
          String(
            localized:
              "\(tool.title) settings changed while editing. Nothing was written. Try again."
          ))
      }
    } catch {
      try? FileManager.default.removeItem(at: backup)
      throw error
    }
    try PrivateFile.write(data, to: settingsURL)
    pruneBackups(in: parent)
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
      let name = input[
        tool == .grok || tool == .antigravity ? "hookEventName" : "hook_event_name"] as? String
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
    case .antigravity:
      // Each conversation and subagent has its own, so each one holds separately.
      identity = input["conversationId"]
    default:
      identity = input["session_id"]
    }
    guard let run = identity as? String, tool.events.contains(event)
    else { throw invalid }
    let verb: AgentCommand.Verb
    var waiting = false
    switch event {
    // Antigravity has no prompt event: each model call begins, which renews a run already held.
    case "UserPromptSubmit", "BeforeAgent", "beforeSubmitPrompt", "PreInvocation": verb = .begin
    case "PreToolUse", "PostToolUse", "PostToolUseFailure", "PromptReplied", "AfterTool",
      "postToolUse", "PostInvocation":
      verb = .renew
    case "Stop" where tool == .antigravity && backgroundWorkContinues(input):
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
    if tool == .antigravity, event == "PreInvocation" {
      command.continuesTurn = !isFirstCall(input)
    }
    // Opaque, and capped so a saved run record stays within its size limit.
    if tool == .grok, let turn = input["promptId"] as? String, !turn.isEmpty, turn.utf8.count <= 128
    {
      command.turn = turn
    }
    if tool == .grok {
      command.stopsTurn = event == "Stop"
      command.resumesTurn = event == "PostToolUse" || event == "PostToolUseFailure"
    }
    return command
  }

  /// Only a turn's first model call is number 0. Anything else, or no number, is mid-turn.
  private static func isFirstCall(_ input: [String: Any]) -> Bool {
    guard let number = input["invocationNum"] as? NSNumber,
      CFGetTypeID(number) != CFBooleanGetTypeID()
    else { return false }
    return number.doubleValue == 0
  }

  /// Antigravity's Stop while background work runs, after which it calls the model again. A
  /// cancelled or failed turn ends here whatever it says about that work.
  private static func backgroundWorkContinues(_ input: [String: Any]) -> Bool {
    guard let idle = input["fullyIdle"] as? NSNumber,
      CFGetTypeID(idle) == CFBooleanGetTypeID(), !idle.boolValue
    else { return false }
    let failed =
      switch input["error"] {
      case nil, is NSNull: false
      case let text as String: !text.isEmpty
      default: true
      }
    let reason = (input["terminationReason"] as? String ?? "").uppercased()
    return !failed && !reason.contains("CANCEL") && !reason.contains("ERROR")
  }
}
