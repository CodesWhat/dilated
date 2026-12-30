import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

@MainActor struct PackageCheckTests {
  private let folders = TestFolders()
  private let app = URL(fileURLWithPath: "/Applications/Dilated.app")
  private let preparation =
    "Run dilated prepare-update before upgrading, or dilated prepare-uninstall before removal. Preparation is valid for ten minutes."
  private let unconfirmed =
    "macOS hasn't confirmed sleep-disable is off. Run dilated lid-permission status, then restore normal sleep from Dilated's Settings."

  private final class Calls: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [String] = []
    var all: [String] { lock.withLock { made } }
    func add(_ call: String) { lock.withLock { made.append(call) } }
  }

  private struct Refused: LocalizedError {
    var errorDescription: String? { "The helper is still there." }
  }

  private func store(
    preparedFor prepared: URL? = nil, at date: Date = Date()
  ) throws -> PackageHandoffStore {
    let store = PackageHandoffStore(directory: folders.url("package-check-"))
    if let prepared {
      try store.save(.init(intent: .update, appPath: prepared.path, preparedAt: date))
    }
    return store
  }

  private func check(
    _ store: PackageHandoffStore, calls: Calls, running: Bool = false,
    absent: (any Error)? = nil,
    sleep: ClosedLidReadback = .init(effectiveDisabled: false, storedDisabled: false),
    now: @escaping () -> Date = { Date() }
  ) -> PackageCheck {
    PackageCheck(
      stateDirectory: store.directory,
      isAppRunning: {
        calls.add("running")
        return running
      },
      verifyAbsent: { executable in
        calls.add("absent \(executable.path)")
        if let absent { throw absent }
      },
      readback: {
        calls.add("readback")
        return sleep
      },
      now: now)
  }

  private func refusal(_ check: PackageCheck) async -> String? {
    do {
      try await check.verify(app: app)
      return nil
    } catch {
      return error.localizedDescription
    }
  }

  private var absence: String { "absent /Applications/Dilated.app/Contents/MacOS/DilatedApp" }

  @Test func passesAfterRunningEveryCheckInOrder() async throws {
    let calls = Calls()
    let check = check(try store(preparedFor: app), calls: calls)
    #expect(await refusal(check) == nil)
    #expect(calls.all == ["running", absence, "readback"])
  }

  @Test func refusesARunningAppBeforeAnythingElse() async throws {
    let calls = Calls()
    let check = check(try store(preparedFor: app), calls: calls, running: true)
    #expect(
      await refusal(check)
        == "Dilated is still running. Use prepare-update or prepare-uninstall first.")
    #expect(calls.all == ["running"])
  }

  @Test func readsTheRealSleepStateAndClockByDefault() async throws {
    let handoff = try store(preparedFor: app)
    let check = PackageCheck(
      stateDirectory: handoff.directory, isAppRunning: { false }, verifyAbsent: { _ in })
    // Read-only, and the answer follows whatever this Mac reports.
    let expected = NativeClosedLidPower.readback().confirmedDisabled ? nil : unconfirmed
    #expect(await refusal(check) == expected)
  }

  @Test func passesThroughAFailedAbsenceCheckAndStops() async throws {
    let calls = Calls()
    // No handoff either, so reading it first would report that instead.
    let check = check(try store(), calls: calls, absent: Refused())
    await #expect(throws: Refused.self) { try await check.verify(app: app) }
    #expect(calls.all == ["running", absence])
  }

  @Test func refusesAMissingHandoffWithoutReadingSleep() async throws {
    let calls = Calls()
    let check = check(try store(), calls: calls)
    #expect(await refusal(check) == preparation)
    #expect(calls.all == ["running", absence])
  }

  @Test func refusesAHandoffOlderThanTenMinutesWithoutReadingSleep() async throws {
    let prepared = Date()
    let handoff = try store(preparedFor: app, at: prepared)
    let calls = Calls()
    let late = check(handoff, calls: calls, now: { prepared.addingTimeInterval(601) })
    #expect(await refusal(late) == preparation)
    #expect(calls.all == ["running", absence])
    let inTime = check(handoff, calls: Calls(), now: { prepared.addingTimeInterval(599) })
    #expect(await refusal(inTime) == nil)
  }

  @Test func refusesAHandoffForAnotherAppWithoutReadingSleep() async throws {
    let calls = Calls()
    let other = URL(fileURLWithPath: "/Other/Dilated.app")
    let check = check(try store(preparedFor: other), calls: calls)
    #expect(await refusal(check) == preparation)
    #expect(calls.all == ["running", absence])
  }

  @Test(arguments: [
    ClosedLidReadback(effectiveDisabled: true, storedDisabled: false),
    ClosedLidReadback(effectiveDisabled: false, storedDisabled: true),
    ClosedLidReadback(effectiveDisabled: nil, storedDisabled: false),
    ClosedLidReadback(effectiveDisabled: false, storedDisabled: nil),
    ClosedLidReadback(),
  ])
  func refusesSleepThatIsNotConfirmedBackOn(_ sleep: ClosedLidReadback) async throws {
    let calls = Calls()
    let check = check(try store(preparedFor: app), calls: calls, sleep: sleep)
    #expect(await refusal(check) == unconfirmed)
    #expect(calls.all == ["running", absence, "readback"])
  }

  @Test func findsTheAppAroundTheToolAndThroughItsLink() throws {
    let root = folders.url("package-check-")
    let installed = root.appendingPathComponent("Dilated.app")
    let tool = installed.appendingPathComponent("Contents/MacOS/dilated")
    let link = root.appendingPathComponent("bin/dilated")
    for file in [tool, link] {
      try FileManager.default.createDirectory(
        at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    try Data().write(to: tool)
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
    let expected = installed.resolvingSymlinksInPath().path
    #expect(try PackageCheck.app(containing: tool).path == expected)
    #expect(try PackageCheck.app(containing: link).path == expected)
  }

  @Test func refusesABareBinary() {
    let error = #expect(throws: InputError.self) {
      try PackageCheck.app(containing: URL(fileURLWithPath: "/usr/local/bin/dilated-bare"))
    }
    #expect(error?.text == "Use the command line tool inside the installed Dilated app.")
  }
}
