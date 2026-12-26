import Foundation
import Testing

@testable import DilatedCore

private let asleepAllowed = ClosedLidReadback(effectiveDisabled: false, storedDisabled: false)
private let sleepOff = ClosedLidReadback(effectiveDisabled: true, storedDisabled: true)
private let unreadable = ClosedLidReadback()

/// A preferences domain in a temp folder, read with the function that reads the system's.
private struct StoredDomain {
  let directory: URL
  var path: String { directory.appendingPathComponent("power").path }
  var file: URL { directory.appendingPathComponent("power.plist") }
  init(_ folders: TestFolders) throws {
    directory = folders.url("stored-power-")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  func write(_ root: Any) throws {
    try PropertyListSerialization.data(fromPropertyList: root, format: .binary, options: 0)
      .write(to: file)
  }
  func read() -> Bool? {
    NativeClosedLidPower.storedSleepDisabled(
      domain: path as CFString, user: kCFPreferencesCurrentUser, host: kCFPreferencesAnyHost)
  }
}

private actor ScriptedPower: ClosedLidPowerControlling {
  private(set) var commands: [Bool] = []
  private var state: ClosedLidReadback
  private var failing: Bool
  init(_ state: ClosedLidReadback, failing: Bool = false) {
    self.state = state
    self.failing = failing
  }
  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    commands.append(disabled)
    if failing { throw ClosedLidPowerError.permissionUnavailable }
    state = disabled ? sleepOff : asleepAllowed
    return state
  }
  func readback() async -> ClosedLidReadback { state }
  func sleep() async throws {}
  func set(_ value: ClosedLidReadback) { state = value }
  func fail(_ value: Bool) { failing = value }
}

/// Nothing of ours to restore, and a command that fails although the reading is normal.
private actor UnownedPower: ClosedLidPowerControlling {
  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    throw ClosedLidPowerError.permissionUnavailable
  }
  func readback() async -> ClosedLidReadback { asleepAllowed }
  func sleep() async throws {}
  func ownsSleep() async -> Bool { false }
}

struct QuitRecoveryTests {
  private let folders = TestFolders()

  private func corruptMarker() throws -> ClosedLidMarkerStore {
    let store = ClosedLidMarkerStore(directory: folders.url("lid-corrupt-"))
    try FileManager.default.createDirectory(
      at: store.file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("{ not a marker".utf8).write(to: store.file)
    return store
  }

  @Test func aSettingNobodyHasStoredReadsAsFalse() throws {
    let domain = try StoredDomain(folders)
    // No domain at all.
    #expect(domain.read() == false)
    let other = try StoredDomain(folders)
    try other.write(["Unrelated": 1])
    #expect(other.read() == false)
    let fresh = try StoredDomain(folders)
    try fresh.write(["SystemPowerSettings": ["Update DarkWakeBG Setting": true]])
    #expect(fresh.read() == false)
    let empty = try StoredDomain(folders)
    try empty.write([String: Any]())
    #expect(empty.read() == false)
  }

  @Test func anUnreadableDomainStaysUnknown() throws {
    let corrupt = try StoredDomain(folders)
    try Data("not a plist {{{".utf8).write(to: corrupt.file)
    #expect(corrupt.read() == nil)
    let locked = try StoredDomain(folders)
    try locked.write(["SystemPowerSettings": ["SleepDisabled": true]])
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.file.path)
    #expect(locked.read() == nil)
    let array = try StoredDomain(folders)
    try array.write([1, 2])
    #expect(array.read() == nil)
  }

  @Test func aWrongTypeStaysUnknown() throws {
    let dictionary = try StoredDomain(folders)
    try dictionary.write(["SystemPowerSettings": "off"])
    #expect(dictionary.read() == nil)
    let value = try StoredDomain(folders)
    try value.write(["SystemPowerSettings": ["SleepDisabled": 0]])
    #expect(value.read() == nil)
  }

  @Test(arguments: [false, true])
  func thePermissionProbeMatchesAnAbsentKeyOnlyWhileSleepIsAllowed(live: Bool) async throws {
    let domain = try StoredDomain(folders)
    let stored = domain.read()
    #expect(stored == false)
    let probed = await ClosedLidPermission.probe(
      readCurrent: { ClosedLidReadback(effectiveDisabled: live, storedDisabled: stored) },
      run: { _ in ProcessOutcome(status: 0, timedOut: false, processID: 0) })
    #expect(probed == !live)
  }

