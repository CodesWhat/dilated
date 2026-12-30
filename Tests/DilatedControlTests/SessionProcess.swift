import Darwin
import Foundation
import Testing

/// A program started in a session of its own, with or without a controlling terminal, so signals
/// and typed input reach it as they would from a shell. Everything it starts stays in that session,
/// whatever process group it's in, which is how `finish` finds it.
final class SessionProcess {
  let pid: pid_t
  private var terminal: Int32 = -1
  private let outputFile: URL
  private var transcript = Data()
  private var status: Int32?

  /// With a terminal, all three standard streams are on it. Without, input is /dev/null and both
  /// outputs go to `outputFile`.
  init(
    _ arguments: [String], environment: [String: String], terminal useTerminal: Bool,
    outputFile: URL
  ) throws {
    self.outputFile = outputFile
    var arguments = arguments
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    var device: Int32 = -1
    defer { if device >= 0 { close(device) } }
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    if useTerminal {
      var primary: Int32 = -1
      var name = [CChar](repeating: 0, count: Int(PATH_MAX))
      try #require(openpty(&primary, &device, &name, nil, nil) == 0)
      for descriptor in [primary, device] { _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC) }
      _ = fcntl(primary, F_SETFL, O_NONBLOCK)
      terminal = primary
      // A session leader's own open makes a terminal its controlling terminal, and a spawn file
      // action doesn't. So a shell opens it, then becomes the program.
      let path = String(decoding: name.prefix { $0 != 0 }.map(UInt8.init), as: UTF8.self)
      arguments =
        ["/bin/sh", "-c", #"exec 0<>"$1" 1>&0 2>&0; shift; exec "$0" "$@""#, arguments[0], path]
        + arguments.dropFirst()
    } else {
      posix_spawn_file_actions_addopen(&actions, 1, outputFile.path, O_WRONLY | O_CREAT, 0o600)
      posix_spawn_file_actions_adddup2(&actions, 1, 2)
    }
    // A descriptor the program inherits and mustn't hand on.
    posix_spawn_file_actions_addopen(&actions, 9, "/dev/null", O_RDONLY, 0)
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // The test runner may itself have been started with signals ignored.
    var defaults = sigset_t()
    sigfillset(&defaults)
    var mask = sigset_t()
    sigemptyset(&mask)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setsigmask(&attributes, &mask)
    posix_spawnattr_setflags(
      &attributes,
      Int16(
        POSIX_SPAWN_SETSID | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
          | POSIX_SPAWN_CLOEXEC_DEFAULT))
    var argv: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) } + [nil]
    defer { for pointer in argv { free(pointer) } }
    var envp: [UnsafeMutablePointer<CChar>?] =
      environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { for pointer in envp { free(pointer) } }
    var child: pid_t = 0
    try #require(posix_spawn(&child, arguments[0], &actions, &attributes, &argv, &envp) == 0)
    pid = child
  }

  /// Everything written so far. A terminal has to be read, or the writer blocks.
  var output: String {
    guard terminal >= 0 else {
      let written = (try? Data(contentsOf: outputFile)) ?? Data()
      return String(decoding: transcript + written, as: UTF8.self)
    }
    var buffer = [UInt8](repeating: 0, count: 4096)
    while case let count = read(terminal, &buffer, buffer.count), count > 0 {
      transcript.append(contentsOf: buffer[0..<count])
    }
    return String(decoding: transcript, as: UTF8.self)
  }

  func type(_ text: String) throws {
    let bytes = Array(text.utf8)
    try #require(write(terminal, bytes, bytes.count) == bytes.count)
  }

  /// Closes the terminal, as closing its window would.
  func hangUp() {
    _ = output
    close(terminal)
    terminal = -1
  }

  func send(_ signal: Int32) throws {
    try #require(status == nil)
    try #require(kill(pid, signal) == 0)
  }

  func waitForOutput(_ text: String, sourceLocation: SourceLocation = #_sourceLocation)
    async throws
  {
    let found = try await eventually { output.contains(text) }
    try #require(found, "no \(text) in: \(output)", sourceLocation: sourceLocation)
  }

  /// The exit status, or 128 plus the signal that killed it.
  func exitStatus(
    within limit: Duration = .seconds(30), sourceLocation: SourceLocation = #_sourceLocation
  ) async throws -> Int32 {
    _ = try await eventually(within: limit) {
      _ = output
      return reap()
    }
    return try #require(status, "still running: \(output)", sourceLocation: sourceLocation)
  }

  /// Waits for everything it started to be gone too.
  func waitForEmptySession(sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let empty = try await eventually { members.isEmpty }
    try #require(empty, "left running: \(members)", sourceLocation: sourceLocation)
  }

  func finish() {
    for member in members where member != pid { kill(member, SIGKILL) }
    if status == nil { kill(pid, SIGKILL) }
    if terminal >= 0 {
      close(terminal)
      terminal = -1
    }
    if status == nil {
      var ignored: Int32 = 0
      while waitpid(pid, &ignored, 0) == -1 && errno == EINTR {}
    }
  }

  private var members: [pid_t] {
    var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 128)
    let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.stride))
    return pids.prefix(max(Int(count), 0)).filter { $0 > 0 && getsid($0) == pid }
  }

  private func reap() -> Bool {
    if status != nil { return true }
    var raw: Int32 = 0
    guard waitpid(pid, &raw, WNOHANG) == pid else { return false }
    status = raw & 0x7f == 0 ? (raw >> 8) & 0xff : 128 + (raw & 0x7f)
    return true
  }

  private func eventually(within limit: Duration = .seconds(30), _ condition: () -> Bool)
    async throws -> Bool
  {
    let deadline = ContinuousClock.now.advanced(by: limit)
    while !condition() {
      guard ContinuousClock.now < deadline else { return false }
      try await Task.sleep(for: .milliseconds(10))
    }
    return true
  }
}
