import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

private final class AntigravityApp: @unchecked Sendable {
  var engine = WakeEngine()
  func send(_ request: ControlRequest) -> ControlResponse {
    ControlRouter.handle(request, engine: &engine)
  }
}

/// A Dilated that can be quit and opened, on a clock the test moves. Each hook gets its own
/// lifecycle with the command line's rule: only a begin opens a closed app, and the quiet
/// transport never does.
private final class TurnRig: @unchecked Sendable {
  var engine = WakeEngine()
  var running = true
  /// Releases take effect but are answered as if sleep couldn't be turned back on.
  var sleepRestoreFails = false
  private(set) var launches = 0
  /// Requests handed to the transport that may open the app.
  private(set) var openingCalls = 0
  var now = Date(timeIntervalSince1970: 1_800_000_000)
  let directory: URL

  init(directory: URL) { self.directory = directory }

  var holds: Int {
    engine.tick(now: now)
    return engine.holds.count
  }
  /// Quitting drops lease holds. The relaunched app reads only what the quit saved.
  func quit(reason: HoldEndReason = .quit) throws {
    engine.quit(reason: reason, now: now)
    try crash()
  }
  /// A crash or a forced kill saves nothing after the last change.
  func crash() throws {
    running = false
    let saved = try JSONEncoder().encode(engine.snapshot)
    engine = WakeEngine(
      snapshot: try JSONDecoder().decode(EngineSnapshot.self, from: saved), now: now)
  }

  private func send(_ request: ControlRequest) throws -> ControlResponse {
    guard running else { throw AppConnectionUnavailable(text: "Start the app first") }
    var response = ControlRouter.handle(request, engine: &engine, now: now)
    if sleepRestoreFails && request.action == .release {
      response.ok = false
      response.code = "helperFailure"
    }
    return response
  }

  private func lifecycle(for command: AgentCommand) -> AgentLifecycle {
    let quiet: (ControlRequest) async throws -> ControlResponse = { try self.send($0) }
    return AgentLifecycle(stateDirectory: directory, quietTransport: quiet) { request in
      self.openingCalls += 1
      if !self.running, command.verb == .begin {
        self.launches += 1
        self.running = true
      }
      return try self.send(request)
    }
  }

  /// One hook process. A failure is quiet, as it is from the command line.
  func hook(
    _ event: String, _ conversation: String = "c1", number: Int? = nil,
    fields: [String: Any] = [:]
  ) async throws {
    var input = fields
    input["hookEventName"] = event
    input["conversationId"] = conversation
    input["invocationNum"] = number
    let command = try AgentHookInput.command(
      data: JSONSerialization.data(withJSONObject: input), pid: 42, tool: .antigravity,
      environment: [:])
    _ = try? await lifecycle(for: command).run(command, now: now)
  }

  /// What the detached renewer sends every two minutes.
  func renewerTick(_ conversation: String = "c1") async {
    let command = AgentCommand(
      verb: .renew, agent: "antigravity", run: conversation, json: false)
    _ = try? await lifecycle(for: command).run(command, now: now)
  }

  func record(_ conversation: String = "c1") -> AgentRunRecord? {
    let command = AgentCommand(
      verb: .renew, agent: "antigravity", run: conversation, json: false)
    return lifecycle(for: command).currentRecord(for: command)
  }

  /// `dilated agent end` typed by hand.
  func end(_ conversation: String = "c1") async throws {
    let command = AgentCommand(
      verb: .end, agent: "antigravity", run: conversation, json: false)
    _ = try await lifecycle(for: command).run(command, now: now)
  }

  /// Every later call a turn can make.
  func restOfTurn(_ conversation: String = "c1") async throws {
    try await hook("PostToolUse", conversation)
    try await hook("PostInvocation", conversation, number: 0)
    try await hook("PreInvocation", conversation, number: 1)
    try await hook("Stop", conversation, fields: ["fullyIdle": false])
    try await hook("PreInvocation", conversation, number: 2)
  }
}

/// The hooks.json and stdin shapes follow Google's hook documentation, not a running Antigravity.
struct AntigravityHookTests {
  private let folders = TestFolders()
  private let executable = URL(fileURLWithPath: "/Applications/Dilated.app/Contents/MacOS/dilated")
  private var command: String {
    "'\(executable.path)' agent antigravity-hook --pid \"$PPID\" >/dev/null 2>&1 || :; printf '{}\\n'"
  }

