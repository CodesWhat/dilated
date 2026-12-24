import Darwin
import Foundation

public enum DriveAliveMode: String, Codable, CaseIterable, Sendable {
  case inherit, awakeOnly, always
  var label: String {
    switch self {
    case .inherit: String(localized: "Use default")
    case .awakeOnly: String(localized: "While keeping awake")
    case .always: String(localized: "Always while open")
    }
  }
}

public struct DriveAliveVolume: Codable, Equatable, Identifiable, Sendable {
  public let id: String
  public let name: String
  public let path: String
  public var mode = DriveAliveMode.inherit
  /// Read-write security-scoped bookmark of the volume root. Only the Mac App Store build sets it.
  public var grant: Data?
  init(
    id: String, name: String, path: String, mode: DriveAliveMode = .inherit, grant: Data? = nil
  ) {
    self.id = id
    self.name = name
    self.path = path
    self.mode = mode
    self.grant = grant
  }
  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decode(String.self, forKey: .id)
    name = try values.decode(String.self, forKey: .name)
    path = try values.decode(String.self, forKey: .path)
    grant = try values.decodeIfPresent(Data.self, forKey: .grant)
    if values.contains(.mode) {
      mode =
        (try? values.decode(String.self, forKey: .mode))
        .flatMap(DriveAliveMode.init(rawValue:)) ?? .awakeOnly
    }
  }
  func eligible(awake: Bool, defaultOnlyWhileAwake: Bool) -> Bool {
    awake || mode == .always || (mode == .inherit && !defaultOnlyWhileAwake)
  }
  var isValid: Bool {
    !id.isEmpty && id.utf8.count <= 4096 && !name.isEmpty && name.count <= 255
      && path.hasPrefix("/") && !path.utf8.contains(0) && path.utf8.count <= 4096
      && (grant?.count ?? 0) <= 65536
  }
  /// The sandbox only lets Dilated write to a volume the user granted.
  func needsGrant(sandboxed: Bool = DownloadTargetRecord.isSandboxed) -> Bool {
    sandboxed && grant == nil
  }
}

public struct DriveAliveSettings: Codable, Equatable, Sendable {
  public var enabled = false
  public var intervalSeconds = 60
  public var onlyWhileAwake = true
  public var volumes: [DriveAliveVolume] = []
  public init() {}
  public init(from decoder: any Decoder) throws {
    self.init()
    let values = try decoder.container(keyedBy: CodingKeys.self)
    enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? enabled
    intervalSeconds =
      try values.decodeIfPresent(Int.self, forKey: .intervalSeconds) ?? intervalSeconds
    onlyWhileAwake =
      try values.decodeIfPresent(Bool.self, forKey: .onlyWhileAwake) ?? onlyWhileAwake
    volumes = try values.decodeIfPresent([DriveAliveVolume].self, forKey: .volumes) ?? volumes
  }

  func eligibleVolumes(awake: Bool, paused: Bool) -> [DriveAliveVolume] {
    guard enabled, !paused, validationMessage == nil else { return [] }
    return volumes.filter { $0.eligible(awake: awake, defaultOnlyWhileAwake: onlyWhileAwake) }
  }

  var validationMessage: String? {
    guard (30...3600).contains(intervalSeconds) else {
      return String(localized: "Choose a Keep Drives Awake interval from 30 seconds to 1 hour.")
    }
    guard volumes.count <= 20, volumes.allSatisfy(\.isValid),
      Set(volumes.map(\.id)).count == volumes.count
    else { return String(localized: "Choose up to 20 distinct mounted volumes.") }
    return nil
  }
}

struct DriveAliveError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
  static let grantRequired = DriveAliveError(
    String(localized: "Grant access to this volume to allow writes. Choose its root folder."))
}

/// Per-volume write grants for the sandboxed build. The bookmark is read-write and scoped to the
/// volume root, and it's resolved each time the volume is written to, so a remount just works.
struct DriveAliveGrants: Sendable {
  var bookmarks = SecurityScopedBookmarks.liveReadWrite

  /// Builds the saved volume from the root folder the user picked. It must be this drive's root.
  func grant(for drive: MountedDrive, chosen url: URL, mode: DriveAliveMode = .inherit) throws
    -> DriveAliveVolume
  {
    guard url.resolvingSymlinksInPath().path == drive.volume.path else {
      throw DriveAliveError(String(localized: "Choose the root folder of \(drive.volume.name)."))
    }
    var volume = drive.volume
    volume.mode = mode
    volume.grant = try bookmarks.create(from: url)
    return volume
  }

  /// Opens scoped access to the granted root. A bookmark that resolves to somewhere else is refused.
  func open(_ selected: DriveAliveVolume, current: MountedDrive) throws -> (
    access: BookmarkAccess, refreshed: Data?
  ) {
    guard let grant = selected.grant else { throw DriveAliveError.grantRequired }
    let opened: (resolution: BookmarkResolution, access: BookmarkAccess)
    do { opened = try bookmarks.access(grant) } catch let error as BookmarkError {
      switch error {
      case .missingTarget:
        throw DriveAliveError(String(localized: "This volume isn't mounted. Choose it again."))
      case .accessDenied: throw DriveAliveError.grantRequired
      }
    }
    guard opened.resolution.url.resolvingSymlinksInPath().path == current.volume.path else {
      opened.access.stop()
      throw DriveAliveError.grantRequired
    }
    return (opened.access, opened.resolution.refreshed)
  }
}

struct MountedDrive: Sendable {
  let volume: DriveAliveVolume
  let readOnly: Bool
  let device0: Int32
  let device1: Int32
}

