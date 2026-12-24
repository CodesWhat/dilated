import Darwin
import Foundation

/// A pid file for a process that can outlive the call under test, so the test can check on it and
/// never leaves it running. The child writes the pid to `file`.
struct PIDReport {
  let file = FileManager.default.temporaryDirectory
    .appendingPathComponent("pid-report-\(UUID().uuidString)")

  var pid: pid_t? {
    let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
    // 0 and negative numbers address whole process groups.
    return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
      $0 > 1 ? $0 : nil
    }
  }

  /// Reported, exited and reaped.
  var isGone: Bool {
    guard let pid else { return false }
    return kill(pid, 0) == -1 && errno == ESRCH
  }

  /// Kills whatever is still running and removes the file. For a `defer`.
  func cleanUp() {
    if let pid { kill(pid, SIGKILL) }
    try? FileManager.default.removeItem(at: file)
  }
}
