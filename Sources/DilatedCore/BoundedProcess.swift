import Darwin
import Foundation

struct ProcessOutcome: Sendable {
  let status: Int32
  let timedOut: Bool
  let processID: Int32
}

/// Records a child's exit from its termination handler so a SIGKILL can check it right before it
/// goes out, under the same lock the handler takes. That narrows the window in which the pid could
/// have been reused but doesn't close it: Foundation reaps the child before it calls the handler,
/// so an exit in between is still seen only after the reap.
final class ChildExit: @unchecked Sendable {
  private let lock = NSLock()
  private var exited = false

  func markExited() { lock.withLock { exited = true } }

  func killIfRunning(_ process: Process) {
    lock.withLock {
      if !exited, process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }
  }
}

enum BoundedProcess {
  /// The child is supervised from a GCD thread, so a starved cooperative pool can't delay its
  /// deadline or kill. Cancelling the caller doesn't stop it: the child runs to its exit or deadline
  /// and then this throws `CancellationError`. `timedOut` is true only when the child was still
  /// running at the deadline and had to be signalled. One that exited first keeps its status, since
  /// when it exited isn't known and the command's result is real.
  static func run(
    executable: URL, arguments: [String], timeout: TimeInterval, standardError: FileHandle? = nil,
    environment: [String: String]? = nil, onWait: (@Sendable () -> Void)? = nil
  ) async throws -> ProcessOutcome {
    guard timeout.isFinite, timeout > 0, timeout <= 3 else {
      throw ClosedLidPowerError.invalidDeadline
    }
    let result = try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<ProcessOutcome, any Error>) in
      DispatchQueue.global(qos: .userInitiated).async {
        continuation.resume(
          with: Result {
            try execute(
              executable: executable, arguments: arguments, timeout: timeout,
              standardError: standardError, environment: environment, onWait: onWait)
          })
      }
    }
    try Task.checkCancellation()
    return result
  }

  private static func execute(
    executable: URL, arguments: [String], timeout: TimeInterval, standardError: FileHandle?,
    environment: [String: String]?, onWait: (@Sendable () -> Void)?
  ) throws -> ProcessOutcome {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    if let environment { process.environment = environment }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = standardError ?? FileHandle.nullDevice
    let childExit = ChildExit()
    let control = SupervisedProcess.Control()
    process.terminationHandler = { _ in
      childExit.markExited()
      control.wake()
    }
    try process.run()
    let id = process.processIdentifier
    defer { childExit.killIfRunning(process) }
    let timedOut = SupervisedProcess.supervise(
      process, childExit: childExit, control: control, timeout: timeout, onWait: onWait)
    guard !process.isRunning else { throw ClosedLidPowerError.childDidNotExit }
    return ProcessOutcome(status: process.terminationStatus, timedOut: timedOut, processID: id)
  }
}

public struct SupervisedProcessResult: Sendable {
  /// -1 when the child still hadn't been reaped after the kill.
  public var status: Int32
  public var output: Data
  public var timedOut: Bool
}

/// Runs a child to completion under a hard deadline, capturing its output without ever waiting on
/// it forever. At the deadline, or when the calling task is cancelled, the child gets SIGTERM, then
/// SIGKILL after `terminationGrace`, and the final wait for its exit is bounded. Output is read on
/// a separate queue and a descendant that keeps the pipe's write end open past the child's exit
/// can't stall the return: draining stops after `drainGrace` and keeps what arrived.
public enum SupervisedProcess {
  public enum Capture: Sendable {
    /// Standard output and standard error both go nowhere.
    case discard
    /// Standard output and standard error share one pipe.
    case combined
    /// Standard error is captured and standard output goes nowhere.
    case standardError
  }

  static let terminationGrace: Duration = .milliseconds(150)
  static let reapGrace: Duration = .seconds(1)
  static let drainGrace: Duration = .milliseconds(200)
  /// The most the final nonblocking read after a stop will keep, counting what was already read.
  static let finalDrainLimit = 1 << 20
  /// The longest the supervising thread sleeps without looking again. An exit or a cancel wakes it
  /// at once. The wait's clock stops while the Mac sleeps and the deadlines' clock doesn't, so this
  /// also bounds how late a deadline that passed during sleep is noticed.
  static let longestWait: Duration = .milliseconds(250)

