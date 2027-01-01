import Darwin
import DilatedCore
import Foundation

/// `dilated agent begin|renew|end --agent NAME --run ID`: an idempotent, Stop-safe wrapper over the
/// renewable hold API so any agent hook can call one contract. It keeps a run-id to hold-id record
/// under the state directory and never recreates a hold after Stop or an ended-ID reply.
public struct AgentCommand: Equatable, Sendable {
  public enum Verb: String, Sendable { case begin, renew, end }
  public var verb: Verb
  public var agent: String
  public var run: String
  public var json: Bool
  /// The agent process ID. CLI `begin --pid` and hook begin/renew commands use it to start
  /// a detached renewer while that process runs.
  public var pid: Int32?
  public var decidedByHook: Bool
  public var waiting = false
  /// A begin from a later model call of a turn already under way, not from its start.
  public var continuesTurn = false
  /// The agent's own ID for the turn, when its hooks report one.
  public var turn: String?
  /// A Claude, Codex or Grok Stop, which another tool's Stop hook can block, continuing the same
  /// turn.
  var stopsTurn = false
  /// A Claude, Codex or Grok tool result, which shows a turn Stop just ended is still going.
  var resumesTurn = false
  /// Claude's Interrupt, which can leave the run's background agents working.
  var interruptsTurn = false
  /// A Claude tool result from a subagent, which shows one still working after an Interrupt.
  var resumesAgent = false

  public static func hookLabel(for agent: String) -> String {
    Hold.agentHookLabel(agent)
  }

  public init(
    verb: Verb, agent: String, run: String, json: Bool, pid: Int32? = nil,
    decidedByHook: Bool = false
  ) {
    self.verb = verb
    self.agent = agent
    self.run = run
    self.json = json
    self.pid = pid
    self.decidedByHook = decidedByHook
  }

  static let usage =
    "Use dilated agent begin|renew|end --agent NAME --run ID [--pid N] [--json]; --pid is for begin."

  /// Digits only, above 1, a live process, and one this user owns.
  public static func validate(pid text: String, pids: AgentPIDs = .system) throws -> Int32 {
    guard !text.isEmpty, text.utf8.count <= 10, text.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }),
      let value = Int32(text), value > 1
    else {
      throw InputError.commandLine("--pid must be the numeric ID of your agent process.")
    }
    guard pids.owner(value) == pids.uid() else {
      throw InputError.commandLine("--pid must be a running process you own.")
    }
    return value
  }

  public static func validate(agent: String, run: String) throws {
    guard Hold.isAgentName(agent) else {
      throw InputError.commandLine("--agent must be 1-32 letters, digits, hyphens or underscores.")
    }
    guard Hold.isAgentIdentifier(run, limit: 64) else {
      throw InputError.commandLine("--run must be 1-64 letters, digits, hyphens or underscores.")
    }
  }

  /// `arguments` is the full argument list, starting with `agent`.
  public static func parse(_ arguments: [String], pids: AgentPIDs = .system) throws -> AgentCommand
  {
    guard arguments.count >= 2, let verb = Verb(rawValue: arguments[1]) else {
      throw InputError.commandLine(usage)
    }
    var agent: String?
    var run: String?
    var pid: Int32?
    var json = false
    var index = 2
    while index < arguments.count {
      let flag = arguments[index]
      index += 1
      switch flag {
      case "--json":
        guard !json else { throw InputError.commandLine("Unknown or repeated option: \(flag)") }
        json = true
      case "--pid":
        guard verb == .begin, pid == nil, index < arguments.count else {
          throw InputError.commandLine("Unknown or repeated option: \(flag)")
        }
        pid = try validate(pid: arguments[index], pids: pids)
        index += 1
      case "--agent", "--run":
        guard index < arguments.count else {
          throw InputError.commandLine("Missing value for \(flag).")
        }
        let value = arguments[index]
        index += 1
        if flag == "--agent" {
          guard agent == nil else {
            throw InputError.commandLine("Unknown or repeated option: \(flag)")
          }
          agent = value
        } else {
          guard run == nil else {
            throw InputError.commandLine("Unknown or repeated option: \(flag)")
          }
          run = value
        }
      default: throw InputError.commandLine("Unknown or repeated option: \(flag)")
      }
    }
    guard let agent, let run else { throw InputError.commandLine(usage) }
    try validate(agent: agent, run: run)
    return AgentCommand(verb: verb, agent: agent, run: run, json: json, pid: pid)
  }
}