enum NativeDriveAlive {
  static func mounted() throws -> [MountedDrive] {
    let keys: Set<URLResourceKey> = [.volumeUUIDStringKey, .volumeNameKey, .volumeIsReadOnlyKey]
    guard
      let urls = FileManager.default.mountedVolumeURLs(
        includingResourceValuesForKeys: Array(keys), options: [])
    else { throw DriveAliveError(String(localized: "Couldn't read mounted volumes.")) }
    let count = getfsstat(nil, 0, MNT_NOWAIT)
    guard count > 0, count <= 4096 else {
      throw DriveAliveError(String(localized: "Couldn't read the mounted filesystem table."))
    }
    var table: [statfs] = Array(repeating: statfs(), count: Int(count) + 8)
    let capacity = Int32(table.count * MemoryLayout<statfs>.stride)
    let written = getfsstat(&table, capacity, MNT_NOWAIT)
    guard written >= 0 else { throw DriveAliveWriter.systemError() }
    var mounts: [String: statfs] = [:]
    for info in table.prefix(Int(written)) {
      let path = withUnsafeBytes(of: info.f_mntonname) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      mounts[path] = info
    }
    return urls.compactMap { url -> MountedDrive? in
      guard let values = try? url.resourceValues(forKeys: keys) else { return nil }
      guard let info = mounts[url.resolvingSymlinksInPath().path] else { return nil }
      let source = withUnsafeBytes(of: info.f_mntfromname) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      let type = withUnsafeBytes(of: info.f_fstypename) {
        String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
      }
      let identity =
        values.volumeUUIDString.map { "uuid:" + $0 }
        ?? "mount:" + type + ":" + source
      let volume = DriveAliveVolume(
        id: identity, name: values.volumeName ?? url.lastPathComponent,
        path: url.resolvingSymlinksInPath().path)
      guard volume.isValid else { return nil }
      return MountedDrive(
        volume: volume,
        readOnly: values.volumeIsReadOnly == true || info.f_flags & UInt32(MNT_RDONLY) != 0,
        device0: info.f_fsid.val.0, device1: info.f_fsid.val.1)
    }.sorted { $0.volume.name.localizedStandardCompare($1.volume.name) == .orderedAscending }
  }

  static func pulse(
    _ selected: DriveAliveVolume, sandboxed: Bool = DownloadTargetRecord.isSandboxed,
    grants: DriveAliveGrants = DriveAliveGrants(),
    refreshed: @escaping @Sendable (Data) -> Void = { _ in }
  ) async throws {
    let task = Task.detached(priority: .utility) {
      try Task.checkCancellation()
      let matches = try mounted().filter { $0.volume.id == selected.id }
      guard matches.count == 1, let current = matches.first else {
        throw DriveAliveError(
          String(localized: "This volume isn't mounted, or its identity is ambiguous."))
      }
      guard !current.readOnly else {
        throw DriveAliveError(String(localized: "This volume is read-only."))
      }
      var scope: BookmarkAccess?
      defer { scope?.stop() }
      if sandboxed {
        let opened = try grants.open(selected, current: current)
        scope = opened.access
        if let data = opened.refreshed { refreshed(data) }
      }
      let url = URL(fileURLWithPath: current.volume.path, isDirectory: true)
      try DriveAliveWriter.write(in: url, name: ".dilated-drive-alive-" + UUID().uuidString) {
        descriptor in
        var info = statfs()
        guard fstatfs(descriptor, &info) == 0 else { throw DriveAliveWriter.systemError() }
        let mount = withUnsafeBytes(of: info.f_mntonname) {
          String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        guard info.f_fsid.val.0 == current.device0, info.f_fsid.val.1 == current.device1,
          URL(fileURLWithPath: mount).resolvingSymlinksInPath().path == current.volume.path
        else {
          throw DriveAliveError(
            String(localized: "The selected volume was removed or changed before the write."))
        }
        guard info.f_flags & UInt32(MNT_RDONLY) == 0 else {
          throw DriveAliveError(String(localized: "This volume is read-only."))
        }
        try Task.checkCancellation()
      }
    }
    try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }
}

enum DriveAliveWriter {
  static func systemError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }

  static func write(in directory: URL, name: String, validate: (Int32) throws -> Void) throws {
    guard directory.isFileURL, name.hasPrefix(".dilated-drive-alive-"),
      !name.contains("/"), name.utf8.count <= 255, !name.utf8.contains(0)
    else { throw DriveAliveError(String(localized: "Invalid Keep Drives Awake file location.")) }
    try Task.checkCancellation()
    let root = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
    guard root >= 0 else { throw systemError() }
    defer { close(root) }
    try validate(root)
    try Task.checkCancellation()
    let file = openat(root, name, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
    guard file >= 0 else { throw systemError() }
    var removed = false
    defer {
      close(file)
      if !removed { _ = unlinkat(root, name, 0) }
    }
    // Any 8 bytes do. Nothing read from this Mac goes onto the volume, which may be a network share.
    var value = UInt64.random(in: .min ... .max)
    try withUnsafeBytes(of: &value) { bytes in
      var offset = 0
      while offset < bytes.count {
        try Task.checkCancellation()
        let result = Darwin.write(
          file, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
        if result < 0 && errno == EINTR { continue }
        guard result > 0 else { throw systemError() }
        offset += result
      }
    }
    while fsync(file) != 0 {
      if errno != EINTR { throw systemError() }
      try Task.checkCancellation()
    }
    guard unlinkat(root, name, 0) == 0 else { throw systemError() }
    removed = true
  }
}
