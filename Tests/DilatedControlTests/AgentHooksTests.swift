import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

private final class HookApp: @unchecked Sendable {
  var engine = WakeEngine()
  func send(_ request: ControlRequest) -> ControlResponse {
    ControlRouter.handle(request, engine: &engine)
  }
}

struct AgentHooksTests {

  @Test func hookLabelReachesHistoryAndStopBlocksLaterHooks() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "hook-engine-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let app = HookApp()
    let lifecycle = AgentLifecycle(stateDirectory: directory) { app.send($0) }
    let start = try ClaudeHookInput.command(
      data: Data(#"{"session_id":"run1","hook_event_name":"UserPromptSubmit"}"#.utf8), pid: 42)
    let response = try await lifecycle.run(start)
    #expect(response.ok)
    #expect(app.engine.holds.first?.label == "Agent claude · decided by: hook")
    _ = app.send(ControlRequest(action: .stopAll))
    #expect(!(try await lifecycle.run(start)).ok)
    let renew = try ClaudeHookInput.command(
      data: Data(#"{"session_id":"run1","hook_event_name":"PreToolUse"}"#.utf8), pid: 42)
    #expect(!(try await lifecycle.run(renew)).ok)
    #expect(app.engine.holds.isEmpty)
  }

  private func rig() throws -> (URL, ClaudeHookInstallation) {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "claude-hooks-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    return (
      directory,
      ClaudeHookInstallation(
        settingsURL: directory.appendingPathComponent("settings.json"),
        executable: URL(fileURLWithPath: "/Applications/Dilated's App.app/Contents/MacOS/dilated"))
    )
  }
  @Test func installPreservesSettingsAndHooksAndIsIdempotent() throws {
    let (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    let original = Data(
      #"{"model":"test","hooks":{"Stop":[{"hooks":[{"type":"command","command":"echo existing"}]}]}}"#
        .utf8)
    try original.write(to: installer.settingsURL)
    #expect(try installer.health() == .missing)
    try installer.install()
    #expect(try installer.health() == .installed)
    let installed = try Data(contentsOf: installer.settingsURL)
    #expect(String(decoding: installed, as: UTF8.self).contains("echo existing"))
    let root = try #require(JSONSerialization.jsonObject(with: installed) as? [String: Any])
    let hooks = try #require(root["hooks"] as? [String: [[String: Any]]])
    #expect(hooks["PostToolUse"] != nil)
    #expect(
      hooks["Notification"]?.first?["matcher"] as? String
        == "permission_prompt|idle_prompt|elicitation|elicitation_dialog|elicitation_url_dialog")
    let backups = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "backup" }
    #expect(backups.count == 1)
    #expect(try Data(contentsOf: #require(backups.first)) == original)
    try installer.install()
    #expect(try Data(contentsOf: installer.settingsURL) == installed)
    try installer.remove()
    #expect(try installer.health() == .missing)
    let removed = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: installer.settingsURL)) as? NSDictionary)
    #expect(removed == (try JSONSerialization.jsonObject(with: original) as? NSDictionary))
  }
  @Test func installRefusesWhenSettingsChangeAfterTheSnapshot() throws {
    var (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    let original = Data(#"{"model":"test"}"#.utf8)
    try original.write(to: installer.settingsURL)
    let edited = Data(#"{"model":"edited elsewhere"}"#.utf8)
    let url = installer.settingsURL
    installer.beforeWriteCheck = { try edited.write(to: url) }
    #expect(throws: InputError.self) { try installer.install() }
    #expect(try Data(contentsOf: url) == edited)
    let backups = try FileManager.default.contentsOfDirectory(
      at: directory, includingPropertiesForKeys: nil
    ).filter { $0.pathExtension == "backup" }
    #expect(backups.isEmpty)
    installer.beforeWriteCheck = nil
    try installer.install()
    #expect(try installer.health() == .installed)
  }
  /// The check finds the finished backup already there, so nothing but the replace follows it.
  @Test func theBackupIsWrittenBeforeTheConcurrentEditCheck() throws {
    var (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    for index in 0..<ClaudeHookInstallation.backupsToKeep {
      let old = directory.appendingPathComponent("dilated-settings-old\(index).backup")
      try Data("old\(index)".utf8).write(to: old)
      try FileManager.default.setAttributes(
        [.modificationDate: Date(timeIntervalSince1970: 1000)], ofItemAtPath: old.path)
    }
    let original = Data(#"{"model":"test"}"#.utf8)
    try original.write(to: installer.settingsURL)
    let edited = Data(#"{"model":"edited elsewhere"}"#.utf8)
    let url = installer.settingsURL
    let folder = directory
    @Sendable func backups() throws -> [Data] {
      try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        .filter { $0.pathExtension == "backup" }.map { try Data(contentsOf: $0) }
    }
    var atCheck: [Data] = []
    installer.beforeWriteCheck = {
      atCheck = try backups()
      try edited.write(to: url)
    }
    #expect(throws: InputError.self) { try installer.install() }
    // The new backup is there, and no old one has been pruned for it yet.
    #expect(atCheck.count == ClaudeHookInstallation.backupsToKeep + 1)
    #expect(atCheck.contains(original))
    // Refused: the edit stays, and so do exactly the old backups.
    #expect(try Data(contentsOf: url) == edited)
    #expect(try backups().count == ClaudeHookInstallation.backupsToKeep)
    #expect(try !backups().contains(original))
  }

  /// Repair and removal take only a command that is all Dilated's.
  @Test(arguments: AgentHookTool.allCases.filter { $0.settingsPath != nil })
  func aUsersCommandJoinedToDilatedsIsTheirs(tool: AgentHookTool) throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "joined-hooks-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let file = directory.appendingPathComponent("settings.json")
    let installer = AgentHookInstallation(
      settingsURL: file,
      executable: URL(fileURLWithPath: "/Applications/Dilated's App.app/Contents/MacOS/dilated"),
      tool: tool)
    try installer.install()
    let ours = try #require(try commands(in: file).first)
    #expect(try commands(in: file).allSatisfy { $0 == ours })
    // The user's own command comes after Dilated's, so Dilated always runs.
    let user = "'/usr/local/bin/notify'"
    let joined = [ours + "; " + user, ours + "\n" + user + " --done"]
    var text = String(decoding: try Data(contentsOf: file), as: UTF8.self)
    func encoded(_ value: String) throws -> String {
      String(
        decoding: try JSONSerialization.data(withJSONObject: value, options: [.fragmentsAllowed]),
        as: UTF8.self)
    }
    // Two of Dilated's handlers in the file become the user's.
    for command in joined {
      // With its quotes, so a command already joined to ours doesn't match.
      let found = try #require(text.range(of: try encoded(ours)))
      text.replaceSubrange(found, with: try encoded(command))
    }
    try Data(text.utf8).write(to: file)
    // Repair leaves the joined entries alone and adds nothing beside them.
    try installer.install()
    #expect(try installer.health() == .installed)
    let repaired = try commands(in: file)
    #expect(repaired.count == tool.events.count)
    #expect(repaired.filter { joined.contains($0) }.sorted() == joined.sorted())
    try installer.remove()
    #expect(try commands(in: file).sorted() == joined.sorted())
    #expect(try installer.health() == .missing)
    // A second copy that an earlier repair added goes away.
    try installer.install()
    var root = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    var events = try #require(root[tool.hooksKey] as? [String: Any])
    for (event, value) in events {
      guard var groups = value as? [[String: Any]], var copy = groups.first,
        String(describing: copy).contains("notify")
      else { continue }
      if tool.listsHandlers(for: event) {
        copy[tool.commandField] = ours
      } else {
        var handlers = try #require(copy["hooks"] as? [[String: Any]])
        handlers[0][tool.commandField] = ours
        copy["hooks"] = handlers
      }
      groups.append(copy)
      events[event] = groups
    }
    root[tool.hooksKey] = events
    try JSONSerialization.data(withJSONObject: root).write(to: file)
    #expect(try installer.health() == .drifted)
    try installer.install()
    #expect(try installer.health() == .installed)
    #expect(try commands(in: file).count == tool.events.count)
  }

  private typealias Repaired = (
    ours: String, theirs: String, commands: [String], health: ClaudeHookInstallation.Health
  )

  private func repaired(_ tool: AgentHookTool, joining: (String) -> String) throws -> Repaired {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "reached-hooks-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appendingPathComponent("settings.json")
    let installer = AgentHookInstallation(
      settingsURL: file,
      executable: URL(fileURLWithPath: "/Applications/Dilated.app/Contents/MacOS/dilated"),
      tool: tool)
    try installer.install()
    let ours = try #require(try commands(in: file).first)
    let theirs = joining(ours)
    var root = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
    var events = try #require(root["hooks"] as? [String: [[String: Any]]])
    var handlers = try #require(events["SessionEnd"]?.first?["hooks"] as? [[String: Any]])
    handlers[0]["command"] = theirs
    events["SessionEnd"]?[0]["hooks"] = handlers
    root["hooks"] = events
    try JSONSerialization.data(withJSONObject: root).write(to: file)
    try installer.install()
    return (ours, theirs, try commands(in: file), try installer.health())
  }

  /// Dilated's own hook stays out only when the user's entry is sure to run it.
  @Test(
    arguments: [
      #"test -f "$HOME/.workmode" && "#, "/usr/bin/false && ", "/usr/bin/true || ",
      "/bin/cat | ", "exec '/usr/local/bin/notify'; ", "exit 0; ", "return\n",
      "if /usr/bin/false; then ", "while /usr/bin/false; do ", "case x in y) ", "notify() { ",
      "( ", "/usr/bin/false &&\n", "# note; ", "cat <<EOF\n", "echo 'a; ", "set -e; false; ",
      "trap 'exit' 0; ", ". /tmp/profile; ", "shopt -s -o errexit; false; ",
      "cat >/dev/null; ", "'/usr/local/bin/notify'; ", "/usr/bin/true\n", "/usr/bin/true & ",
    ])
  func repairAddsItsOwnHookBesideOneThatMightNotRun(_ prefix: String) throws {
    for tool in [AgentHookTool.claude, .gemini] {
      let result = try repaired(tool) { prefix + $0 }
      #expect(result.commands.contains(result.theirs), "\(tool)")
      // One for each event, SessionEnd's included, and theirs.
      #expect(result.commands.filter { $0 == result.ours }.count == tool.events.count, "\(tool)")
      #expect(result.health == .installed, "\(tool)")
    }
  }

  /// Extra arguments are refused, and a pipe or a background job changes what Dilated gets.
  @Test(arguments: [" --json", " --json; /usr/bin/true", " | /bin/cat", " & /usr/bin/true", "x"])
  func repairAddsItsOwnHookBesideOneThatChangesDilateds(_ suffix: String) throws {
    for tool in [AgentHookTool.claude, .gemini] {
      let result = try repaired(tool) { $0 + suffix }
      #expect(result.commands.contains(result.theirs), "\(tool)")
      #expect(result.commands.filter { $0 == result.ours }.count == tool.events.count, "\(tool)")
      #expect(result.health == .installed, "\(tool)")
    }
  }

  @Test(arguments: ["; /usr/bin/true", "\n/usr/bin/true", " && /usr/bin/true", " || /usr/bin/true"])
  func repairAddsNothingBesideOneThatStartsWithDilateds(_ suffix: String) throws {
    for tool in [AgentHookTool.claude, .gemini] {
      let result = try repaired(tool) { $0 + suffix }
      #expect(result.commands.contains(result.theirs), "\(tool)")
      #expect(result.commands.count == tool.events.count, "\(tool)")
      #expect(result.health == .installed, "\(tool)")
    }
  }

  private func commands(in file: URL) throws -> [String] {
    func strings(_ value: Any) -> [String] {
      if let object = value as? [String: Any] {
        return object.flatMap { key, value -> [String] in
          if ["command", "bash"].contains(key), let command = value as? String { return [command] }
          return strings(value)
        }
      }
      return (value as? [Any] ?? []).flatMap(strings)
    }
    return strings(try JSONSerialization.jsonObject(with: Data(contentsOf: file)))
  }

  @Test func markerInsideUserCommandsIsPreserved() throws {
    let (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    let userCommand = "echo agent claude-hook --pid "
    let root: [String: Any] = [
      "hooks": ["Stop": [["hooks": [["type": "command", "command": userCommand]]]]]
    ]
    try JSONSerialization.data(withJSONObject: root).write(to: installer.settingsURL)
    #expect(try installer.health() == .missing)
    try installer.install()
    #expect(
      String(decoding: try Data(contentsOf: installer.settingsURL), as: UTF8.self).contains(
        userCommand))
    try installer.remove()
    let removed =
      try JSONSerialization.jsonObject(with: Data(contentsOf: installer.settingsURL))
      as? NSDictionary
    #expect(removed == NSDictionary(dictionary: root))
  }

  @Test func repairAndRemoveRecognizeThePreviousAppPath() throws {
    let (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    let previous = ClaudeHookInstallation(
      settingsURL: installer.settingsURL,
      executable: URL(fileURLWithPath: "/Applications/Old Dilated.app/Contents/MacOS/dilated"))
    try previous.install()
    #expect(try installer.health() == .drifted)
    try installer.install()
    #expect(try installer.health() == .installed)
    #expect(try previous.health() == .drifted)
    try previous.remove()
    #expect(try installer.health() == .missing)
  }

  @Test func disabledHooksRefuseRepairWithoutChangingSettingsAndAllowRemoval() throws {
    let (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    try installer.install()
    var root = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: installer.settingsURL)) as? [String: Any])
    root["disableAllHooks"] = true
    let original = try JSONSerialization.data(withJSONObject: root)
    try original.write(to: installer.settingsURL)
    let before = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(throws: (any Error).self) { try installer.install() }
    #expect(try Data(contentsOf: installer.settingsURL) == original)
    #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == before)
    try installer.remove()
    let removed = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: installer.settingsURL)) as? [String: Any])
    #expect(removed["disableAllHooks"] as? Bool == true)
    #expect(removed["hooks"] == nil)
  }

  @Test func missingFileAndDriftRepair() throws {
    let (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    try installer.install()
    #expect(try installer.health() == .installed)
    var root = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: installer.settingsURL)) as? [String: Any])
    root["disableAllHooks"] = true
    try JSONSerialization.data(withJSONObject: root).write(to: installer.settingsURL)
    #expect(try installer.health() == .drifted)
    root.removeValue(forKey: "disableAllHooks")
    var hooks = try #require(root["hooks"] as? [String: Any])
    hooks.removeValue(forKey: "Stop")
    root["hooks"] = hooks
    try JSONSerialization.data(withJSONObject: root).write(to: installer.settingsURL)
    #expect(try installer.health() == .drifted)
    try installer.install()
    #expect(try installer.health() == .installed)
  }

  @Test func repairsOldHooksWithoutReplacingUnrelatedNotificationHandlers() throws {
    let (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    try installer.install()
    var root = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: installer.settingsURL)) as? [String: Any])
    var hooks = try #require(root["hooks"] as? [String: [[String: Any]]])
    hooks.removeValue(forKey: "PostToolUse")
    hooks["Notification"] = [
      ["matcher": "auth_success", "hooks": [["type": "command", "command": "echo existing"]]]
    ]
    root["hooks"] = hooks
    try JSONSerialization.data(withJSONObject: root).write(to: installer.settingsURL)
    #expect(try installer.health() == .drifted)
    try installer.install()
    #expect(try installer.health() == .installed)
    try installer.remove()
    let saved = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: installer.settingsURL)) as? [String: Any])
    let handler = try #require(hooks["Notification"])
    #expect(
      (saved["hooks"] as? NSDictionary)
        == NSDictionary(dictionary: ["Notification": handler]))
  }
  @Test(arguments: ["", "{bad", "[]", #"{"hooks":7}"#, #"{"hooks":{"Stop":7}}"#])
  func invalidSettingsAreNeverOverwritten(text: String) throws {
    let (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    let original = Data(text.utf8)
    try original.write(to: installer.settingsURL)
    #expect(throws: (any Error).self) { try installer.install() }
    #expect(throws: (any Error).self) { try installer.remove() }
    #expect(try Data(contentsOf: installer.settingsURL) == original)
  }
  @Test func installationPreservesASymlinkedSettingsFile() throws {
    let (directory, original) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    let target = directory.appendingPathComponent("managed-settings.json")
    try Data(#"{"model":"keep"}"#.utf8).write(to: target)
    try FileManager.default.createSymbolicLink(at: original.settingsURL, withDestinationURL: target)
    let installer = ClaudeHookInstallation(
      settingsURL: original.settingsURL, executable: original.executable)
    try installer.install()
    #expect(
      try FileManager.default.destinationOfSymbolicLink(atPath: original.settingsURL.path)
        == target.path)
    #expect(try installer.health() == .installed)
    #expect(String(decoding: try Data(contentsOf: target), as: UTF8.self).contains("claude-hook"))
  }

  @Test func hookInputUsesSessionIdentity() throws {
    let begin = try ClaudeHookInput.command(
      data: Data(#"{"session_id":"abc-123","hook_event_name":"UserPromptSubmit"}"#.utf8), pid: 42)
    #expect(begin.verb == .begin && begin.run == "abc-123" && begin.pid == 42)
    #expect(begin.decidedByHook)
    #expect(!begin.waiting)
    let renewed = try ClaudeHookInput.command(
      data: Data(#"{"session_id":"abc-123","hook_event_name":"PostToolUse"}"#.utf8), pid: 42)
    #expect(renewed.verb == .renew && !renewed.waiting)
    let end = try ClaudeHookInput.command(
      data: Data(#"{"session_id":"abc-123","hook_event_name":"Stop"}"#.utf8), pid: 42)
    #expect(end.verb == .end && end.pid == nil)
    #expect(!end.waiting)
    #expect(throws: (any Error).self) {
      try ClaudeHookInput.command(
        data: Data(#"{"session_id":"../bad","hook_event_name":"UserPromptSubmit"}"#.utf8), pid: 42)
    }
  }

  @Test(arguments: [
    "permission_prompt", "idle_prompt", "elicitation", "elicitation_dialog",
    "elicitation_url_dialog",
  ])
  func onlyPromptNotificationsBecomeWaiting(kind: String) throws {
    let data = try JSONSerialization.data(withJSONObject: [
      "session_id": "abc-123", "hook_event_name": "Notification", "notification_type": kind,
    ])
    let command = try ClaudeHookInput.command(data: data, pid: 42)
    #expect(command.verb == .renew && command.waiting && command.run == "abc-123")
    #expect(command.decidedByHook && command.pid == 42)
  }

  @Test(arguments: ["auth_success", "elicitation_complete", "elicitation_response", "unknown", ""])
  func nonPromptNotificationsAreIgnored(kind: String) throws {
    let data = try JSONSerialization.data(withJSONObject: [
      "session_id": "abc-123", "hook_event_name": "Notification", "notification_type": kind,
    ])
    #expect(throws: InputError.self) {
      try ClaudeHookInput.command(data: data, pid: 42)
    }
  }

  @Test func hookBackupsAreCappedAndOnlyOwnFilesPruned() throws {
    let (directory, installer) = try rig()
    defer { try? FileManager.default.removeItem(at: directory) }
    let unrelated = directory.appendingPathComponent("settings.backup")
    try Data("keep".utf8).write(to: unrelated)
    try Data(#"{"model":"test"}"#.utf8).write(
      to: directory.appendingPathComponent("settings.json"))
    for _ in 0..<4 {
      try installer.install()
      try installer.remove()
    }
    let backups = try FileManager.default.contentsOfDirectory(atPath: directory.path)
      .filter { $0.hasPrefix("dilated-settings-") }
    #expect(backups.count == ClaudeHookInstallation.backupsToKeep)
    #expect(FileManager.default.fileExists(atPath: unrelated.path))
  }
}