  private func rig() -> (URL, AgentHookInstallation) {
    let home = folders.url("antigravity-hooks-")
    let file = home.appendingPathComponent(".gemini/config/hooks.json")
    return (
      home,
      AgentHookInstallation(settingsURL: file, executable: executable, tool: .antigravity)
    )
  }

  private func write(_ data: Data, to installation: AgentHookInstallation) throws {
    try FileManager.default.createDirectory(
      at: installation.settingsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: installation.settingsURL)
  }

  private func text(_ installation: AgentHookInstallation) throws -> Data {
    try Data(contentsOf: installation.settingsURL)
  }

  private func json(_ installation: AgentHookInstallation) throws -> [String: Any] {
    try #require(JSONSerialization.jsonObject(with: text(installation)) as? [String: Any])
  }

  /// The writer's own formatting, so a round trip can be compared byte for byte.
  private func encoded(_ object: [String: Any]) throws -> Data {
    try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
  }

  private var handler: [String: Any] { ["type": "command", "command": command, "timeout": 10] }
  private var entry: [String: Any] {
    [
      "PreInvocation": [handler], "PostInvocation": [handler], "Stop": [handler],
      "PostToolUse": [["matcher": "", "hooks": [handler]]],
    ]
  }

  private let others: [String: Any] = [
    "other": [
      "PostToolUse": [
        [
          "matcher": "run_command",
          "hooks": [["type": "command", "command": "./x.sh", "timeout": 10]],
        ]
      ]
    ],
    "reminder": ["PreInvocation": [["type": "command", "command": "./y.sh"]], "enabled": false],
    // Another tool may name its entry "hooks"; only "dilated" is Dilated's to read.
    "hooks": ["Stop": 7],
  ]

  @Test func setupCreatesTheFileOnlyWhenAsked() throws {
    let (home, installation) = rig()
    #expect(installation.settingsURL.path.hasSuffix("/.gemini/config/hooks.json"))
    #expect(try installation.health() == .missing)
    try installation.remove()
    #expect(!FileManager.default.fileExists(atPath: home.path))
    try installation.install()
    #expect(try installation.health() == .installed)
    #expect(try json(installation) as NSDictionary == ["dilated": entry] as NSDictionary)
    try installation.remove()
    #expect(try json(installation).isEmpty)
  }

  @Test func setupIntoAnEmptyObject() throws {
    let (_, installation) = rig()
    try write(Data("{}".utf8), to: installation)
    try installation.install()
    #expect(try installation.health() == .installed)
    try installation.remove()
    #expect(try installation.health() == .missing)
    #expect(try json(installation).isEmpty)
  }

  @Test func flatEventsStayFlatAndOnlyToolUseIsGrouped() throws {
    let (_, installation) = rig()
    try installation.install()
    let entry = try #require(try json(installation)["dilated"] as? [String: [[String: Any]]])
    #expect(Set(entry.keys) == ["PreInvocation", "PostInvocation", "PostToolUse", "Stop"])
    for event in ["PreInvocation", "PostInvocation", "Stop"] {
      let item = try #require(entry[event]?.first)
      #expect(item["command"] as? String == command, "\(event)")
      #expect(item["hooks"] == nil && item["matcher"] == nil, "\(event)")
    }
    let group = try #require(entry["PostToolUse"]?.first)
    #expect(group["command"] == nil)
    #expect(group["matcher"] as? String == "")
    #expect((group["hooks"] as? [[String: Any]])?.first?["command"] as? String == command)
  }

  @Test func otherEntriesSurviveSetupAndRemovalByteForByte() throws {
    let (_, installation) = rig()
    let original = try encoded(others)
    try write(original, to: installation)
    #expect(try installation.health() == .missing)
    try installation.install()
    let installed = try text(installation)
    var expected = others
    expected["dilated"] = entry
    #expect(try json(installation) as NSDictionary == expected as NSDictionary)
    try installation.install()
    #expect(try text(installation) == installed)
    try installation.remove()
    #expect(try text(installation) == original)
  }

  @Test func removalWithoutDilatedsHooksDoesNotRewriteTheFile() throws {
    for text in [
      #"{"z":{},"a":{"Stop":[{"type":"command","command":"echo"}]}}"#,
      #"{"dilated":{"enabled":false}}"#, #"{"dilated":{}}"#,
    ] {
      let (_, installation) = rig()
      try write(Data(text.utf8), to: installation)
      try installation.remove()
      #expect(try self.text(installation) == Data(text.utf8), "\(text)")
    }
  }

