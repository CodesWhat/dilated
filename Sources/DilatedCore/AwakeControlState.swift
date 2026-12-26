import Foundation

/// The control receives only awake state, never hold labels or settings.
public struct AwakeControlState: Codable, Equatable, Sendable {
  public let schemaVersion: Int
  public let appPID: Int32
  public let automationPaused: Bool
  public let hasIndefiniteHold: Bool
  public let latestExpiry: Date?
  /// Set when there's no end to show: `latestExpiry` is a lease renewal, or an open-ended hold ends
  /// by itself. `latestExpiry` stays, so a lease that lapses after a crash still reads as off. Older
  /// files don't have the key and older widgets ignore it, so `schemaVersion` stays 1.
  public let whileNeeded: Bool?

  public init(snapshot: EngineSnapshot, appPID: Int32) {
    schemaVersion = 1
    self.appPID = appPID
    automationPaused = snapshot.automationPaused
    hasIndefiniteHold = snapshot.holds.contains { $0.expiry == nil }
    latestExpiry = hasIndefiniteHold ? nil : snapshot.holds.compactMap(\.expiry).max()
    whileNeeded =
      AwakeHeadline(holds: snapshot.holds) == .indefinite(untilStopped: false) ? true : nil
  }

  public func isAwake(at now: Date, hostIsRunning: Bool) -> Bool {
    hostIsRunning && (hasIndefiniteHold || latestExpiry.map { $0 > now } == true)
  }
}

public struct AwakeControlStateStore: Sendable {
  public static let appGroup = "3524374A2S.com.codeswhat.dilated.controls"
  public static let hostBundleID = "com.codeswhat.dilated"
  public static let controlKind = hostBundleID + ".awake-control"
  public static let widgetKind = hostBundleID + ".awake-widget"
  private let directory: URL
  private var file: URL { directory.appendingPathComponent("awake.json") }

  public init(directory: URL) { self.directory = directory }

  public static func shared(
    containerURL: (String) -> URL? = {
      FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
    }
  ) -> Self? {
    guard let container = containerURL(appGroup)
    else { return nil }
    return Self(directory: container.appendingPathComponent("direct", isDirectory: true))
  }

  public func read() -> AwakeControlState? {
    guard let data = try? Data(contentsOf: file),
      let state = try? JSONDecoder().decode(AwakeControlState.self, from: data),
      state.schemaVersion == 1, state.appPID > 0
    else { return nil }
    return state
  }

  public func write(_ state: AwakeControlState) throws {
    try PrivateFile.write(try JSONEncoder().encode(state), to: file)
  }
}