public struct AgentRunRecord: Codable, Equatable, Sendable {
  public var holdID: UUID
  public var lastRenew: Date
  /// The detached renewer for this run, with its start time so a recycled pid isn't mistaken for it.
  public var renewerPID: Int32?
  public var renewerStartMicros: Int64?
  public var hookRenewUntil: Date?
  /// Boot-relative nanoseconds when the most recent hook entered the lifecycle.
  var hookReportUptime: UInt64?
  /// The turn that last began this run. An end that names another turn leaves the hold alone.
  public var turn: String?
  /// Set when the hold was ended rather than left to lapse, so the turn can't start another.
  public var ended: Bool?

  public init(
    holdID: UUID, lastRenew: Date, renewerPID: Int32? = nil, renewerStartMicros: Int64? = nil,
    hookRenewUntil: Date? = nil, turn: String? = nil
  ) {
    self.holdID = holdID
    self.lastRenew = lastRenew
    self.renewerPID = renewerPID
    self.renewerStartMicros = renewerStartMicros
    self.hookRenewUntil = hookRenewUntil
    self.turn = turn
  }
}

public struct AgentLifecycle {
  public static let leaseSeconds: TimeInterval = 600
  public static let hookQuietSeconds: TimeInterval = 3600
  /// Antigravity reports nothing when a turn is cancelled, so its quiet runs end sooner.
  public static func hookQuietSeconds(for agent: String) -> TimeInterval {
    agent == AgentHookTool.antigravity.rawValue ? 1800 : hookQuietSeconds
  }
  public let directory: URL
  /// Sends one request to the app, launching it first when the caller wants that.
  public let transport: (ControlRequest) async throws -> ControlResponse
  /// The same, without opening a closed app. Every request of a continuing turn goes through it.
  public let quietTransport: (ControlRequest) async throws -> ControlResponse
  public let pids: AgentPIDs
  /// Starts a detached renewer for a run and returns its pid. Nil means `--pid` starts nothing.
  public let spawnRenewer: (@Sendable (AgentCommand, Int32) throws -> Int32)?

  /// Test seam: runs between the stale check and taking the lock.
  var beforePruneLock: (@Sendable (URL) -> Void)?

  public init(
    stateDirectory: URL, pids: AgentPIDs = .system,
    spawnRenewer: (@Sendable (AgentCommand, Int32) throws -> Int32)? = nil,
    quietTransport: ((ControlRequest) async throws -> ControlResponse)? = nil,
    transport: @escaping (ControlRequest) async throws -> ControlResponse
  ) {
    self.directory = stateDirectory.appendingPathComponent("agents", isDirectory: true)
    self.pids = pids
    self.spawnRenewer = spawnRenewer
    self.quietTransport = quietTransport ?? transport
    self.transport = transport
  }

  /// The saved record for a run, if any. The renewer uses it to notice `end`.
  public func currentRecord(for command: AgentCommand) -> AgentRunRecord? { load(command) }

  private func file(_ command: AgentCommand, suffix: String = "json") -> URL {
    directory.appendingPathComponent("\(command.agent).\(command.run).\(suffix)")
  }

  private func load(_ command: AgentCommand) -> AgentRunRecord? {
    guard let data = try? Data(contentsOf: file(command)), data.count <= 4096 else { return nil }
    return try? WireJSON.decode(AgentRunRecord.self, from: data)
  }

  private func save(_ record: AgentRunRecord, for command: AgentCommand) throws {
    let url = file(command)
    try PrivateFile.write(try WireJSON.encode(record), to: url)
  }

  private func clear(_ command: AgentCommand) {
    try? FileManager.default.removeItem(at: file(command))
  }