  /// Returns nil when nothing was launched: the task was already cancelled, or the executable
  /// couldn't start.
  public static func run(
    executable: URL, arguments: [String], environment: [String: String], capture: Capture,
    timeout: TimeInterval
  ) async -> SupervisedProcessResult? {
    await run(
      executable: executable, arguments: arguments, environment: environment, capture: capture,
      timeout: timeout, readerGate: nil)
  }

  /// `readerGate` runs on the reader's queue before its first read and is handed a way to ask
  /// whether the drain has been told to stop. Tests use it to hold the reader back so output the
  /// child wrote before exiting is still sitting in the pipe when the stop arrives.
  static func run(
    executable: URL, arguments: [String], environment: [String: String], capture: Capture,
    timeout: TimeInterval, readerGate: (@Sendable (_ stopRequested: () -> Bool) -> Void)?,
    onWait: (@Sendable () -> Void)? = nil
  ) async -> SupervisedProcessResult? {
    let control = Control()
    return await withTaskCancellationHandler {
      await withCheckedContinuation {
        (continuation: CheckedContinuation<SupervisedProcessResult?, Never>) in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(
            returning: execute(
              executable: executable, arguments: arguments, environment: environment,
              capture: capture, timeout: timeout, control: control, readerGate: readerGate,
              onWait: onWait))
        }
      }
    } onCancel: {
      control.cancel()
    }
  }

  private static func execute(
    executable: URL, arguments: [String], environment: [String: String], capture: Capture,
    timeout: TimeInterval, control: Control,
    readerGate: (@Sendable (_ stopRequested: () -> Bool) -> Void)?,
    onWait: (@Sendable () -> Void)?
  ) -> SupervisedProcessResult? {
    let process = Process()
    process.executableURL = executable
    process.arguments = arguments
    process.environment = environment
    process.standardInput = FileHandle.nullDevice
    let pipe = capture == .discard ? nil : Pipe()
    process.standardOutput = capture == .combined ? pipe : FileHandle.nullDevice
    process.standardError = pipe ?? FileHandle.nullDevice
    let childExit = ChildExit()
    process.terminationHandler = { _ in
      childExit.markExited()
      control.wake()
    }
    guard control.launch(process) else {
      try? pipe?.fileHandleForReading.close()
      try? pipe?.fileHandleForWriting.close()
      return nil
    }
    let drain = pipe.map {
      PipeDrain(fileDescriptor: $0.fileHandleForReading.fileDescriptor, readerGate: readerGate)
    }
    drain?.start()
    let timedOut = supervise(
      process, childExit: childExit, control: control, timeout: timeout, onWait: onWait)
    let exited = !process.isRunning
    var output = Data()
    if let drain {
      output = drain.finish(grace: drainGrace)
      try? pipe?.fileHandleForReading.close()
    }
    return SupervisedProcessResult(
      status: exited ? process.terminationStatus : -1, output: output,
      timedOut: timedOut || !exited)
  }

  /// Waits on a launched child until it exits or the wait after SIGKILL runs out, sending the
  /// signals at the deadline or on cancellation. Returns true when the deadline is what stopped it.
  fileprivate static func supervise(
    _ process: Process, childExit: ChildExit, control: Control, timeout: TimeInterval,
    onWait: (@Sendable () -> Void)?
  ) -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(max(timeout, 0)))
    var timedOut = false
    var terminatedAt: ContinuousClock.Instant?
    var killedAt: ContinuousClock.Instant?
    while process.isRunning {
      let now = clock.now
      if let killedAt {
        if now >= killedAt.advanced(by: reapGrace) { break }
      } else if let terminatedAt {
        if now >= terminatedAt.advanced(by: terminationGrace) {
          childExit.killIfRunning(process)
          killedAt = now
        }
      } else if control.isCancelled || now >= deadline {
        timedOut = !control.isCancelled
        process.terminate()
        terminatedAt = now
      }
      let next =
        killedAt?.advanced(by: reapGrace) ?? terminatedAt?.advanced(by: terminationGrace)
        ?? deadline
      onWait?()
      control.wait(min(clock.now.duration(to: next), longestWait))
    }
    return timedOut
  }

  /// Checks for cancellation and starts the child under one lock, so `cancel()` either stops the
  /// launch or is seen by the supervising loop once the child is running.
  fileprivate final class Control: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private let woken = DispatchSemaphore(value: 0)

    var isCancelled: Bool { lock.withLock { cancelled } }

    func launch(_ process: Process) -> Bool {
      lock.withLock {
        if cancelled { return false }
        do { try process.run() } catch { return false }
        return true
      }
    }

    func cancel() {
      lock.withLock { cancelled = true }
      wake()
    }

    /// A signal sent before the wait starts is kept, so none is lost.
    func wake() { woken.signal() }

    func wait(_ limit: Duration) {
      let parts = limit.components
      let seconds = Double(parts.seconds) + Double(parts.attoseconds) / 1e18
      _ = woken.wait(timeout: .now() + max(seconds, 0))
    }
  }

  /// Reads a pipe on its own queue with a nonblocking descriptor, so it can be told to stop even
  /// while a descendant holds the write end open. The descriptor stays owned by the pipe.
  private final class PipeDrain: @unchecked Sendable {
    private let fileDescriptor: Int32
    private let readerGate: (@Sendable (_ stopRequested: () -> Bool) -> Void)?
    private let lock = NSLock()
    private var collected = Data()
    private var stopRequested = false
    private let finished = DispatchSemaphore(value: 0)

    init(
      fileDescriptor: Int32, readerGate: (@Sendable (_ stopRequested: () -> Bool) -> Void)? = nil
    ) {
      self.fileDescriptor = fileDescriptor
      self.readerGate = readerGate
    }

    func start() {
      let flags = fcntl(fileDescriptor, F_GETFL)
      if flags >= 0 { _ = fcntl(fileDescriptor, F_SETFL, flags | O_NONBLOCK) }
      DispatchQueue.global(qos: .userInitiated).async { self.loop() }
    }

    /// Waits up to `grace` for end of file, then stops the reader. Returns what arrived.
    func finish(grace: Duration) -> Data {
      let seconds = Double(grace.components.seconds) + Double(grace.components.attoseconds) / 1e18
      if finished.wait(timeout: .now() + seconds) == .timedOut {
        lock.withLock { stopRequested = true }
        finished.wait()
      }
      return lock.withLock { collected }
    }

    private func loop() {
      defer { finished.signal() }
      readerGate?({ self.lock.withLock { self.stopRequested } })
      var buffer = [UInt8](repeating: 0, count: 4096)
      while !lock.withLock({ stopRequested }) {
        var descriptor = pollfd(fd: fileDescriptor, events: Int16(POLLIN), revents: 0)
        let ready = poll(&descriptor, 1, 25)
        if ready < 0 {
          if errno == EINTR { continue }
          return
        }
        if ready == 0 { continue }
        let count = read(fileDescriptor, &buffer, buffer.count)
        if count > 0 {
          lock.withLock { collected.append(buffer, count: count) }
        } else if count == 0 {
          return
        } else if errno != EINTR && errno != EAGAIN {
          return
        }
      }
      readBuffered(into: &buffer)
    }

    /// Once told to stop, takes whatever the child wrote before it exited and the pipe is still
    /// holding, even when a descendant keeps the write end open so no end of file ever comes. Reads
    /// until the pipe is empty (EAGAIN) or at end of file, never past `finalDrainLimit`.
    private func readBuffered(into buffer: inout [UInt8]) {
      var total = lock.withLock { collected.count }
      while total < SupervisedProcess.finalDrainLimit {
        let count = read(
          fileDescriptor, &buffer, min(buffer.count, SupervisedProcess.finalDrainLimit - total))
        if count > 0 {
          lock.withLock { collected.append(buffer, count: count) }
          total += count
        } else if count < 0 && errno == EINTR {
          continue
        } else {
          return
        }
      }
    }
  }
}
