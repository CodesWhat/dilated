import Foundation

/// Names scratch folders and removes them when its owner goes away. Swift Testing makes a new suite
/// instance per test, so one stored on a suite lasts as long as the test.
final class TestFolders: @unchecked Sendable {
  private let lock = NSLock()
  private var made: [URL] = []

  /// A new path in the temporary directory, for the test or the code under test to create.
  func url(_ prefix: String = "") -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(
      prefix + UUID().uuidString)
    lock.withLock { made.append(url) }
    return url
  }

  deinit {
    for url in made { try? FileManager.default.removeItem(at: url) }
  }
}