  /// Serializes concurrent hooks for one run. Held for the whole command, including socket calls.
  private nonisolated(nonsending) func locked<T>(
    _ command: AgentCommand, _ body: () async throws -> T
  ) async throws -> T {
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let path = file(command, suffix: "lock").path
    var descriptor: Int32 = -1
    // pruneStale may unlink a lock file between our open and flock. Re-check the path still
    // names the inode we locked, or two runs could hold "the same" lock on different files.
    for _ in 0..<5 {
      let candidate = open(path, O_CREAT | O_RDWR, 0o600)
      guard candidate >= 0 else {
        throw InputError.commandLine("Couldn't open the agent run lock.")
      }
      guard flock(candidate, LOCK_EX) == 0 else {
        close(candidate)
        throw InputError.commandLine("Couldn't lock the agent run state.")
      }
      var held = stat()
      var named = stat()
      if fstat(candidate, &held) == 0, stat(path, &named) == 0, held.st_ino == named.st_ino,
        held.st_dev == named.st_dev
      {
        descriptor = candidate
        break
      }
      flock(candidate, LOCK_UN)
      close(candidate)
    }
    guard descriptor >= 0 else {
      throw InputError.commandLine("Couldn't lock the agent run state.")
    }
    defer { close(descriptor) }
    defer { flock(descriptor, LOCK_UN) }
    return try await body()
  }

  private nonisolated(nonsending) func lease(_ command: AgentCommand, id: UUID?) async throws
    -> ControlResponse
  {
    var request = ControlRequest(
      action: id == nil ? .lease : .renew, id: id, duration: Self.leaseSeconds)
    if id == nil {
      request.label =
        command.decidedByHook
        ? AgentCommand.hookLabel(for: command.agent) : Hold.agentLabel(command.agent)
    }
    if command.decidedByHook { request.agentPhase = command.waiting ? .waiting : .working }
    // Only a turn's start may open a closed app.
    return try await (command.continuesTurn ? quietTransport : transport)(request)
  }

  /// The turn a Claude, Codex or Grok Stop just ended, kept until something shows that it can't
  /// continue.
  private func stoppedTurn(_ command: AgentCommand) -> String? {
    guard let data = try? Data(contentsOf: file(command, suffix: "stopped")), data.count <= 128
    else { return nil }
    return String(data: data, encoding: .utf8)
  }

  private func forgetStoppedTurn(_ command: AgentCommand) {
    try? FileManager.default.removeItem(at: file(command, suffix: "stopped"))
  }

  /// True after an Interrupt ended a held run, until something else ends or restarts the run.
  private func wasInterrupted(_ command: AgentCommand) -> Bool {
    FileManager.default.fileExists(atPath: file(command, suffix: "interrupted").path)
  }

  private func forgetInterrupt(_ command: AgentCommand) {
    try? FileManager.default.removeItem(at: file(command, suffix: "interrupted"))
  }

  /// A cancelled or slow Grok turn's report can arrive after the next turn has begun. Claude's and
  /// Codex's reports all count, so an ID Dilated didn't expect can't leave a hold behind.
  private func isOlderTurn(_ command: AgentCommand, than record: AgentRunRecord) -> Bool {
    guard command.agent == AgentHookTool.grok.rawValue, let turn = command.turn,
      let current = record.turn
    else { return false }
    return turn != current
  }

  private static let newerTurn = ControlResponse(
    // not localized: only dilated agent shows it
    ok: true, message: "A newer turn holds this run.")

  /// Records the hold a lease just started.
  private nonisolated(nonsending) func keep(
    _ id: UUID, for command: AgentCommand, now: Date, hookReport: HookReport?
  ) async throws -> ControlResponse {
    var record = AgentRunRecord(holdID: id, lastRenew: now, turn: command.turn)
    hookReport?.apply(to: &record)
    do {
      try save(record, for: command)
    } catch {
      // Without the record no later event can end the new hold.
      _ = try? await quietTransport(ControlRequest(action: .release, id: id))
      throw error
    }
    ensureRenewer(command)
    return ControlResponse(ok: true, id: id)
  }

