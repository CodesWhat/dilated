import Darwin
import Foundation

/// Written before sleep is disabled and removed only after a confirmed revert, so a dead app
/// always leaves evidence that this process (and not Amphetamine or the user) disabled sleep.
public struct ClosedLidSessionMarker: Codable, Equatable, Sendable {
  public var pid: Int32
  public var processStartMicros: Int64
  public var generation: UUID
  public var enabledAt: Date

  public init(pid: Int32, processStartMicros: Int64, generation: UUID, enabledAt: Date) {
    self.pid = pid
    self.processStartMicros = processStartMicros
    self.generation = generation
    self.enabledAt = enabledAt
  }
}

/// The state directory the app, the CLI and setup all agree on. `DILATED_STATE_DIR` wins,
/// otherwise it's `Dilated` under `applicationSupport`.
public enum DilatedStateDirectory {
  public static let environmentKey = "DILATED_STATE_DIR"

  public static func resolve(environment: [String: String], applicationSupport: URL) -> URL {
    environment[environmentKey].map { URL(fileURLWithPath: $0) }
      ?? applicationSupport.appendingPathComponent("Dilated")
  }
}

public struct ClosedLidMarkerStore: Sendable {
  public static let fileName = "closed-lid-session.json"
  public static let lockFileName = "closed-lid-session.lock"
  public static let heartbeatFileName = "closed-lid-heartbeat"
  public let file: URL

  public init(directory: URL) { file = directory.appendingPathComponent(Self.fileName) }
  public init(file: URL) { self.file = file }

  /// The advisory lock that serializes the app and the watchdog around the marker and the revert.
  public var lockFile: URL {
    file.deletingLastPathComponent().appendingPathComponent(Self.lockFileName)
  }

  /// Takes the lock without blocking a thread: retries `flock(LOCK_NB)` with a short sleep until
  /// `timeout`, so callers on an actor never wait indefinitely.
  public func acquireLock(
    timeout: Duration = .seconds(5), retry: Duration = .milliseconds(25)
  ) async throws -> ClosedLidFileLock {
    try await ClosedLidFileLock.acquire(at: lockFile, timeout: timeout, retry: retry)
  }

  /// True when a marker is on disk, whether or not it can be read. Only "no such file" counts as
  /// gone.
  public var exists: Bool {
    var info = stat()
    return lstat(file.path, &info) == 0 || (errno != ENOENT && errno != ENOTDIR)
  }

  public func read() -> ClosedLidSessionMarker? {
    guard let data = try? Data(contentsOf: file) else { return nil }
    return try? Self.decoder.decode(ClosedLidSessionMarker.self, from: data)
  }

  /// The liveness file the app rewrites while a session is active. The watchdog reads it with no
  /// help from the app and only cares whether its content keeps changing.
  public var heartbeatFile: URL {
    file.deletingLastPathComponent().appendingPathComponent(Self.heartbeatFileName)
  }

  /// One line: `<generation> <beat count> <wall-clock seconds>`. The count makes every beat
  /// differ even if the wall clock stalls or jumps back.
  public func writeHeartbeat(generation: UUID, count: UInt64, at date: Date) {
    let line = "\(generation.uuidString) \(count) \(Int64(date.timeIntervalSince1970))\n"
    try? PrivateFile.write(Data(line.utf8), to: heartbeatFile)
  }

  public func readHeartbeat() -> String? {
    guard let data = try? Data(contentsOf: heartbeatFile) else { return nil }
    return String(decoding: data, as: UTF8.self)
  }

  public func clearHeartbeat() { try? FileManager.default.removeItem(at: heartbeatFile) }

  /// Atomic: readers see the old marker or the new one, never a partial file.
  public func write(_ marker: ClosedLidSessionMarker) throws {
    try PrivateFile.write(try Self.encoder.encode(marker), to: file)
  }

  /// Removes the marker only when it still belongs to `generation`.
  public func clear(generation: UUID) {
    guard read()?.generation == generation else { return }
    try? FileManager.default.removeItem(at: file)
  }

