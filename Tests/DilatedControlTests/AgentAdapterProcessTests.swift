import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

private final class AdapterAnchor {}
private final class AdapterApp: @unchecked Sendable {
  private let lock = NSLock()
  private var engine = WakeEngine()
  private var log: [ControlAction] = []
  func send(_ request: ControlRequest) -> ControlResponse {
    lock.withLock {
      log.append(request.action)
      return ControlRouter.handle(request, engine: &engine)
    }
  }
  var actions: [ControlAction] { lock.withLock { log } }
  var labels: [String] { lock.withLock { engine.holds.map(\.label) } }
}

struct AgentAdapterProcessTests {
  /// Runs the commands setup writes, through sh as Antigravity does, with its documented stdin.
  @Test func antigravityCommandsAnswerWithAnEmptyObjectAndHoldPerConversation() async throws {
    let executable = Bundle(for: AdapterAnchor.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("dilated")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "ag-process-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let alias = directory.appendingPathComponent("Dilated's CLI")
    try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: executable)
    let installation = AgentHookInstallation(
      settingsURL: directory.appendingPathComponent(".gemini/config/hooks.json"),
      executable: alias, tool: .antigravity)
    try installation.install()
    let root = try #require(
      JSONSerialization.jsonObject(with: Data(contentsOf: installation.settingsURL))
        as? [String: Any])
    let entry = try #require(root["dilated"] as? [String: [[String: Any]]])
    var commands: [String: String] = [:]
    for (event, items) in entry {
      let item = try #require(items.first)
      let handler = (item["hooks"] as? [[String: Any]])?.first ?? item
      commands[event] = try #require(handler["command"] as? String)
    }
    let app = AdapterApp()
    let server = try LocalSocketServer(endpoint: .init(stateDirectory: directory)) { app.send($0) }
    var renewers: [Int32: Int64] = [:]
    defer {
      for (pid, started) in renewers where AgentPIDs.system.startMicros(pid) == started {
        kill(pid, SIGTERM)
      }
      server.stop()
      try? FileManager.default.removeItem(at: directory)
    }
    func run(_ event: String, stdin: String, state: URL? = nil) async throws {
      let child = Process()
      child.executableURL = URL(fileURLWithPath: "/bin/sh")
      child.arguments = ["-c", try #require(commands[event])]
      // No app can be launched from a test.
      child.environment = [
        "DILATED_STATE_DIR": (state ?? directory).path,
        "DILATED_APP_PATH": directory.appendingPathComponent("No.app").path,
      ]
      let input = Pipe()
      let output = Pipe()
      let errors = Pipe()
      child.standardInput = input
      child.standardOutput = output
      child.standardError = errors
      try input.fileHandleForWriting.write(contentsOf: Data(stdin.utf8))
      try input.fileHandleForWriting.close()
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        child.terminationHandler = { _ in continuation.resume() }
        do { try child.run() } catch { continuation.resume(throwing: error) }
      }
      #expect(child.terminationStatus == 0, "\(event) \(stdin)")
      #expect(output.fileHandleForReading.readDataToEndOfFile() == Data("{}\n".utf8))
      #expect(errors.fileHandleForReading.readDataToEndOfFile().isEmpty)
      for name in ["parent", "child"] {
        let record = directory.appendingPathComponent("agents/antigravity.\(name).json")
        if let data = try? Data(contentsOf: record) {
          let saved = try WireJSON.decode(AgentRunRecord.self, from: data)
          if let pid = saved.renewerPID, let started = saved.renewerStartMicros {
            renewers[pid] = started
          }
        }
      }
    }
    func invoke(_ event: String, _ conversation: String = "parent", _ extra: String = "")
      async throws
    {
      try await run(
        event,
        stdin: #"{"conversationId":"\#(conversation)","rootConversationId":"parent","#
          + #""cwd":"/tmp","hookEventName":"\#(event)"\#(extra)}"#)
    }
    let label = "Agent antigravity · decided by: hook"
    try await invoke("PreInvocation", "parent", #","invocationNum":0"#)
    #expect(app.actions == [.lease] && app.labels == [label])
    try await invoke("PostInvocation", "parent", #","invocationNum":0"#)
    try await invoke("PostToolUse")
    try await invoke("Stop", "parent", #","fullyIdle":false"#)
    try await invoke("PreInvocation", "parent", #","invocationNum":1"#)
    #expect(app.actions == [.lease, .renew, .renew, .renew, .renew])
    try await invoke("PreInvocation", "child", #","invocationNum":0"#)
    #expect(app.labels == [label, label])
    try await invoke("Stop", "child", #","fullyIdle":true,"terminationReason":"model_stop""#)
    #expect(app.labels == [label])
    try await invoke("Stop", "parent", #","fullyIdle":true"#)
    #expect(app.labels.isEmpty)
    #expect(app.actions.suffix(3) == [.lease, .release, .release])
    let count = app.actions.count
    for event in commands.keys {
      try await run(event, stdin: "")
      try await run(event, stdin: "not json")
      try await invoke(event, "../../escape")
      // The app isn't running: quiet, and well inside the hook's ten seconds.
      let started = ContinuousClock.now
      try await run(
        event, stdin: #"{"conversationId":"parent","hookEventName":"\#(event)"}"#,
        state: directory.appendingPathComponent("no-app"))
      #expect(started.duration(to: .now) < .seconds(10), "\(event)")
    }
    #expect(app.actions.count == count)
    // Mid-turn, the command line asks without opening a closed app, and remembers it was closed.
    try await invoke("PreInvocation", "parent", #","invocationNum":0"#)
    server.stop()
    try await invoke("PreInvocation", "parent", #","invocationNum":1"#)
    let record = directory.appendingPathComponent("agents/antigravity.parent.json")
    #expect(try WireJSON.decode(AgentRunRecord.self, from: Data(contentsOf: record)).ended == true)
  }

  @Test func codexInterruptEndsOnlyItsOwnQuietHold() async throws {
    let executable = Bundle(for: AdapterAnchor.self).bundleURL.deletingLastPathComponent()
      .appendingPathComponent("dilated")
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
      "adapter-process-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let app = AdapterApp()
    let server = try LocalSocketServer(endpoint: .init(stateDirectory: directory)) { app.send($0) }
    var children: [AgentRunRecord] = []
    defer {
      for record in children {
        if let pid = record.renewerPID,
          AgentPIDs.system.startMicros(pid) == record.renewerStartMicros
        {
          kill(pid, SIGTERM)
        }
      }
      server.stop()
      try? FileManager.default.removeItem(at: directory)
    }
    func invoke(
      _ agent: String, _ event: String, extra: [String: String] = [:],
      environment: [String: String] = [:], state: URL? = nil
    ) async throws {
      let child = Process()
      child.executableURL = executable
      child.arguments = [
        "agent", agent + "-hook", "--pid", String(ProcessInfo.processInfo.processIdentifier),
      ]
      child.environment = [
        "DILATED_STATE_DIR": (state ?? directory).path,
        "DILATED_APP_PATH": directory.appendingPathComponent("No.app").path,
      ].merging(environment) { _, new in new }
      let input = Pipe()
      let output = Pipe()
      child.standardInput = input
      child.standardOutput = output
      child.standardError = output
      let fields =
        agent == "grok"
        ? ["sessionId": "shared-run", "hookEventName": event]
        : ["session_id": "shared-run", "conversation_id": "shared-run", "hook_event_name": event]
      try input.fileHandleForWriting.write(
        contentsOf: JSONSerialization.data(
          withJSONObject: fields.merging(extra) { _, new in new }))
      try input.fileHandleForWriting.close()
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<Void, any Error>) in
        child.terminationHandler = { _ in continuation.resume() }
        do { try child.run() } catch { continuation.resume(throwing: error) }
      }
      #expect(child.terminationStatus == 0)
      #expect(output.fileHandleForReading.readDataToEndOfFile().isEmpty)
      let record = directory.appendingPathComponent("agents/\(agent).shared-run.json")
      if let data = try? Data(contentsOf: record) {
        children.append(try WireJSON.decode(AgentRunRecord.self, from: data))
      }
    }
    try await invoke("codex", "UserPromptSubmit")
    #expect(app.labels == ["Agent codex · decided by: hook"])
    try await invoke("claude", "UserPromptSubmit", extra: ["cursor_version": "1.0"])
    #expect(app.labels == ["Agent codex · decided by: hook"])
    let grok = ["GROK_SESSION_ID": "shared-run", "GROK_HOOK_EVENT": "user_prompt_submit"]
    try await invoke("claude", "UserPromptSubmit", environment: grok)
    try await invoke(
      "claude", "UserPromptSubmit", extra: ["hookEventName": "user_prompt_submit"])
    #expect(app.labels == ["Agent codex · decided by: hook"])
    // Exit 0 with no output when the app isn't running.
    try await invoke(
      "grok", "UserPromptSubmit", environment: grok,
      state: directory.appendingPathComponent("no-app"))
    try await invoke("grok", "user_prompt_submit", environment: grok)
    #expect(app.labels.last == "Agent grok · decided by: hook")
    try await invoke("grok", "post_tool_use", environment: grok)
    try await invoke("grok", "postToolUseFailure", environment: grok)
    #expect(app.labels.count == 2)
    try await invoke("grok", "stop", environment: grok)
    #expect(app.labels == ["Agent codex · decided by: hook"])
    // Claude Code started from Grok's shell inherits its session variable and still counts.
    try await invoke(
      "claude", "UserPromptSubmit", environment: ["GROK_SESSION_ID": "other-run"])
    try await invoke("opencode", "UserPromptSubmit")
    #expect(app.labels.count == 3)
    try await invoke("gemini", "BeforeAgent")
    try await invoke("copilot", "UserPromptSubmit")
    try await invoke("cursor", "beforeSubmitPrompt")
    #expect(app.labels.count == 6)
    try await invoke("cursor", "postToolUse")
    try await invoke("gemini", "AfterTool")
    try await invoke("copilot", "PostToolUse")
    #expect(app.labels.count == 6)
    try await invoke("cursor", "stop")
    try await invoke("gemini", "AfterAgent")
    try await invoke("copilot", "SessionEnd")
    #expect(app.labels.count == 3)
    try await invoke("codex", "Interrupt")
    #expect(app.labels.count == 2)
    try await invoke("opencode", "Stop")
    #expect(app.labels == ["Agent claude · decided by: hook"])
    try await invoke("claude", "Stop")
    #expect(app.labels.isEmpty)
  }
}