  /// Holds again for a tool result of the turn that Stop just ended, which no other turn can, or of
  /// a subagent still working after an Interrupt, whichever prompt launched it.
  private nonisolated(nonsending) func holdAgain(
    _ command: AgentCommand, now: Date, hookReport: HookReport?
  ) async throws -> ControlResponse {
    let continued =
      command.resumesTurn && command.turn != nil && stoppedTurn(command) == command.turn
    guard continued || (command.resumesAgent && wasInterrupted(command)) else { return Self.ended }
    var command = command
    command.continuesTurn = true
    let started = try await lease(command, id: nil)
    guard started.ok, let id = started.id else {
      // Stopped by the user since, so this run stays ended after Resume too.
      if started.code == WakeError.automationPaused.rawValue {
        forgetStoppedTurn(command)
        forgetInterrupt(command)
      }
      return started
    }
    forgetStoppedTurn(command)
    forgetInterrupt(command)
    return try await keep(id, for: command, now: now, hookReport: hookReport)
  }

  /// Antigravity begins on every model call, so a missing record means begin. A failed renew keeps
  /// its record, to remember a hold that was ended.
  func remembersEnds(_ command: AgentCommand) -> Bool {
    command.agent == AgentHookTool.antigravity.rawValue
  }

  /// Marks the run unless its hold only ran out. Paused automation, a hold the app says it ended and
  /// one gone before its lease was up were all ended. A lease outlived is a sleep or a lost renewer.
  private func noteEnd(
    _ command: AgentCommand, code: String?, saidEnded: Bool = false, now: Date
  ) throws {
    guard var record = load(command), record.ended != true else { return }
    let ranOut = now >= record.lastRenew.addingTimeInterval(Self.leaseSeconds)
    guard
      code == WakeError.automationPaused.rawValue
        || (code == WakeError.holdNotFound.rawValue && (saidEnded || !ranOut))
    else { return }
    record.ended = true
    try save(record, for: command)
  }

  private struct HookReport {
    let uptime: UInt64
    let deadline: Date

    func apply(to record: inout AgentRunRecord) {
      // Hooks are separate processes and may take the lock out of order. The wall clock can
      // move backward between reports, so use the boot-relative sample to order them.
      if let previous = record.hookReportUptime, uptime <= previous { return }
      record.hookReportUptime = uptime
      record.hookRenewUntil = deadline
    }
  }

  /// Renews the recorded hold and saves what came of it. Never creates one.
  private nonisolated(nonsending) func renew(
    _ record: AgentRunRecord, for command: AgentCommand, now: Date, hookReport: HookReport?
  ) async throws -> ControlResponse {
    let renewed: ControlResponse
    do {
      renewed = try await lease(command, id: record.holdID)
    } catch let error as AppConnectionUnavailable {
      // A closed app holds nothing, and opening it again doesn't restore an agent's hold.
      if remembersEnds(command) {
        try noteEnd(command, code: WakeError.holdNotFound.rawValue, now: now)
      }
      throw error
    }
    guard renewed.ok else {
      // A hold set aside for the user's return still belongs to a run whose hooks are reporting.
      if renewed.setAside == true, let hookReport {
        var updated = record
        hookReport.apply(to: &updated)
        try save(updated, for: command)
      }
      if remembersEnds(command) {
        // A hold set aside for the user's return isn't over yet.
        if renewed.setAside != true {
          try noteEnd(
            command, code: renewed.code,
            saidEnded: renewed.released == true || renewed.stopped == true, now: now)
        }
      } else if renewed.code == WakeError.holdNotFound.rawValue {
        clear(command)
      }
      return renewed
    }
    var updated = record
    updated.lastRenew = now
    updated.ended = nil
    hookReport?.apply(to: &updated)
    try save(updated, for: command)
    ensureRenewer(command)
    return ControlResponse(ok: true, id: record.holdID)
  }

  private static let ended = ControlResponse(
    ok: false, message: WakeError.holdNotFound.localizedDescription,
    code: WakeError.holdNotFound.rawValue)

  /// Called under the run lock after a successful `begin --pid`. One renewer per run: a recorded
  /// renewer that's alive with its start time unchanged is kept. A spawn failure leaves the lease
  /// to its TTL rather than failing the begin.
  private func ensureRenewer(_ command: AgentCommand) {
    guard let agentPID = command.pid, let spawnRenewer, var record = load(command) else { return }
    if let existing = record.renewerPID, let started = record.renewerStartMicros,
      pids.startMicros(existing) == started
    {
      return
    }
    guard let child = try? spawnRenewer(command, agentPID),
      let started = pids.startMicros(child)
    else { return }
    record.renewerPID = child
    record.renewerStartMicros = started
    try? save(record, for: command)
  }

