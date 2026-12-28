import Darwin
import DilatedCore
import Foundation
import Synchronization
import Testing

@testable import DilatedControl

struct SocketTests {
  /// `LocalSocketClient.send` blocks in recv. Run it on a GCD thread, not a cooperative-pool thread:
  /// the server's `Task.detached` handler needs a pool thread, and on a small pool blocked clients starve it.
  /// The reply wait is long because a busy pool delays the handler; nil keeps the client's own.
  private func send(
    _ request: ControlRequest, to endpoint: SocketEndpoint, receiveSeconds: Int? = 60
  ) async throws -> ControlResponse {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(
          with: Result {
            try LocalSocketClient.send(request, to: endpoint, receiveSeconds: receiveSeconds)
          })
      }
    }
  }

  @Test func liveSocketRoundTripAndSingleInstanceLock() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let endpoint = SocketEndpoint(stateDirectory: directory)
    let server = try LocalSocketServer(endpoint: endpoint) { request in
      ControlResponse(ok: request.action == .status, message: "Live response")
    }
    defer { server.stop() }
    let response = try await send(ControlRequest(action: .status), to: endpoint)
    #expect(response.ok)
    #expect(response.message == "Live response")
    #expect(throws: (any Error).self) {
      try LocalSocketServer(endpoint: endpoint) { _ in ControlResponse(ok: true) }
    }
    let attributes = try FileManager.default.attributesOfItem(atPath: endpoint.path)
    #expect((attributes[.posixPermissions] as? Int) == 0o600)
  }
  @Test func unreachableSocketReportsFailure() {
    let endpoint = SocketEndpoint(stateDirectory: URL(fileURLWithPath: "/tmp/\(UUID().uuidString)"))
    #expect(throws: AppConnectionUnavailable.self) {
      try LocalSocketClient.send(ControlRequest(action: .status), to: endpoint)
    }
  }
  @Test func aPowerOperationCanFinishBeforeTheControlClientDeadline() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let endpoint = SocketEndpoint(stateDirectory: directory)
    let server = try LocalSocketServer(endpoint: endpoint) { _ in
      try? await Task.sleep(for: .milliseconds(3300))
      return ControlResponse(ok: true)
    }
    defer { server.stop() }
    let response = try await send(
      ControlRequest(action: .stopAll), to: endpoint, receiveSeconds: nil)
    #expect(response.ok)
  }

  private let folders = TestFolders()

  @Test(arguments: [ControlAction.renew, .release, .status])
  func anOversizedRenewOrReleaseReplyKeepsItsAnswer(_ action: ControlAction) async throws {
    let endpoint = SocketEndpoint(stateDirectory: scratch())
    var engine = WakeEngine()
    for _ in 0..<400 {
      try engine.start(source: .manual, label: String(repeating: "x", count: 200))
    }
    var reply = ControlResponse(
      ok: false, snapshot: engine.snapshot, message: "no", code: "holdNotFound", released: true)
    reply.stopped = true
    reply.setAside = true
    let sent = reply
    let server = try LocalSocketServer(endpoint: endpoint) { _ in sent }
    defer { server.stop() }
    let request = ControlRequest(action: action, id: UUID(), duration: 60)
    // A status without its holds would read as nothing held.
    guard action != .status else {
      await #expect(throws: (any Error).self) { try await send(request, to: endpoint) }
      return
    }
    let response = try await send(request, to: endpoint)
    #expect(!response.ok && response.snapshot == nil && response.code == "holdNotFound")
    #expect(response.released == true && response.stopped == true && response.setAside == true)
    #expect(response.message == "no")
  }

  @Test(arguments: [ControlAction.lease, .runner, .start])
  func aCreationReplyTooBigForTheWireStillCarriesTheID(_ action: ControlAction) async throws {
    let endpoint = SocketEndpoint(stateDirectory: scratch())
    let id = UUID()
    var engine = WakeEngine()
    for _ in 0..<400 {
      try engine.start(source: .manual, label: String(repeating: "x", count: 200))
    }
    let snapshot = engine.snapshot
    let server = try LocalSocketServer(endpoint: endpoint) { _ in
      ControlResponse(ok: true, id: id, snapshot: snapshot)
    }
    defer { server.stop() }
    let response = try await send(ControlRequest(action: action, duration: 60), to: endpoint)
    #expect(response.ok && response.id == id && response.snapshot == nil)
  }

  private func scratch() -> URL {
    folders.url()
  }

  @Test func theEndpointLivesUnderThePerUserTemporaryDirectoryAndFitsSockaddr() {
    let endpoint = SocketEndpoint(stateDirectory: scratch())
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    #expect(confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0)
    let base = URL(fileURLWithPath: String(cString: buffer)).standardizedFileURL.path
    #expect(endpoint.path.hasPrefix(base))
    #expect(!endpoint.path.hasPrefix("/tmp/"))
    #expect(endpoint.path.utf8.count + 1 <= SocketEndpoint.maxPathBytes)
  }

  @Test func aLongRuntimeDirectoryFallsBackToAShorterName() {
    let base = URL(
      fileURLWithPath: "/private/var/folders/" + String(repeating: "x", count: 40) + "/T")
    let endpoint = SocketEndpoint(stateDirectory: scratch(), runtimeDirectory: base)
    #expect(endpoint.path.utf8.count + 1 <= SocketEndpoint.maxPathBytes)
    #expect(endpoint.directory.lastPathComponent.count < "com.codeswhat.dilated-".count + 16)
  }

  @Test func aDirectoryWithLoosePermissionsIsRefusedByServerAndClient() throws {
    let state = scratch()
    let runtime = scratch()
    try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: state)
      try? FileManager.default.removeItem(at: runtime)
    }
    let endpoint = SocketEndpoint(stateDirectory: state, runtimeDirectory: runtime)
    try FileManager.default.createDirectory(
      at: endpoint.directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o755])
    chmod(endpoint.directory.path, 0o755)
    #expect(throws: InputError.self) {
      try LocalSocketServer(endpoint: endpoint) { _ in ControlResponse(ok: true) }
    }
    #expect(throws: InputError.self) {
      try LocalSocketClient.send(ControlRequest(action: .status), to: endpoint)
    }
  }

  @Test func aSymlinkedOrForeignDirectoryFailsValidation() throws {
    let root = scratch()
    try FileManager.default.createDirectory(
      at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: root) }
    let real = root.appendingPathComponent("real")
    try FileManager.default.createDirectory(
      at: real, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    chmod(real.path, 0o700)
    try SocketEndpoint.validateDirectory(real)
    let link = root.appendingPathComponent("link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    #expect(throws: InputError.self) { try SocketEndpoint.validateDirectory(link) }
    #expect(throws: InputError.self) {
      try SocketEndpoint.validateDirectory(real, uid: getuid() &+ 1)
    }
    #expect(throws: InputError.self) {
      try SocketEndpoint.validateDirectory(root.appendingPathComponent("missing"))
    }
  }

  @Test func aPeerRunningAsAnotherUserIsRejectedBeforeAnythingIsSent() throws {
    var pair: [Int32] = [0, 0]
    #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    defer { for descriptor in pair { close(descriptor) } }
    try LocalSocketClient.requirePeer(pair[0])
    #expect(throws: InputError.self) {
      try LocalSocketClient.requirePeer(pair[0], uid: getuid() &+ 1)
    }
  }

  @Test func aStaleEndpointFromACrashedAppIsRecovered() async throws {
    let state = scratch()
    let runtime = scratch()
    try FileManager.default.createDirectory(at: runtime, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.removeItem(at: state)
      try? FileManager.default.removeItem(at: runtime)
    }
    let endpoint = SocketEndpoint(stateDirectory: state, runtimeDirectory: runtime)
    try FileManager.default.createDirectory(
      at: endpoint.directory, withIntermediateDirectories: false,
      attributes: [.posixPermissions: 0o700])
    chmod(endpoint.directory.path, 0o700)
    FileManager.default.createFile(atPath: endpoint.path, contents: Data("stale".utf8))
    #expect(throws: AppConnectionUnavailable.self) {
      try LocalSocketClient.send(ControlRequest(action: .status), to: endpoint)
    }
    let server = try LocalSocketServer(endpoint: endpoint) { _ in
      ControlResponse(ok: true, message: "recovered")
    }
    defer { server.stop() }
    let response = try await send(ControlRequest(action: .status), to: endpoint)
    #expect(response.message == "recovered")
  }

  @Test func aFailedStartReleasesTheLockForTheNextOne() async throws {
    let state = scratch()
    let runtime = scratch()
    defer {
      try? FileManager.default.removeItem(at: state)
      try? FileManager.default.removeItem(at: runtime)
    }
    let endpoint = SocketEndpoint(stateDirectory: state, runtimeDirectory: runtime)
    // A folder where the socket goes can't be unlinked, so the bind fails with the lock already held.
    try FileManager.default.createDirectory(
      atPath: endpoint.path, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    chmod(endpoint.directory.path, 0o700)
    let failure = #expect(throws: NSError.self) {
      try LocalSocketServer(endpoint: endpoint) { _ in ControlResponse(ok: true) }
    }
    #expect(failure?.domain == NSPOSIXErrorDomain)
    #expect(failure?.code == Int(EADDRINUSE))
    try FileManager.default.removeItem(atPath: endpoint.path)
    let server = try LocalSocketServer(endpoint: endpoint) { _ in ControlResponse(ok: true) }
    defer { server.stop() }
    let response = try await send(ControlRequest(action: .status), to: endpoint)
    #expect(response.ok)
  }

  @Test func stoppingTheServerRemovesItsEndpointAndAllowsARestart() async throws {
    let state = scratch()
    defer { try? FileManager.default.removeItem(at: state) }
    let endpoint = SocketEndpoint(stateDirectory: state)
    let first = try LocalSocketServer(endpoint: endpoint) { _ in ControlResponse(ok: true) }
    first.stop()
    #expect(!FileManager.default.fileExists(atPath: endpoint.path))
    let second = try LocalSocketServer(endpoint: endpoint) { _ in ControlResponse(ok: true) }
    defer { second.stop() }
    let response = try await send(ControlRequest(action: .status), to: endpoint)
    #expect(response.ok)
  }

  /// Descriptors this process has open on `file`, matched by resolved path.
  private func descriptors(openOn file: URL) throws -> [Int32] {
    var resolved = [CChar](repeating: 0, count: Int(PATH_MAX))
    try #require(realpath(file.path, &resolved) != nil)
    let target = String(cString: resolved)
    return (0..<getdtablesize()).filter { descriptor in
      var path = [CChar](repeating: 0, count: Int(PATH_MAX))
      return fcntl(descriptor, F_GETPATH, &path) == 0 && String(cString: path) == target
    }
  }

  @Test func stoppingReleasesTheLockWhileALaunchingChildStillHoldsACopy() throws {
    let state = scratch()
    defer { try? FileManager.default.removeItem(at: state) }
    let endpoint = SocketEndpoint(stateDirectory: state)
    let first = try LocalSocketServer(endpoint: endpoint) { _ in ControlResponse(ok: true) }
    defer { first.stop() }
    let held = try descriptors(openOn: state.appendingPathComponent("app.lock"))
    try #require(held.count == 1)
    let inherited = dup(held[0])
    try #require(inherited >= 0)
    defer { close(inherited) }
    first.stop()
    #expect(throws: Never.self) {
      try LocalSocketServer(endpoint: endpoint) { _ in ControlResponse(ok: true) }.stop()
    }
  }

  /// Sends raw bytes over a fresh connection and reads the reply until EOF, bounded by a 3 s timeout.
  /// `toleratesSendFailure` is for payloads the server rejects and closes on before the last byte is
  /// written: a failed send then ends the write and the reply it sent first is still read.
  private func rawExchange(
    _ payload: Data, to endpoint: SocketEndpoint, halfClose: Bool = false,
    toleratesSendFailure: Bool = false
  ) async throws -> ControlResponse {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async {
        continuation.resume(
          with: Result {
            let fd = try rawConnection(to: endpoint)
            defer { close(fd) }
            var sent = 0
            try payload.withUnsafeBytes { bytes in
              while sent < payload.count {
                let count = Darwin.send(fd, bytes.baseAddress! + sent, payload.count - sent, 0)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else {
                  if toleratesSendFailure { break }
                  throw InputError("send() failed")
                }
                sent += count
              }
            }
            if halfClose { shutdown(fd, SHUT_WR) }
            return try readReply(fd)
          })
      }
    }
  }

  private func rawConnection(to endpoint: SocketEndpoint) throws -> Int32 {
    let fd = socket(AF_UNIX, SOCK_STREAM, 0)
    guard fd >= 0 else { throw InputError("socket() failed") }
    var enabled: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, socklen_t(MemoryLayout<Int32>.size))
    var timeout = timeval(tv_sec: 60, tv_usec: 0)
    setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let path = endpoint.path
    withUnsafeMutableBytes(of: &address.sun_path) { buffer in
      for (index, byte) in path.utf8.enumerated() { buffer[index] = byte }
    }
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        connect(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard connected == 0 else {
      close(fd)
      throw InputError("connect() failed")
    }
    return fd
  }

  private func readReply(_ fd: Int32) throws -> ControlResponse {
    var reply = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
      let count = recv(fd, &buffer, buffer.count, 0)
      if count < 0 && errno == EINTR { continue }
      guard count > 0 else { break }
      reply.append(contentsOf: buffer.prefix(count))
      if reply.last == 10 { break }
    }
    guard !reply.isEmpty else { throw InputError("No reply") }
    return try WireJSON.decode(ControlResponse.self, from: reply)
  }

  /// Blocking socket calls stay off Swift's shared threads: a few on a small Mac would leave none for
  /// the server's reply.
  private func offPool<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try await withCheckedThrowingContinuation { continuation in
      DispatchQueue.global().async { continuation.resume(with: Result(catching: work)) }
    }
  }

  /// What a client does while its request is being handled.
  enum ClientMove: CaseIterable {
    case waits, shutsDownWriting, closes, shutsDownWritingThenCloses
    var shutsDown: Bool { self == .shutsDownWriting || self == .shutsDownWritingThenCloses }
    var leaves: Bool { self == .closes || self == .shutsDownWritingThenCloses }
  }

  @Test(.timeLimit(.minutes(1)), arguments: ClientMove.allCases)
  func theHandlerLearnsOnlyOfAClientThatClosed(move: ClientMove) async throws {
    let state = scratch()
    defer { try? FileManager.default.removeItem(at: state) }
    let endpoint = SocketEndpoint(stateDirectory: state)
    let started = AsyncStream<Void>.makeStream()
    let moved = AsyncStream<Void>.makeStream()
    let answers = AsyncStream<[Bool]>.makeStream()
    let server = try LocalSocketServer(endpoint: endpoint) { _ in
      let before = LocalSocketServer.clientHasLeft()
      started.continuation.yield()
      for await _ in moved.stream { break }
      // Twice: the check must not use anything up.
      answers.continuation.yield(
        [before, LocalSocketServer.clientHasLeft(), LocalSocketServer.clientHasLeft()])
      return ControlResponse(ok: true, message: "answered")
    }
    defer { server.stop() }
    defer { moved.continuation.finish() }

    let fd = try rawConnection(to: endpoint)
    var isOpen = true
    defer { if isOpen { close(fd) } }
    let request = try WireJSON.encode(ControlRequest(action: .status)) + Data([10])
    let sent = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, $0.count, 0) }
    try #require(sent == request.count)
    for await _ in started.stream { break }
    if move.shutsDown { try #require(shutdown(fd, SHUT_WR) == 0) }
    if move.leaves {
      isOpen = false
      try #require(close(fd) == 0)
    }
    moved.continuation.yield()

    var seen: [Bool] = []
    for await answer in answers.stream {
      seen = answer
      break
    }
    #expect(seen == [false, move.leaves, move.leaves])
    if !move.leaves {
      let reply = try await offPool { try readReply(fd) }
      #expect(reply.message == "answered")
    }
    #expect(!LocalSocketServer.clientHasLeft())
  }

  /// A client that gave up never learns the new hold's ID, so nothing else could release it. `start`
  /// is left alone: a person may send it and not wait.
  @Test(
    .timeLimit(.minutes(1)), arguments: [ControlAction.lease, .runner, .start], [false, true])
  func aNewHoldIsReleasedOnlyWhenItsClientHasGone(action: ControlAction, leaves: Bool)
    async throws
  {
    let endpoint = SocketEndpoint(stateDirectory: scratch())
    let id = UUID()
    let requests = Mutex<[ControlRequest]>([])
    let started = AsyncStream<Void>.makeStream()
    let moved = AsyncStream<Void>.makeStream()
    let server = try LocalSocketServer(endpoint: endpoint) { request in
      requests.withLock { $0.append(request) }
      guard request.action == action else { return ControlResponse(ok: true) }
      started.continuation.yield()
      for await _ in moved.stream { break }
      return ControlResponse(ok: true, id: id)
    }
    defer { server.stop() }
    defer { moved.continuation.finish() }

    let fd = try rawConnection(to: endpoint)
    var isOpen = true
    defer { if isOpen { close(fd) } }
    let request = try WireJSON.encode(ControlRequest(action: action)) + Data([10])
    let sent = request.withUnsafeBytes { Darwin.send(fd, $0.baseAddress!, $0.count, 0) }
    try #require(sent == request.count)
    for await _ in started.stream { break }
    if leaves {
      isOpen = false
      try #require(close(fd) == 0)
    }
    moved.continuation.yield()

    let released = leaves && action != .start
    if leaves {
      for _ in 0..<(released ? 500 : 20) {
        if released && requests.withLock({ $0.count }) > 1 { break }
        try await Task.sleep(for: .milliseconds(10))
      }
    } else {
      let reply = try await offPool { try readReply(fd) }
      #expect(reply.id == id)
      // The server closes only when it's done with the request, so nothing can follow this.
      let extra = try await offPool {
        var byte: UInt8 = 0
        return recv(fd, &byte, 1, 0)
      }
      #expect(extra == 0)
    }
    let seen = requests.withLock { $0 }
    #expect(seen.map(\.action) == (released ? [action, .release] : [action]))
    if released { #expect(seen.last?.id == id) }
  }

  /// Reading the reply and hanging up at once is what every command does.
  @Test(.timeLimit(.minutes(1)))
  func aClientThatClosesAfterReadingTheReplyKeepsItsHold() async throws {
    let endpoint = SocketEndpoint(stateDirectory: scratch())
    let requests = Mutex<[ControlAction]>([])
    let server = try LocalSocketServer(endpoint: endpoint) { request in
      requests.withLock { $0.append(request.action) }
      return ControlResponse(ok: true, id: UUID())
    }
    defer { server.stop() }
    for _ in 0..<20 {
      #expect(try await send(ControlRequest(action: .lease), to: endpoint).ok)
    }
    try await Task.sleep(for: .milliseconds(200))
    #expect(requests.withLock { $0 } == Array(repeating: .lease, count: 20))
  }

  private func paddedStatusRequest(totalLineBytes: Int) throws -> Data {
    var line = try WireJSON.encode(ControlRequest(action: .status))
    #expect(line.count <= totalLineBytes)
    line.append(Data(repeating: 0x20, count: totalLineBytes - line.count))
    return line + Data([10])
  }

  @Test func malformedControlFramesAreRejected() async throws {
    let state = scratch()
    defer { try? FileManager.default.removeItem(at: state) }
    let endpoint = SocketEndpoint(stateDirectory: state)
    let calls = Mutex(0)
    let server = try LocalSocketServer(endpoint: endpoint) { _ in
      calls.withLock { $0 += 1 }
      return ControlResponse(ok: true, message: "handled")
    }
    defer { server.stop() }

    let status = try WireJSON.encode(ControlRequest(action: .status))
    // The server answers an oversized line as soon as it passes the limit and closes, so the tail of
    // the payload can hit a closed socket. The reply sent before the close is still there to read.
    let rejected: [(String, Data, Bool, Bool)] = [
      ("not json", Data("this is not json\n".utf8), false, false),
      ("empty object", Data("{}\n".utf8), false, false),
      ("oversized line", try paddedStatusRequest(totalLineBytes: 65537), false, true),
      ("no newline then EOF", status, true, false),
    ]
    for (name, payload, halfClose, toleratesSendFailure) in rejected {
      let response = try await rawExchange(
        payload, to: endpoint, halfClose: halfClose, toleratesSendFailure: toleratesSendFailure)
      #expect(!response.ok, "\(name)")
      #expect(response.code == "invalidRequest", "\(name)")
    }
    #expect(calls.withLock { $0 } == 0)

    let atLimit = try await rawExchange(
      try paddedStatusRequest(totalLineBytes: 65536), to: endpoint)
    #expect(atLimit.ok)
    #expect(atLimit.message == "handled")
    #expect(calls.withLock { $0 } == 1)
  }
}