  @Test func handlersSomeoneAddedToDilatedsEntryStay() throws {
    let (_, installation) = rig()
    let custom: [String: Any] = ["type": "command", "command": "echo mine"]
    let seed: [String: Any] = [
      "dilated": ["Stop": [custom], "PreToolUse": [["matcher": "", "hooks": [custom]]]]
    ]
    try write(try encoded(seed), to: installation)
    try installation.install()
    #expect(try installation.health() == .installed)
    try installation.remove()
    #expect(try text(installation) == encoded(seed))
  }

  enum Edit: String, CaseIterable, CustomTestStringConvertible {
    case timeout, nestedStop, extraNestedStop, flatToolUse, moved, missingEvent, matcher
    var testDescription: String { rawValue }
  }

  @Test(arguments: Edit.allCases)
  func repairRestoresAnEditedEntry(_ edit: Edit) throws {
    let (_, installation) = rig()
    var edited = entry
    var stale = handler
    switch edit {
    case .timeout:
      stale["timeout"] = 30
      edited["Stop"] = [stale]
    case .nestedStop: edited["Stop"] = [["hooks": [handler]]]
    case .extraNestedStop: edited["Stop"] = [handler, ["hooks": [handler]]]
    case .flatToolUse: edited["PostToolUse"] = [handler]
    case .moved:
      stale["command"] = command.replacingOccurrences(of: "/Applications/", with: "/Volumes/Old/")
      edited["PreInvocation"] = [stale]
    case .missingEvent: edited["PreInvocation"] = nil
    case .matcher: edited["PostToolUse"] = [["matcher": "run_command", "hooks": [handler]]]
    }
    var seed = others
    seed["dilated"] = edited
    try write(try encoded(seed), to: installation)
    #expect(try installation.health() == .drifted)
    try installation.install()
    #expect(try installation.health() == .installed)
    seed["dilated"] = entry
    #expect(try json(installation) as NSDictionary == seed as NSDictionary)
  }

  @Test func aDisabledEntryIsOffAndNotRepairedOver() throws {
    let (_, installation) = rig()
    try installation.install()
    var disabled = entry
    disabled["enabled"] = false
    let original = try encoded(["dilated": disabled])
    try write(original, to: installation)
    #expect(try installation.health() == .off)
    let error = #expect(throws: InputError.self) { try installation.install() }
    #expect(
      error?.localizedDescription
        == "Antigravity settings disable Dilated hooks. Enable them there, then repair.")
    #expect(try text(installation) == original)
    try installation.remove()
    #expect(try json(installation).isEmpty)