  /// Records and lock files untouched this long belong to runs that are long gone.
  public static let staleSeconds: TimeInterval = 86_400

  /// Removes agent state for dead runs. A record goes when it is older than `staleSeconds` and
  /// its renewer isn't alive; a lock file goes when it has no record, is that old, and nobody
  /// holds it. `keeping` is the current run's files. Best effort: failures leave files behind.
  public func pruneStale(now: Date = Date(), keeping: AgentCommand? = nil) {
    let fm = FileManager.default
    guard let urls = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
    else { return }
    let keep = Set(
      keeping.map { [file($0).lastPathComponent, file($0, suffix: "lock").lastPathComponent] }
        ?? [])
    // Read from disk each time: a URL keeps the values it was first asked for.
    func age(_ url: URL) -> TimeInterval {
      let date =
        (try? fm.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date ?? now
      return now.timeIntervalSince(date)
    }
    /// True when the record at `url` is old, unrenewed and has no live renewer.
    func staleRecord(_ url: URL) -> Bool {
      guard age(url) > Self.staleSeconds,
        let data = try? Data(contentsOf: url), data.count <= 4096,
        let record = try? WireJSON.decode(AgentRunRecord.self, from: data),
        now.timeIntervalSince(record.lastRenew) > Self.staleSeconds
      else { return false }
      if let pid = record.renewerPID, let started = record.renewerStartMicros,
        pids.startMicros(pid) == started
      {
        return false
      }
      return true
    }
    /// Runs `body` while holding the lock at `url` without blocking, only if the path still names
    /// the inode that was locked. A busy or replaced lock skips the body.
    func tryLocked(_ url: URL, create: Bool, _ body: () -> Void) {
      let descriptor = open(url.path, create ? O_CREAT | O_RDWR : O_RDWR, 0o600)
      guard descriptor >= 0 else { return }
      defer { close(descriptor) }
      guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return }
      defer { flock(descriptor, LOCK_UN) }
      var held = stat()
      var named = stat()
      guard fstat(descriptor, &held) == 0, stat(url.path, &named) == 0,
        held.st_ino == named.st_ino, held.st_dev == named.st_dev
      else { return }
      body()
    }
    for url in urls where !keep.contains(url.lastPathComponent) {
      switch url.pathExtension {
      case "json":
        guard staleRecord(url) else { continue }
        // A begin for that run may save a fresh record between the read and the removal, so take
        // its lock (never blocking: two begins pruning each other's records must not deadlock)
        // and check again before removing.
        let lock = url.deletingPathExtension().appendingPathExtension("lock")
        beforePruneLock?(url)
        tryLocked(lock, create: true) {
          if staleRecord(url) { try? fm.removeItem(at: url) }
        }
      case "stopped", "interrupted":
        guard age(url) > Self.staleSeconds else { continue }
        let lock = url.deletingPathExtension().appendingPathExtension("lock")
        beforePruneLock?(url)
        tryLocked(lock, create: true) {
          if age(url) > Self.staleSeconds { try? fm.removeItem(at: url) }
        }
      case "lock":
        let record = url.deletingPathExtension().appendingPathExtension("json")
        guard age(url) > Self.staleSeconds, !fm.fileExists(atPath: record.path) else { continue }
        tryLocked(url, create: false) { try? fm.removeItem(at: url) }
      default: continue
      }
    }
  }

