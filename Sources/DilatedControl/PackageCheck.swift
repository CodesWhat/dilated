import DilatedCore
import Foundation

/// The checks behind `dilated package-check`, which guards a package upgrade or removal.
public struct PackageCheck {
  private let stateDirectory: URL
  private let isAppRunning: () -> Bool
  private let verifyAbsent: @Sendable (URL) async throws -> Void
  private let readback: () -> ClosedLidReadback
  private let now: () -> Date

  public init(
    stateDirectory: URL, isAppRunning: @escaping () -> Bool,
    verifyAbsent: @escaping @Sendable (URL) async throws -> Void =
      PackageHelperCheck.verifyAbsent(appExecutable:),
    readback: @escaping () -> ClosedLidReadback = NativeClosedLidPower.readback,
    now: @escaping () -> Date = { Date() }
  ) {
    self.stateDirectory = stateDirectory
    self.isAppRunning = isAppRunning
    self.verifyAbsent = verifyAbsent
    self.readback = readback
    self.now = now
  }

  /// The installed app that holds this command line tool.
  public static func app(containing executable: URL) throws -> URL {
    let app = executable.resolvingSymlinksInPath().deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    guard app.pathExtension == "app" else {
      throw InputError.commandLine("Use the command line tool inside the installed Dilated app.")
    }
    return app
  }

  @MainActor public func verify(app: URL) async throws {
    guard !isAppRunning() else {
      throw InputError.commandLine(
        "Dilated is still running. Use prepare-update or prepare-uninstall first.")
    }
    try await verifyAbsent(app.appendingPathComponent("Contents/MacOS/DilatedApp"))
    _ = try PackageHandoffStore(directory: stateDirectory).requirePrepared(app: app, now: now())
    guard readback().confirmedDisabled else {
      throw InputError.commandLine(
        "macOS hasn't confirmed sleep-disable is off. Run dilated lid-permission status, then restore normal sleep from Dilated's Settings."
      )
    }
  }
}
