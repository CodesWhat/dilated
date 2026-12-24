import Darwin
import DilatedCore

/// Reads the kernel's process table for "Remote session" conditions. `KERN_PROC_ALL` needs no
/// permission and lists root's processes even inside the App Sandbox, where `proc_listallpids`
/// returns nothing.
enum RemoteSessionReader {
  /// `nil` when the table can't be read, which never matches.
  static func read() -> RemoteSessionUsage? {
    processes().map { RemoteSessionUsage(processes: $0) }
  }

  private static func processes() -> [RemoteProcessSnapshot]? {
    var query: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_ALL]
    let stride = MemoryLayout<kinfo_proc>.stride
    // The table can grow between sizing and fetching it, which fails with ENOMEM.
    for _ in 0..<4 {
      var size = 0
      guard sysctl(&query, u_int(query.count), nil, &size, nil, 0) == 0 else { return nil }
      var table = [kinfo_proc](repeating: kinfo_proc(), count: size / stride + 32)
      size = table.count * stride
      guard sysctl(&query, u_int(query.count), &table, &size, nil, 0) == 0 else {
        if errno == ENOMEM { continue }
        return nil
      }
      // At least this process is always listed, so an empty table is a failed read.
      guard size >= stride else { return nil }
      return table.prefix(size / stride).compactMap { entry in
        guard Int32(entry.kp_proc.p_stat) != SZOMB else { return nil }
        let name = withUnsafeBytes(of: entry.kp_proc.p_comm) {
          String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self)
        }
        return RemoteProcessSnapshot(name: name, uid: entry.kp_eproc.e_ucred.cr_uid)
      }
    }
    return nil
  }
}