  public nonisolated(nonsending) func run(_ command: AgentCommand, now: Date = Date()) async throws
    -> ControlResponse
  {
    let uptime = command.decidedByHook ? clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) : nil
    return try await run(command, now: now, hookReportUptime: uptime)
  }

  nonisolated(nonsending) func run(
    _ command: AgentCommand, now: Date, hookReportUptime: UInt64?
  ) async throws -> ControlResponse {
    let hookReport = hookReportUptime.map {
      HookReport(
        uptime: $0, deadline: now.addingTimeInterval(Self.hookQuietSeconds(for: command.agent)))
    }
    return try await locked(command) {
      if command.verb == .begin { pruneStale(now: now, keeping: command) }
      switch command.verb {
      case .begin:
        forgetStoppedTurn(command)
        forgetInterrupt(command)
        if var record = load(command) {
          if command.continuesTurn {
            // Mid-turn, an ended hold stays ended. One that ran out starts again, and its record
            // stays until the new hold replaces it.
            let renewed = try await renew(record, for: command, now: now, hookReport: hookReport)
            guard renewed.code == WakeError.holdNotFound.rawValue, load(command)?.ended != true
            else { return renewed }
          } else {
            // Saved before asking the app: the turn has started even if the renew fails.
            if record.turn != command.turn || record.ended != nil {
              record.turn = command.turn
              record.ended = nil
              try save(record, for: command)
            }
            let renewed = try await renew(record, for: command, now: now, hookReport: hookReport)
            // Paused or any other refusal leaves things alone. Only an ended ID starts a new hold.
            guard renewed.code == WakeError.holdNotFound.rawValue else { return renewed }
            clear(command)
          }
        }
        let started = try await lease(command, id: nil)
        guard started.ok, let id = started.id else { return started }
        return try await keep(id, for: command, now: now, hookReport: hookReport)
      case .renew:
        guard let record = load(command) else {
          return try await holdAgain(command, now: now, hookReport: hookReport)
        }
        if isOlderTurn(command, than: record) { return Self.newerTurn }
        if !command.decidedByHook, let deadline = record.hookRenewUntil, now >= deadline {
          return Self.ended
        }
        return try await renew(record, for: command, now: now, hookReport: hookReport)
      case .end:
        guard let record = load(command) else {
          // A repeated Stop keeps the stopped turn, and so does a late end of an older Grok one.
          if !command.stopsTurn,
            command.agent != AgentHookTool.grok.rawValue || command.turn == nil
              || command.turn == stoppedTurn(command)
          {
            forgetStoppedTurn(command)
          }
          // A repeated Interrupt leaves the agents working.
          if !command.interruptsTurn { forgetInterrupt(command) }
          // not localized: only dilated agent shows it
          return ControlResponse(ok: true, message: "No active hold for this run.")
        }
        if isOlderTurn(command, than: record) { return Self.newerTurn }
        forgetStoppedTurn(command)
        forgetInterrupt(command)
        // Typed by hand during an Antigravity turn, this is a stop: the turn's later model calls
        // mustn't start another hold.
        func finishRecord() throws {
          guard remembersEnds(command), !command.decidedByHook else { return clear(command) }
          var ended = record
          ended.ended = true
          try save(ended, for: command)
        }
        let released: ControlResponse
        do {
          var request = ControlRequest(action: .release, id: record.holdID)
          if command.decidedByHook { request.agentPhase = .finished }
          released = try await transport(request)
        } catch is AppConnectionUnavailable {
          // A closed app holds nothing: relaunch drops lease holds, so the record is stale.
          try finishRecord()
          // not localized: only dilated agent shows it
          return ControlResponse(ok: true, message: "Released.")
        }
        let missing = released.code == WakeError.holdNotFound.rawValue
        // Turning sleep back on or saving can fail after the hold has gone. The app's own list of
        // holds tells that apart from a refused release.
        let gone =
          released.snapshot.map { !$0.holds.contains { $0.id == record.holdID } } ?? false
        guard released.ok || missing || gone else { return released }
        // Only for a hold that was still there: one the user stopped isn't held again.
        if !missing {
          if command.interruptsTurn {
            // Its agents belong to any earlier prompt, so it doesn't matter which turn this was.
            try PrivateFile.write(Data(), to: file(command, suffix: "interrupted"))
          } else if command.stopsTurn, let turn = command.turn {
            try PrivateFile.write(Data(turn.utf8), to: file(command, suffix: "stopped"))
          }
        }
        try finishRecord()
        guard released.ok || missing else { return released }
        // not localized: only dilated agent shows it
        return ControlResponse(ok: true, message: "Released.")
      }
    }
  }
}