  @Test func nothingOwnedNeverRunsACommandEvenWhenTheReadingIsUnknown() async throws {
    let store = ClosedLidMarkerStore(directory: folders.url("lid-unowned-"))
    let power = ScriptedPower(unreadable)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    #expect(try await guardian.setSleepDisabled(false) == unreadable)
    #expect(await !guardian.ownsSleep())
    #expect(await power.commands.isEmpty)
  }

  @Test func aCorruptMarkerCountsAsOursAndClearsAfterAConfirmedRestore() async throws {
    let store = try corruptMarker()
    #expect(store.read() == nil && store.exists)
    let power = ScriptedPower(sleepOff)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    #expect(await guardian.ownsSleep())
    _ = try await guardian.setSleepDisabled(false)
    #expect(await power.commands.first == false)
    #expect(!store.exists)
    #expect(await !guardian.ownsSleep())
  }

  @Test func aCorruptMarkerStaysWhileTheRestoreFails() async throws {
    let store = try corruptMarker()
    let power = ScriptedPower(sleepOff, failing: true)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    await #expect(throws: (any Error).self) { try await guardian.setSleepDisabled(false) }
    #expect(store.exists)
    #expect(await guardian.ownsSleep())
    // Restored by hand, which clears it without the command.
    await power.set(asleepAllowed)
    #expect(await guardian.acknowledgeManualRestore())
    #expect(!store.exists)
  }

  @Test func anUnownedUnknownReadingIsOffWithoutFailureAndRecoversByItself() async throws {
    let store = ClosedLidMarkerStore(directory: folders.url("lid-service-"))
    let power = ScriptedPower(unreadable)
    let guardian = ClosedLidSessionGuard(power: power, store: store)
    let service = ClosedLidService(
      power: guardian, environment: { .init(powerSource: .ac, thermal: .nominal) }, clock: { 0 },
      buildIdentity: "test")
    await service.start()
    let owner = UUID()
    let off = await service.handle(.init(action: .status), owner: owner)
    let state = try #require(off.state)
    #expect(state.phase == .off && !state.ready && state.message == nil && !state.ownsSleep)
    #expect(!state.foreignSleepDisabled)
    #expect(await !service.needsTicks)
    #expect(await !service.isRecovering)
    let disabled = await service.handle(.init(action: .disable), owner: owner)
    #expect(disabled.ok)
    let refused = await service.handle(.init(action: .enable, policy: .init()), owner: owner)
    #expect(!refused.ok && refused.code == "notReady")
    await power.set(asleepAllowed)
    let ready = await service.handle(.init(action: .status), owner: owner)
    #expect(ready.state?.ready == true)
    #expect(await power.commands.isEmpty)
  }

  @Test(arguments: [false, true])
  func aFailedSleepRequestIsReportedWhileADisableSettles(commandThrows: Bool) async throws {
    let store = ClosedLidMarkerStore(directory: folders.url("lid-sleep-"))
    let power: any ClosedLidPowerControlling =
      commandThrows
      ? UnownedPower()
      : ClosedLidSessionGuard(power: ScriptedPower(unreadable), store: store)
    let service = ClosedLidService(
      power: power, environment: { .init(powerSource: .ac, thermal: .nominal) }, clock: { 0 },
      buildIdentity: "test")
    await service.start()
    let owner = UUID()
    let slept = await service.handle(.init(action: .sleep), owner: owner)
    #expect(!slept.ok && slept.code == "powerFailure" && slept.message != nil)
    #expect(slept.state?.phase == .failed && slept.state?.ownsSleep == false)
    let disabled = await service.handle(.init(action: .disable), owner: owner)
    #expect(disabled.ok && disabled.state?.phase == .off && disabled.state?.message == nil)
  }

  @Test func aStateWrittenWithoutOwnershipStillCountsAsOurs() async throws {
    let service = ClosedLidService(
      power: ScriptedPower(asleepAllowed), environment: { .init() }, clock: { 0 },
      buildIdentity: "test")
    var state = await service.snapshot()
    state.sleepOwned = false
    let encoded = try JSONEncoder().encode(state)
    var object = try #require(try JSONSerialization.jsonObject(with: encoded) as? [String: Any])
    #expect(object.removeValue(forKey: "sleepOwned") != nil)
    let older = try JSONDecoder().decode(
      HelperState.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(older.sleepOwned == nil && older.ownsSleep)
  }
}
