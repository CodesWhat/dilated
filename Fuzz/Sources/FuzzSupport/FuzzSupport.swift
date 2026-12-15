import Foundation

/// Copies libFuzzer's input buffer. The buffer is only valid for the call.
public func fuzzData(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Data {
  guard let bytes, count > 0 else { return Data() }
  return Data(bytes: bytes, count: count)
}

/// Reports a broken invariant and aborts so libFuzzer saves the input as a
/// crash artifact. Bad input must never reach this; only a real bug in the app.
public func invariantFailed(
  _ message: @autoclosure () -> String,
  file: StaticString = #fileID,
  line: UInt = #line
) -> Never {
  FileHandle.standardError.write(
    Data("INVARIANT FAILED at \(file):\(line): \(message())\n".utf8)
  )
  abort()
}

public func require(
  _ condition: @autoclosure () -> Bool,
  _ message: @autoclosure () -> String,
  file: StaticString = #fileID,
  line: UInt = #line
) {
  if !condition() { invariantFailed(message(), file: file, line: line) }
}

/// Asserts that a value the app decoded survives encode and decode with the
/// given coders. The comparison is on values, never bytes. One round trip may
/// lose precision the encoder doesn't keep; the second must be stable.
public func checkRoundTrip<T: Codable & Equatable>(
  _ value: T,
  encode: (T) throws -> Data,
  decode: (Data) throws -> T
) {
  let first: T
  do {
    first = try decode(try encode(value))
  } catch {
    invariantFailed("decoded \(T.self) failed to survive encode and decode: \(error)")
  }
  let second: T
  do {
    second = try decode(try encode(first))
  } catch {
    invariantFailed("re-decoded \(T.self) failed to survive encode and decode: \(error)")
  }
  require(second == first, "\(T.self) changed across a second encode and decode")
}

/// Per-process scratch directory for harnesses that must read from a file
/// because the app's entry point takes a directory or URL.
public enum Scratch {
  public static let directory: URL = {
    let base =
      ProcessInfo.processInfo.environment["DILATED_FUZZ_SCRATCH"].map {
        URL(fileURLWithPath: $0, isDirectory: true)
      } ?? FileManager.default.temporaryDirectory
    let url =
      base
      .appendingPathComponent("dilated-fuzz-\(ProcessInfo.processInfo.processIdentifier)")
    try? FileManager.default.createDirectory(
      at: url,
      withIntermediateDirectories: true
    )
    return url
  }()

  /// An empty directory named `name`, replacing whatever the last input left in
  /// it. A failure is a broken environment, not rejected input, so it traps
  /// rather than letting a run pass without exercising the decoder.
  public static func fresh(named name: String) -> URL {
    let url = directory.appendingPathComponent(name, isDirectory: true)
    do {
      if FileManager.default.fileExists(atPath: url.path) {
        try FileManager.default.removeItem(at: url)
      }
      try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    } catch {
      fatalError("fuzz scratch reset of \(url.path) failed: \(error)")
    }
    return url
  }

  /// Overwrites `name` in `directory` with `data`, trapping on failure for the
  /// same reason as `fresh(named:)`.
  public static func write(_ data: Data, named name: String, in directory: URL) {
    let url = directory.appendingPathComponent(name)
    do {
      try data.write(to: url)
    } catch {
      fatalError("fuzz scratch write to \(url.path) failed: \(error)")
    }
  }
}