  /// Removes a marker nothing can decode. Only for a caller holding the lock that has confirmed
  /// sleep is normal.
  public func clearUnreadable() {
    guard exists, read() == nil else { return }
    try? FileManager.default.removeItem(at: file)
  }

  private static var encoder: JSONEncoder {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.sortedKeys]
    return encoder
  }
  private static var decoder: JSONDecoder {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    return decoder
  }
}

public enum ClosedLidSessionError: Error, Equatable, Sendable, LocalizedError {
  case lockTimeout, startTimeUnreadable
  /// The watchdog reverted this session while the app was hung. Not re-enabled silently.
  case revertedWhileUnresponsive

  public var errorDescription: String? {
    switch self {
    case .revertedWhileUnresponsive:
      String(
        localized:
          "Closed-lid stopped because Dilated stopped responding. Enable it again to continue.")
    case .lockTimeout: String(localized: "Closed-lid state is busy. Try again.")
    case .startTimeUnreadable:
      String(localized: "Dilated couldn't read its own start time, so it won't disable sleep.")
    }
  }
}

/// An exclusive advisory `flock` on a file. Released by `release()` or when the object goes away.
public final class ClosedLidFileLock: @unchecked Sendable {
  private let guardLock = NSLock()
  private var descriptor: Int32

  private init(descriptor: Int32) { self.descriptor = descriptor }
  deinit { release() }

  public static func acquire(
    at url: URL, timeout: Duration, retry: Duration
  ) async throws -> ClosedLidFileLock {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let descriptor = open(url.path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw ClosedLidSessionError.lockTimeout }
    let deadline = ContinuousClock.now + timeout
    while true {
      if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
        return ClosedLidFileLock(descriptor: descriptor)
      }
      guard errno == EWOULDBLOCK || errno == EINTR, ContinuousClock.now < deadline else {
        close(descriptor)
        throw ClosedLidSessionError.lockTimeout
      }
      do { try await Task.sleep(for: retry) } catch {
        close(descriptor)
        throw error
      }
    }
  }

  public func release() {
    let held = guardLock.withLock {
      let held = descriptor
      descriptor = -1
      return held
    }
    if held >= 0 {
      flock(held, LOCK_UN)
      close(held)
    }
  }
}

public enum ProcessStartTime {
  /// Kernel start time of a live process in microseconds, or nil when it's gone or a zombie.
  /// A pid with a different start time is a different process.
  public static func micros(pid: Int32) -> Int64? {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0,
      info.kp_proc.p_pid == pid, info.kp_proc.p_stat != SZOMB
    else { return nil }
    let started = info.kp_proc.p_un.__p_starttime
    return Int64(started.tv_sec) * 1_000_000 + Int64(started.tv_usec)
  }
}

public struct ClosedLidWatchdogLaunch: Equatable, Sendable {
  public var pid: Int32
  public var marker: URL
  public var generation: UUID

  public init(pid: Int32, marker: URL, generation: UUID) {
    self.pid = pid
    self.marker = marker
    self.generation = generation
  }
}