    var enabled = entry
    enabled["enabled"] = true
    try write(try encoded(["dilated": enabled]), to: installation)
    #expect(try installation.health() == .installed)
  }

  @Test(arguments: [
    "", "{bad", "[]", #""text""#, #"{"dilated":1}"#, #"{"dilated":{"Stop":1}}"#,
    #"{"dilated":{"PreInvocation":["x"]}}"#,
  ])
  func malformedFilesAreLeftAlone(_ text: String) throws {
    let (_, installation) = rig()
    try write(Data(text.utf8), to: installation)
    #expect(throws: (any Error).self) { try installation.health() }
    #expect(throws: (any Error).self) { try installation.install() }
    #expect(throws: (any Error).self) { try installation.remove() }
    #expect(try self.text(installation) == Data(text.utf8))
    #expect(
      try FileManager.default.contentsOfDirectory(
        atPath: installation.settingsURL.deletingLastPathComponent().path) == ["hooks.json"])
  }

  @Test func aFileThatIsNotAnObjectSaysItWasNotChanged() throws {
    let (_, installation) = rig()
    try write(Data("[]".utf8), to: installation)
    let error = #expect(throws: InputError.self) { try installation.install() }
    #expect(
      error?.localizedDescription
        == "Antigravity settings must be a JSON object. The file wasn't changed.")
  }

  private func parse(_ fields: [String: Any]) throws -> AgentCommand {
    var input: [String: Any] = [
      "conversationId": "c1", "rootConversationId": "c1", "cwd": "/tmp",
    ]
    input.merge(fields) { _, new in new }
    return try AgentHookInput.command(
      data: JSONSerialization.data(withJSONObject: input), pid: 42, tool: .antigravity,
      environment: [:])
  }

  @Test(arguments: [
    ("PreInvocation", AgentCommand.Verb.begin), ("PostInvocation", .renew),
    ("PostToolUse", .renew), ("Stop", .end),
  ])
  func events(_ event: String, _ verb: AgentCommand.Verb) throws {
    let command = try parse(["hookEventName": event, "invocationNum": 0])
    #expect(command.verb == verb && command.agent == "antigravity" && command.run == "c1")
    #expect(command.decidedByHook && !command.waiting && command.turn == nil)
    #expect(command.pid == (verb == .end ? nil : 42))
  }

  /// `fields` is JSON, so true, false, 0 and "false" stay distinct.
  @Test(arguments: [
    (#""fullyIdle":true"#, AgentCommand.Verb.end),
    (#""fullyIdle":false"#, .renew),
    (#""fullyIdle":false,"error":"","terminationReason":"model_stop""#, .renew),
    (#""fullyIdle":false,"error":null,"continuationActive":true"#, .renew),
    (#""terminationReason":"model_stop""#, .end),
    (#""fullyIdle":null"#, .end),
    (#""fullyIdle":0"#, .end),
    (#""fullyIdle":"false""#, .end),
    (#""fullyIdle":false,"error":"boom""#, .end),
    (#""fullyIdle":false,"error":{"code":1}"#, .end),
    (#""fullyIdle":false,"terminationReason":"USER_CANCELED""#, .end),
    (#""fullyIdle":false,"terminationReason":"ERROR""#, .end),
  ])
  func stopKeepsOnlyBackgroundWork(_ fields: String, _ verb: AgentCommand.Verb) throws {
    let data = Data(#"{"conversationId":"c1","hookEventName":"Stop",\#(fields)}"#.utf8)
    let command = try AgentHookInput.command(data: data, pid: 42, tool: .antigravity)
    #expect(command.verb == verb)
  }

  @Test(arguments: [
    "", "not json", "[]", "{}", #"{"hookEventName":"Stop"}"#,
    #"{"conversationId":"c1"}"#, #"{"conversationId":"c1","hook_event_name":"Stop"}"#,
    #"{"conversationId":"c1","hookEventName":"PreToolUse"}"#,
    #"{"conversationId":"","hookEventName":"PreInvocation"}"#,
    #"{"conversationId":"../../x","hookEventName":"PreInvocation"}"#,
    #"{"conversationId":"a b;rm","hookEventName":"PreInvocation"}"#,
    #"{"conversationId":7,"hookEventName":"PreInvocation"}"#,
    #"{"rootConversationId":"c1","hookEventName":"PreInvocation"}"#,
    #"{"conversationId":"\#(String(repeating: "a", count: 65))","hookEventName":"Stop"}"#,
  ])
  func hostileInputIsRejected(_ text: String) {
    #expect(throws: (any Error).self) {
      try AgentHookInput.command(data: Data(text.utf8), pid: 42, tool: .antigravity)
    }
  }

  @Test func oversizedInputIsRejected() {
    #expect(throws: (any Error).self) {
      try parse(["hookEventName": "PostToolUse", "output": String(repeating: "a", count: 1 << 20)])
    }
  }

  private func turnRig() -> TurnRig { TurnRig(directory: folders.url("antigravity-turn-")) }

  enum Ending: String, CaseIterable, CustomTestStringConvertible {
    case menu, renewerNoticesFirst
    var testDescription: String { rawValue }
  }

  @Test(arguments: Ending.allCases)
  func aHoldEndedMidTurnStaysEnded(_ ending: Ending) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    #expect(rig.holds == 1)
    let deadline = rig.record()?.hookRenewUntil
    rig.now += 60
    rig.engine.stop(id: try #require(rig.engine.holds.first?.id), now: rig.now)
    if ending == .renewerNoticesFirst { await rig.renewerTick() }
    try await rig.restOfTurn()
    #expect(rig.holds == 0)
    #expect(rig.record()?.ended == true)
    #expect(rig.record()?.hookRenewUntil == deadline)
    // Still ended once the quiet limit has passed.
    rig.now += 3600
    try await rig.hook("PreInvocation", number: 3)
    #expect(rig.holds == 0)
    try await rig.hook("PreInvocation", number: 0)
    #expect(rig.holds == 1)
    #expect(rig.record()?.ended == nil)
  }

  @Test func quittingMidTurnNeverOpensTheAppUntilTheNextTurn() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.now += 60
    try rig.quit()
    try await rig.restOfTurn()
    #expect(rig.launches == 0 && !rig.running)
    rig.now += 3600
    try await rig.restOfTurn()
    #expect(rig.launches == 0 && !rig.running)
    try await rig.hook("PreInvocation", number: 0)
    #expect(rig.launches == 1 && rig.holds == 1)
  }

  @Test func reopeningTheAppMidTurnDoesNotStartTheHoldAgain() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    try rig.quit()
    rig.running = true
    try await rig.restOfTurn()
    #expect(rig.holds == 0)
  }

  @Test(arguments: [false, true])
  func aLapsedHoldStartsAgainOnTheNextModelCall(_ toolFinishesFirst: Bool) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.now += 1800 + AgentLifecycle.leaseSeconds
    #expect(rig.holds == 0)
    if toolFinishesFirst {
      await rig.renewerTick()
      try await rig.hook("PostToolUse")
      #expect(rig.holds == 0 && rig.record()?.ended == nil)
    }
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 1)
  }

  @Test func aContinuingCallRenewsTheHoldItHas() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    let id = try #require(rig.engine.holds.first?.id)
    rig.now += 300
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.engine.holds.map(\.id) == [id])
    #expect(rig.record()?.hookRenewUntil == rig.now + 1800)
  }

  enum Wake: String, CaseIterable, CustomTestStringConvertible {
    case modelCall, renewer, toolResult
    var testDescription: String { rawValue }
  }

  /// The Mac slept, or the renewer died in a long tool call: the lease ran out on its own.
  @Test(arguments: [11.0, 20, 29], Wake.allCases)
  func aLeaseThatRanOutMidTurnStartsAgain(_ minutes: Double, _ wake: Wake) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.now += minutes * 60
    #expect(rig.holds == 0)
    switch wake {
    case .modelCall: break
    case .renewer: await rig.renewerTick()
    case .toolResult: try await rig.hook("PostToolUse")
    }
    #expect(rig.record()?.ended == nil)
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 1)
  }

  enum Stopped: String, CaseIterable, CustomTestStringConvertible {
    case oneHold, everything, stillPaused, sleep, lowBattery, heat, lowPowerMode
    var testDescription: String { rawValue }
  }

  /// Nothing calls between the stop and the gap, so only the app can say what happened.
  @Test(arguments: [11.0, 20, 29], Stopped.allCases)
  func aStoppedHoldStaysEndedAfterTheSameGap(_ minutes: Double, _ stopped: Stopped) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.now += 60
    switch stopped {
    case .oneHold:
      rig.engine.stop(id: try #require(rig.engine.holds.first?.id), now: rig.now)
    case .everything:
      rig.engine.stopAll(now: rig.now)
      rig.engine.resumeAutomation()
    case .stillPaused: rig.engine.stopAll(now: rig.now)
    case .sleep:
      rig.engine.stopAll(reason: .sleep, now: rig.now)
      rig.engine.resumeAutomation()
    case .lowBattery:
      rig.engine.batteryFloor = 20
      rig.engine.updatePower(.init(onBattery: true, batteryPercent: 10), now: rig.now)
    case .heat:
      rig.engine.heatStop = true
      rig.engine.updatePower(.init(thermal: .serious), now: rig.now)
    case .lowPowerMode: rig.engine.updatePower(.init(lowPowerMode: true), now: rig.now)
    }
    #expect(rig.holds == 0)
    // Whatever stopped it has cleared by the next call.
    rig.engine.updatePower(.init(), now: rig.now)
    rig.now += minutes * 60
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 0)
    #expect(rig.record()?.ended == true)
  }

  @Test(arguments: [true, false])
  func agentEndStopsTheRestOfTheTurn(running: Bool) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    if !running { try rig.crash() }
    try await rig.end()
    #expect(rig.record()?.ended == true)
    rig.running = true
    try await rig.restOfTurn()
    await rig.renewerTick()
    #expect(rig.holds == 0)
    try await rig.hook("PreInvocation", number: 0)
    #expect(rig.holds == 1)
  }

  /// Away longer than the lease: the hold ran out, which isn't a stop.
  @Test func aSetAsideHoldThatRanOutLetsTheTurnStartAgain() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.engine.suspendForUserSwitch(capture: true, now: rig.now)
    rig.now += 700
    await rig.renewerTick()
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.record()?.ended == nil)
    _ = rig.engine.resumeAfterUserReturn(now: rig.now)
    #expect(rig.holds == 0)
    try await rig.hook("PreInvocation", number: 2)
    #expect(rig.holds == 1)
  }

  /// The app remembers more stops than can happen between two of one run's events.
  @Test func manyLaterStopsDontTurnAStopIntoALapse() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.engine.stop(id: try #require(rig.engine.holds.first?.id), now: rig.now)
    for _ in 0..<200 {
      let other = try rig.engine.start(source: .manual, label: "other", now: rig.now)
      rig.engine.stop(id: other.id, now: rig.now)
    }
    rig.now += 700
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 0)
  }

  /// A user switch ends the hold and brings the same one back, so it can lapse like any other.
  @Test func aHoldRestoredAfterAUserSwitchCanStillLapse() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.engine.suspendForUserSwitch(capture: true, now: rig.now)
    _ = rig.engine.resumeAfterUserReturn(now: rig.now)
    #expect(rig.holds == 1)
    rig.now += 1200
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 1)
  }

  enum Away: String, CaseIterable, CustomTestStringConvertible {
    case nothing, modelCall, toolResult, renewer, newTurn
    var testDescription: String { rawValue }
  }

  private func call(_ away: Away, on rig: TurnRig, _ conversation: String = "c1") async throws {
    switch away {
    case .nothing: break
    case .modelCall: try await rig.hook("PreInvocation", conversation, number: 1)
    case .toolResult: try await rig.hook("PostToolUse", conversation)
    case .renewer: await rig.renewerTick(conversation)
    case .newTurn: try await rig.hook("PreInvocation", conversation, number: 0)
    }
  }

  /// Resume when you return: the hold is set aside, not ended, however long the user is away.
  @Test(arguments: [1.0, 20], Away.allCases)
  func aHoldSetAsideForTheUsersReturnIsNotEnded(_ minutes: Double, _ away: Away) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    let id = try #require(rig.engine.holds.first?.id)
    rig.now += 30
    rig.engine.suspendForUserSwitch(capture: true, now: rig.now)
    try await call(away, on: rig)
    #expect(rig.holds == 0)
    #expect(rig.record()?.ended == nil)
    rig.now += minutes * 60
    _ = rig.engine.resumeAfterUserReturn(now: rig.now)
    #expect(rig.holds == (minutes < 10 ? 1 : 0))
    try await rig.hook("PreInvocation", number: 2)
    #expect(rig.holds == 1)
    #expect((rig.engine.holds.first?.id == id) == (minutes < 10))
  }

  enum Dropped: String, CaseIterable, CustomTestStringConvertible {
    case settingOff, discarded, stoppedWhileAway, stopAllWhileAway, sleepWhileAway,
      pausedBeforeTheSwitch
    var testDescription: String { rawValue }
  }

  @Test(arguments: Dropped.allCases, [Away.nothing, .modelCall, .renewer])
  func aHoldThatWontComeBackStaysEnded(_ dropped: Dropped, _ away: Away) async throws {
    for (conversation, minutes) in [("short", 1.0), ("long", 20)] {
      let rig = turnRig()
      try await rig.hook("PreInvocation", conversation, number: 0)
      let id = try #require(rig.engine.holds.first?.id)
      rig.now += 30
      if dropped == .pausedBeforeTheSwitch { rig.engine.stopAll(now: rig.now) }
      rig.engine.suspendForUserSwitch(capture: dropped != .settingOff, now: rig.now)
      switch dropped {
      case .stoppedWhileAway: rig.engine.stop(id: id, now: rig.now)
      case .stopAllWhileAway: rig.engine.stopAll(now: rig.now)
      case .sleepWhileAway: rig.engine.stopAll(reason: .sleep, now: rig.now)
      case .settingOff, .discarded, .pausedBeforeTheSwitch: break
      }
      try await call(away, on: rig, conversation)
      if dropped == .discarded { rig.engine.discardUserReturnRestoration() }
      rig.now += minutes * 60
      _ = rig.engine.resumeAfterUserReturn(now: rig.now)
      rig.engine.resumeAutomation()
      try await rig.hook("PreInvocation", conversation, number: 2)
      #expect(rig.holds == 0, "\(conversation)")
      #expect(rig.record(conversation)?.ended == true, "\(conversation)")
    }
  }

  @Test(arguments: [Away.nothing, .modelCall, .renewer])
  func aHoldStoppedAfterTheUserReturnsStaysEnded(_ away: Away) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.engine.suspendForUserSwitch(capture: true, now: rig.now)
    try await call(away, on: rig)
    rig.now += 60
    _ = rig.engine.resumeAfterUserReturn(now: rig.now)
    rig.engine.stop(id: try #require(rig.engine.holds.first?.id), now: rig.now)
    rig.now += 1200
    try await rig.hook("PreInvocation", number: 2)
    #expect(rig.holds == 0)
    #expect(rig.record()?.ended == true)
  }

  /// Nothing calls between the quit and the gap, so only the saved state can say what happened.
  @Test(arguments: [11.0, 20, 29], Wake.allCases)
  func aHoldLiveAtAQuitStaysEndedAfterARelaunch(_ minutes: Double, _ wake: Wake) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.now += 60
    try rig.quit()
    rig.running = true
    rig.now += minutes * 60
    switch wake {
    case .modelCall: break
    case .renewer: await rig.renewerTick()
    case .toolResult: try await rig.hook("PostToolUse")
    }
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 0)
    #expect(rig.record()?.ended == true)
    try await rig.hook("PreInvocation", number: 0)
    #expect(rig.holds == 1)
  }

  @Test func aSecondRelaunchStillKnowsTheHoldWasQuit() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    try rig.quit()
    rig.now += 300
    try rig.quit()
    rig.running = true
    rig.now += 900
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 0)
  }

  @Test func quittingWhileAHoldIsSetAsideEndsIt() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.engine.suspendForUserSwitch(capture: true, now: rig.now)
    try rig.quit()
    rig.running = true
    rig.engine.resumeAutomation()
    rig.now += 1200
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 0)
    #expect(rig.record()?.ended == true)
  }

  enum Gone: String, CaseIterable, CustomTestStringConvertible {
    case crash, updateRelaunch, lapsedBeforeTheQuit
    var testDescription: String { rawValue }
  }

  /// None of these is the user ending the hold, so it still counts as run out.
  @Test(arguments: Gone.allCases)
  func aHoldLostWithoutAQuitStartsAgain(_ gone: Gone) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    switch gone {
    case .crash: try rig.crash()
    case .updateRelaunch: try rig.quit(reason: .update)
    case .lapsedBeforeTheQuit:
      rig.now += AgentLifecycle.leaseSeconds + 60
      try rig.quit()
    }
    rig.running = true
    rig.now += 1200
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 1)
  }

  enum Held: String, CaseIterable, CustomTestStringConvertible {
    case noRecord, live, ended, lapsed
    var testDescription: String { rawValue }
  }

  @Test(arguments: Held.allCases, [true, false])
  func aContinuingCallNeverMayOpenTheApp(_ held: Held, _ open: Bool) async throws {
    let rig = turnRig()
    if held != .noRecord { try await rig.hook("PreInvocation", number: 0) }
    switch held {
    case .noRecord, .live: break
    case .ended:
      rig.engine.stop(id: try #require(rig.engine.holds.first?.id), now: rig.now)
      try await rig.hook("PostToolUse")
    case .lapsed: rig.now += 2400
    }
    if !open { try rig.quit() }
    let opening = rig.openingCalls
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.openingCalls == opening)
    #expect(rig.launches == 0 && rig.running == open)
    #expect(rig.holds == (open && held != .ended ? 1 : 0))
  }

  @Test(arguments: [true, false])
  func aRefusedTurnStartThenQuitDoesNotOpenTheApp(_ paused: Bool) async throws {
    let rig = turnRig()
    if paused {
      rig.engine.stopAll(now: rig.now)
    } else {
      rig.engine.batteryFloor = 20
      rig.engine.updatePower(.init(onBattery: true, batteryPercent: 10), now: rig.now)
    }
    try await rig.hook("PreInvocation", number: 0)
    #expect(rig.holds == 0)
    try rig.quit()
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.launches == 0 && !rig.running)
  }

  @Test(arguments: [3, nil] as [Int?])
  func aCallWithNoRecordBegins(_ number: Int?) async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: number)
    #expect(rig.holds == 1)
  }

  @Test func aStopWhoseSleepRestoreFailedDoesNotEndTheTurnsLaterHolds() async throws {
    let rig = TurnRig(directory: folders.url("antigravity-restore-"))
    try await rig.hook("PreInvocation", number: 0)
    rig.sleepRestoreFails = true
    try await rig.hook("Stop")
    #expect(rig.holds == 0 && rig.record() == nil)
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 1)
  }

  @Test func stopForgetsThatTheHoldEnded() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.engine.stop(id: try #require(rig.engine.holds.first?.id), now: rig.now)
    try await rig.hook("PreInvocation", number: 1)
    #expect(rig.holds == 0)
    try await rig.hook("Stop", fields: ["fullyIdle": true])
    #expect(rig.record() == nil)
    try await rig.hook("PreInvocation", number: 4)
    #expect(rig.holds == 1)
  }

  @Test func resumingAutomationDoesNotReviveTheTurn() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", number: 0)
    rig.engine.stopAll(now: rig.now)
    try await rig.hook("PreInvocation", number: 1)
    rig.engine.resumeAutomation()
    try await rig.restOfTurn()
    #expect(rig.holds == 0)
    try await rig.hook("PreInvocation", number: 0)
    #expect(rig.holds == 1)
  }

  @Test func oneConversationsEndedHoldLeavesTheOtherAlone() async throws {
    let rig = turnRig()
    try await rig.hook("PreInvocation", "a", number: 0)
    let first = try #require(rig.engine.holds.first?.id)
    try await rig.hook("PreInvocation", "b", number: 0)
    rig.engine.stop(id: first, now: rig.now)
    try await rig.restOfTurn("a")
    try await rig.restOfTurn("b")
    #expect(rig.holds == 1)
    #expect(rig.record("a")?.ended == true)
    #expect(rig.record("b")?.ended == nil)
  }

  @Test(
    arguments: [
      ("0", false), ("0.0", false), ("1", true), ("-1", true), ("0.5", true), (#""0""#, true),
      ("false", true), ("null", true), (nil, true),
    ] as [(String?, Bool)])
  func onlyInvocationZeroStartsATurn(_ number: String?, _ continues: Bool) throws {
    let field = number.map { #","invocationNum":\#($0)"# } ?? ""
    let data = Data(#"{"conversationId":"c1","hookEventName":"PreInvocation"\#(field)}"#.utf8)
    let command = try AgentHookInput.command(data: data, pid: 42, tool: .antigravity)
    #expect(command.verb == .begin && command.continuesTurn == continues)
  }

  @Test func subagentsAndTheirParentHoldSeparately() async throws {
    let app = AntigravityApp()
    let lifecycle = AgentLifecycle(stateDirectory: folders.url("antigravity-runs-")) {
      app.send($0)
    }
    func send(_ event: String, _ conversation: String, _ fields: [String: Any] = [:])
      async throws
    {
      var input = fields
      input["hookEventName"] = event
      input["conversationId"] = conversation
      input["rootConversationId"] = "parent"
      _ = try await lifecycle.run(try parse(input))
    }
    try await send("PreInvocation", "parent")
    let parent = try #require(app.engine.holds.first?.id)
    try await send("PreInvocation", "parent")
    #expect(app.engine.holds.map(\.id) == [parent])
    try await send("PreInvocation", "child")
    #expect(app.engine.holds.count == 2)
    #expect(app.engine.holds.allSatisfy { $0.label == "Agent antigravity · decided by: hook" })
    try await send("Stop", "child", ["fullyIdle": true])
    #expect(app.engine.holds.map(\.id) == [parent])
    try await send("Stop", "parent", ["fullyIdle": false])
    #expect(app.engine.holds.map(\.id) == [parent])
    try await send("Stop", "parent", ["fullyIdle": true])
    #expect(app.engine.holds.isEmpty)
    // A late report after Stop can't bring the hold back.
    try await send("PostInvocation", "parent")
    try await send("PostToolUse", "parent")
    #expect(app.engine.holds.isEmpty)
  }

  @Test(arguments: [("antigravity", 1800.0), ("claude", 3600), ("gemini", 3600), ("grok", 3600)])
  func quietRunsStopRenewingAtTheirLimit(_ agent: String, _ limit: TimeInterval) async throws {
    #expect(AgentLifecycle.hookQuietSeconds(for: agent) == limit)
    let app = AntigravityApp()
    let lifecycle = AgentLifecycle(stateDirectory: folders.url("antigravity-quiet-")) {
      app.send($0)
    }
    let start = Date(timeIntervalSince1970: 1_800_000_000)
    let begin = AgentCommand(
      verb: .begin, agent: agent, run: "r", json: false, decidedByHook: true)
    // The renewer and the CLI renew without a hook's say.
    let renewer = AgentCommand(verb: .renew, agent: agent, run: "r", json: false)
    var hook = renewer
    hook.decidedByHook = true
    // A new hold, a repeated begin and a hook renewal each start the window over.
    for (command, offset) in [(begin, 0.0), (begin, 100), (hook, 200)] {
      let now = start.addingTimeInterval(offset)
      #expect(try await lifecycle.run(command, now: now).ok)
      #expect(lifecycle.currentRecord(for: command)?.hookRenewUntil == now + limit)
      #expect(try await lifecycle.run(renewer, now: now + limit - 1).ok)
      let late = try await lifecycle.run(renewer, now: now + limit)
      #expect(!late.ok && late.code == WakeError.holdNotFound.rawValue)
    }
  }
}
