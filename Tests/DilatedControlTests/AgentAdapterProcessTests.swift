import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

private final class AdapterAnchor {}
private final class AdapterApp: @unchecked Sendable {
  private let lock = NSLock()
  private var engine = WakeEngine()
  func send(_ request: ControlRequest) -> ControlResponse {
    lock.withLock { ControlRouter.handle(request, engine: &engine) }
  }
  var labels: [String] { lock.withLock { engine.holds.map(\.label) } }
}

struct AgentAdapterProcessTests {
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
      child.environment = ["DILATED_STATE_DIR": (state ?? directory).path].merging(environment) {
        _, new in new
      }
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