/// Wraps the power driver for the local (sudo) path: marker before enable, marker removed only
/// after a confirmed revert, a stale marker from a dead app reverted on first use, and one
/// watchdog launch per session generation.
public actor ClosedLidSessionGuard: ClosedLidPowerControlling {
  public enum Recovery: Equatable, Sendable {
    case notChecked
    case clean
    /// A dead app's marker was found and sleep was restored.
    case reverted
    /// Sleep is disabled with no marker of ours. Left alone.
    case foreignSleepDisabled
    /// The marker's app is still running (another Dilated on this state directory).
    case activeElsewhere
    /// A stale marker is still there because the revert failed. Retried on every power call.
    case failed(String)
  }

  /// How often the active session rewrites the heartbeat file the watchdog watches.
  public static let defaultHeartbeatInterval: TimeInterval = 10
  /// The Mac App Store build's cadence for the script's `beat`; its repair agent waits 120s.
  public static let scriptHeartbeatInterval: TimeInterval = 20

  private let power: any ClosedLidPowerControlling
  private let store: ClosedLidMarkerStore
  private let startMicros: @Sendable (Int32) -> Int64?
  private let pid: Int32
  private let now: @Sendable () -> Date
  private let launchWatchdog: @Sendable (ClosedLidWatchdogLaunch) throws -> Void
  private var session: ClosedLidSessionMarker?
  private var settled = false
  private let heartbeatInterval: TimeInterval
  private let scriptBeat: (@Sendable () -> Void)?
  private var beatCount: UInt64 = 0
  private var lastBeat: Date?
  private var recoveryError: (any Error)?
  public private(set) var recovery = Recovery.notChecked

  public init(
    power: any ClosedLidPowerControlling, store: ClosedLidMarkerStore,
    pid: Int32 = getpid(),
    startMicros: @escaping @Sendable (Int32) -> Int64? = { ProcessStartTime.micros(pid: $0) },
    now: @escaping @Sendable () -> Date = { Date() },
    launchWatchdog: @escaping @Sendable (ClosedLidWatchdogLaunch) throws -> Void = { _ in },
    heartbeatInterval: TimeInterval = ClosedLidSessionGuard.defaultHeartbeatInterval,
    scriptBeat: (@Sendable () -> Void)? = nil
  ) {
    self.heartbeatInterval = heartbeatInterval
    self.scriptBeat = scriptBeat
    self.power = power
    self.store = store
    self.pid = pid
    self.startMicros = startMicros
    self.now = now
    self.launchWatchdog = launchWatchdog
  }

  /// Rewrites the heartbeat while a session is active, at most once per interval. Called from the
  /// service's own tick, so it runs off the main actor. A no-op with no session.
  public func beat() {
    guard let session else { return }
    let current = now()
    // A clock that went backwards still beats: only a recent write suppresses one.
    if let lastBeat, current >= lastBeat, current.timeIntervalSince(lastBeat) < heartbeatInterval {
      return
    }
    writeBeat(session, at: current)
  }

  private func writeBeat(_ session: ClosedLidSessionMarker, at date: Date) {
    beatCount += 1
    lastBeat = date
    store.writeHeartbeat(generation: session.generation, count: beatCount, at: date)
    scriptBeat?()
  }

  public func readback() async -> ClosedLidReadback { await power.readback() }
  public func sleep() async throws { try await power.sleep() }

  /// A live session, including one whose enable is still in flight, or any marker on disk.
  public func ownsSleep() async -> Bool { session != nil || store.exists }

  /// True while the last disable found sleep disabled with no session or marker of ours.
  public func foreignSleepDisabled() async -> Bool {
    recovery == .foreignSleepDisabled && session == nil
  }

  public func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    await recoverIfNeeded()
    if let recoveryError { throw recoveryError }
    return disabled ? try await enable() : try await disable()
  }

  private func enable() async throws -> ClosedLidReadback {
    let lock = try await store.acquireLock()
    defer { lock.release() }
    var created: ClosedLidSessionMarker?
    if let session, store.read()?.generation != session.generation {
      // The watchdog reverted this session while the app was hung. Don't bring it back silently.
      self.session = nil
      lastBeat = nil
      store.clearHeartbeat()
      throw ClosedLidSessionError.revertedWhileUnresponsive
    }
    if session == nil {
      // A zero start time would make the watchdog think the live app is already gone.
      guard let start = startMicros(pid), start > 0 else {
        throw ClosedLidSessionError.startTimeUnreadable
      }
      let marker = ClosedLidSessionMarker(
        pid: pid, processStartMicros: start, generation: UUID(), enabledAt: now())
      try store.write(marker)
      session = marker
      created = marker
      beatCount = 0
      writeBeat(marker, at: now())
      do {
        try launchWatchdog(
          ClosedLidWatchdogLaunch(pid: pid, marker: store.file, generation: marker.generation))
      } catch {
        store.clear(generation: marker.generation)
        store.clearHeartbeat()
        session = nil
        throw error
      }
    }
    do {
      return try await power.setSleepDisabled(true)
    } catch {
      // The command may have applied before readback failed or sudo was killed, so this attempt
      // still owns whatever it produced. Revert while the marker and lock are held, and drop the
      // session only once sleep is known to be allowed. Otherwise keep it: `disable()` then takes
      // the owned path, the watchdog keeps ownership and a relaunch reverts it.
      if let created, await restoreAfterFailedEnable() {
        store.clear(generation: created.generation)
        store.clearHeartbeat()
        session = nil
      }
      throw error
    }
  }

  /// True when sleep is allowed after a failed enable: the revert confirmed it, or it failed but
  /// readback confirms sleep is allowed, so the enable never took effect.
  private func restoreAfterFailedEnable() async -> Bool {
    if let observed = try? await power.setSleepDisabled(false), observed.confirmedDisabled {
      return true
    }
    return await power.readback().confirmedDisabled
  }

  private func disable() async throws -> ClosedLidReadback {
    let lock = try await store.acquireLock()
    defer { lock.release() }
    if session == nil {
      if recovery == .activeElsewhere { return await power.readback() }
      if !store.exists {
        let observed = await power.readback()
        if observed.effectiveDisabled == true || observed.storedDisabled == true {
          recovery = .foreignSleepDisabled
        } else if recovery == .foreignSleepDisabled {
          recovery = .clean
        }
        // Nothing of ours to restore, so never run the power command.
        return observed
      }
    }
    let observed = try await power.setSleepDisabled(false)
    if observed.confirmedDisabled {
      if let session {
        store.clear(generation: session.generation)
        store.clearHeartbeat()
        self.session = nil
      } else {
        store.clearUnreadable()
      }
    }
    return observed
  }

  /// Called after the password-backed restore. Clears a failed revert once macOS confirms sleep
  /// is back on; returns false (and changes nothing) when it isn't.
  public func acknowledgeManualRestore() async -> Bool {
    guard await power.readback().confirmedDisabled else { return false }
    if let lock = try? await store.acquireLock() {
      if let marker = store.read() {
        store.clear(generation: marker.generation)
      } else {
        store.clearUnreadable()
      }
      lock.release()
    }
    session = nil
    store.clearHeartbeat()
    recoveryError = nil
    recovery = .reverted
    settled = true
    return true
  }

  #if !MAS_CHANNEL
    public static func recoverAtLogin(
      power: any ClosedLidPowerControlling, store: ClosedLidMarkerStore,
      startMicros: @escaping @Sendable (Int32) -> Int64? = { ProcessStartTime.micros(pid: $0) }
    ) async -> Recovery {
      let guardSession = ClosedLidSessionGuard(power: power, store: store, startMicros: startMicros)
      await guardSession.recoverIfNeeded()
      return await guardSession.recovery
    }
  #endif

  private func recoverIfNeeded() async {
    guard !settled, session == nil else { return }
    recoveryError = nil
    guard store.exists else {
      recovery = .clean
      settled = true
      return
    }
    // nil is a marker that can't be read. It's still a session to revert.
    let marker = store.read()
    if let marker, startMicros(marker.pid) == marker.processStartMicros {
      recovery = .activeElsewhere
      return
    }
    do {
      let lock = try await store.acquireLock()
      defer { lock.release() }
      // The marker may have been replaced or cleared while waiting for the lock.
      guard store.exists, store.read()?.generation == marker?.generation else { return }
      let observed = try await power.setSleepDisabled(false)
      guard observed.confirmedDisabled else { throw ClosedLidPowerError.readbackMismatch }
      if let marker {
        store.clear(generation: marker.generation)
      } else {
        store.clearUnreadable()
      }
      store.clearHeartbeat()
      recovery = .reverted
      settled = true
    } catch {
      recovery = .failed(error.localizedDescription)
      recoveryError = error
    }
  }
}
