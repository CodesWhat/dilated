import Darwin
import Dispatch
import Foundation

/// The command `dilated run` wraps. It stays in this process's group, so typed input, Ctrl-C, Ctrl-Z
/// and a closing terminal reach it as they would without `dilated`. Foundation's `Process` gives its
/// child a group of its own, which the terminal treats as a background job.
@MainActor final class RunningCommand {
  private var pid: pid_t = 0
  private var exitStatus: Int32?
  /// Signals that arrived before there was a command to send them to.
  private var early: [Int32] = []
  private var signalSources: [any DispatchSourceSignal] = []
  private var exitSource: (any DispatchSourceProcess)?
  private var pause: Task<Void, any Error>?

  /// Runs `arguments` through `env`, with this process's environment, working directory and three
  /// standard descriptors, and no other descriptor.
  static func start(_ arguments: [String]) async throws -> RunningCommand {
    let command = RunningCommand()
    // An ignored SIGCHLD reaps children by itself, and the command's exit status goes with it.
    Darwin.signal(SIGCHLD, SIG_DFL)
    var previous: [(number: Int32, handler: sig_t?)] = []
    var defaults = sigset_t()
    sigemptyset(&defaults)
    for number in [SIGINT, SIGQUIT, SIGTERM, SIGHUP] {
      let handler = Darwin.signal(number, SIG_IGN)
      previous.append((number, handler))
      // Ignored at launch, by nohup or a shell's `&`: the command ignores it too.
      if unsafeBitCast(handler, to: Int.self) == unsafeBitCast(SIG_IGN, to: Int.self) { continue }
      sigaddset(&defaults, number)
      await command.watch(number)
    }
    do {
      try command.spawn(arguments, defaults: defaults)
    } catch {
      for source in command.signalSources { source.cancel() }
      for (number, handler) in previous { Darwin.signal(number, handler) }
      throw error
    }
    return command
  }

  /// Nil while the command runs or is stopped. Then its own status, or 128 plus the signal that
  /// ended it. The pid isn't signalled again once it has been collected here.
  func reap() -> Int32? {
    if let exitStatus { return exitStatus }
    var status: Int32 = 0
    var result: pid_t
    repeat { result = waitpid(pid, &status, WNOHANG) } while result == -1 && errno == EINTR
    guard result != 0 else { return nil }
    // A failure means there's no child to wait for, so there's no status either.
    exitStatus =
      result != pid ? 1 : status & 0x7f == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f)
    for source in signalSources { source.cancel() }
    exitSource?.cancel()
    return exitStatus
  }

  /// Returns after a second, or as soon as the command exits.
  func wait() async {
    let pause = Task { try await Task.sleep(for: .seconds(1)) }
    self.pause = pause
    _ = await pause.result
  }

  /// Returns once the source is registered, so no signal sent after the command starts is missed.
  private func watch(_ number: Int32) async {
    let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
    source.setEventHandler { [unowned self] in pass(number) }
    signalSources.append(source)
    await withCheckedContinuation { registered in
      source.setRegistrationHandler { registered.resume() }
      source.resume()
    }
  }

  private func pass(_ number: Int32) {
    guard exitStatus == nil else { return }
    guard pid > 0 else { return early.append(number) }
    // The terminal sends Ctrl-C and Ctrl-\ to the whole group, so the command already has them.
    if (number == SIGINT || number == SIGQUIT) && Self.isInTerminalForeground { return }
    kill(pid, number)
  }

  private static var isInTerminalForeground: Bool {
    let terminal = open("/dev/tty", O_RDONLY | O_CLOEXEC)
    guard terminal >= 0 else { return false }
    defer { close(terminal) }
    return tcgetpgrp(terminal) == getpgrp()
  }

  private func spawn(_ arguments: [String], defaults: sigset_t) throws {
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    var defaults = defaults
    var mask = sigset_t()
    sigemptyset(&mask)
    posix_spawnattr_setsigdefault(&attributes, &defaults)
    posix_spawnattr_setsigmask(&attributes, &mask)
    posix_spawnattr_setflags(
      &attributes,
      Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
      // A standard stream closed at launch stays closed. Anything of ours that has since taken its
      // number is close-on-exec.
      let flags = fcntl(descriptor, F_GETFD)
      if flags >= 0 && flags & FD_CLOEXEC == 0 {
        posix_spawn_file_actions_addinherit_np(&actions, descriptor)
      }
    }
    var argv: [UnsafeMutablePointer<CChar>?] =
      (["/usr/bin/env"] + arguments).map { strdup($0) } + [nil]
    defer { for pointer in argv { free(pointer) } }
    var child: pid_t = 0
    let status = posix_spawn(
      &child, "/usr/bin/env", &actions, &attributes, &argv, environ)
    guard status == 0 else { throw NSError(domain: NSPOSIXErrorDomain, code: Int(status)) }
    pid = child
    let source = DispatchSource.makeProcessSource(identifier: child, eventMask: .exit, queue: .main)
    source.setEventHandler { [unowned self] in pause?.cancel() }
    exitSource = source
    source.resume()
    // These came before the command existed, so it can't have had them from the terminal.
    for number in early { kill(child, number) }
  }
}
