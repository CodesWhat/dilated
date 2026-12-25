#if !MAS_CHANNEL
  import DilatedControl
  import DilatedCore
  import Foundation
  import ServiceManagement
  import Testing

  @testable import DilatedUI

  /// Fake launchd, power state and sudo path behind the migration's injected seams.
  private final class MigrationWorld: @unchecked Sendable {
    private let lock = NSLock()
    private var _job: PackageHelperCheck.JobState
    private var _sleepDisabled: Bool
    private var _marker = false
    private var _revertWorks = true
    private var _reverts = 0
    private var _jobReads = 0
    private var _powerReads = 0

    init(job: PackageHelperCheck.JobState = .loaded, sleepDisabled: Bool = false) {
      _job = job
      _sleepDisabled = sleepDisabled
    }

    var job: PackageHelperCheck.JobState {
      get { lock.withLock { _job } }
      set { lock.withLock { _job = newValue } }
    }
    var marker: Bool {
      get { lock.withLock { _marker } }
      set { lock.withLock { _marker = newValue } }
    }
    var revertWorks: Bool {
      get { lock.withLock { _revertWorks } }
      set { lock.withLock { _revertWorks = newValue } }
    }
    var reverts: Int { lock.withLock { _reverts } }
    var jobReads: Int { lock.withLock { _jobReads } }
    var powerReads: Int { lock.withLock { _powerReads } }
    func readJob() -> PackageHelperCheck.JobState {
      lock.withLock {
        _jobReads += 1
        return _job
      }
    }
    func readPower() -> ClosedLidReadback {
      lock.withLock { _powerReads += 1 }
      return readback
    }
    var readback: ClosedLidReadback {
      lock.withLock {
        ClosedLidReadback(effectiveDisabled: _sleepDisabled, storedDisabled: _sleepDisabled)
      }
    }
    func revert() -> Bool {
      lock.withLock {
        _reverts += 1
        if _revertWorks { _sleepDisabled = false }
        return _revertWorks
      }
    }
  }

  private final class LockProbe: @unchecked Sendable {
    private let state = NSLock()
    private var _takes = 0
    private var _held = false
    var takes: Int { state.withLock { _takes } }
    var isHeld: Bool { state.withLock { _held } }
    func take() {
      state.withLock {
        _takes += 1
        _held = true
      }
    }
    func release() { state.withLock { _held = false } }
  }

  @MainActor private func makeMigration(
    _ service: FakeHelperRegistration, _ world: MigrationWorld, _ directory: URL,
    attempts: Int = 3,
    lock: @escaping @Sendable () async throws -> @Sendable () -> Void = { {} }
  ) -> HelperMigration {
    HelperMigration(
      service: service, stateDirectory: directory, jobState: { world.readJob() },
      readPower: { world.readPower() }, hasSessionMarker: { world.marker },
      lock: lock, revertSleep: { world.revert() }, sleep: { _ in }, jobAttempts: attempts)
  }

  private struct UnregisterFailure: LocalizedError {
    var errorDescription: String? { "Operation not permitted" }
  }

  @MainActor struct HelperMigrationTests {
    private func scratch() -> URL {
      FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }

    // Real SMAppService.unregister() with the helper executable already missing from the app bundle
    // can't be faked here. Only the attended upgrade test covers it; these tests cover what the
    // migration does with whatever unregister and launchd report.
    @Test(arguments: [SMAppService.Status.enabled, .requiresApproval])
    func aRegisteredHelperIsUnregisteredAndItsJobConfirmedGone(status: SMAppService.Status)
      async throws
    {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld()
      let service = FakeHelperRegistration(status: status)
      service.onUnregister = { world.job = .absent }
      let migration = makeMigration(service, world, directory)
      await migration.run()
      #expect(service.unregisterCalls == 1)
      // One read before unregistering, at least one more to confirm the job left launchd.
      #expect(world.jobReads >= 2)
      // Sleep was read before the removal and again after it.
      #expect(world.powerReads >= 1)
      #expect(world.reverts == 0)
      #expect(migration.record?.outcome == .removed)
      #expect(migration.needsAttention == false)
      // The result outlives the launch, so Settings can show it.
      let reopened = makeMigration(service, world, directory)
      #expect(reopened.record?.outcome == .removed)
      reopened.dismiss()
      #expect(reopened.record == nil)
      #expect(makeMigration(service, world, directory).record == nil)
    }

    @Test func unregisterSucceedingWhileTheJobIsStillLoadedIsAFailure() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(job: .loaded, sleepDisabled: true)
      let service = FakeHelperRegistration(status: .enabled)
      let migration = makeMigration(service, world, directory, attempts: 3)
      await migration.run()
      #expect(service.unregisterCalls == 1)
      // 1 initial read + 3 confirmation polls.
      #expect(world.jobReads == 4)
      #expect(migration.record?.outcome == .failed)
      #expect(migration.record?.message.contains("launchd still lists the job") == true)
      #expect(world.reverts == 0)
    }

    @Test(arguments: [SMAppService.Status.notRegistered, .notFound])
    func nothingRegisteredAndNoJobIsANoOp(status: SMAppService.Status) async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(job: .absent, sleepDisabled: true)
      let service = FakeHelperRegistration(status: status)
      let migration = makeMigration(service, world, directory)
      await migration.run()
      #expect(service.unregisterCalls == 0)
      #expect(migration.record == nil)
      #expect(world.reverts == 0)
      #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func aLoadedJobIsMigratedEvenWhenTheServiceReportsNotRegistered() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld()
      let service = FakeHelperRegistration(status: .notRegistered)
      service.onUnregister = { world.job = .absent }
      let migration = makeMigration(service, world, directory)
      await migration.run()
      #expect(service.unregisterCalls == 1)
      #expect(migration.record?.outcome == .removed)
    }

    @Test func anUnregisterFailureThatLeavesTheJobIsRecordedWithoutThrowingOrTouchingSleep() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      let service = FakeHelperRegistration(status: .enabled)
      service.unregisterError = UnregisterFailure()
      let migration = makeMigration(service, world, directory)
      await migration.run()
      #expect(migration.running == false)
      #expect(migration.record?.outcome == .failed)
      #expect(migration.needsAttention)
      #expect(migration.record?.message.contains("Operation not permitted") == true)
      #expect(world.reverts == 0)
    }

    @Test func anUnregisterErrorIsIgnoredWhenTheJobIsGoneAnyway() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(job: .absent)
      let service = FakeHelperRegistration(status: .requiresApproval)
      service.unregisterError = UnregisterFailure()
      let migration = makeMigration(service, world, directory)
      await migration.run()
      #expect(migration.record?.outcome == .removed)
    }

    @Test func aJobThatNeverLeavesLaunchdIsAFailureAfterBoundedPolling() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(job: .unknown)
      let service = FakeHelperRegistration(status: .enabled)
      let migration = makeMigration(service, world, directory, attempts: 4)
      await migration.run()
      #expect(migration.record?.outcome == .failed)
      #expect(migration.record?.message.contains("launchd still lists the job") == true)
    }

    @Test func sleepLeftOffByTheHelperIsRevertedThroughTheSudoPath() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      let service = FakeHelperRegistration(status: .enabled)
      service.onUnregister = { world.job = .absent }
      let migration = makeMigration(service, world, directory)
      await migration.run()
      #expect(world.reverts == 1)
      #expect(migration.record?.outcome == .restoredSleep)
      #expect(world.readback.confirmedDisabled)
    }

    @Test func theRevertRunsUnderTheLockAndReleasesIt() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      let service = FakeHelperRegistration(status: .enabled)
      service.onUnregister = { world.job = .absent }
      let held = LockProbe()
      let migration = HelperMigration(
        service: service, stateDirectory: directory, jobState: { world.readJob() },
        readPower: { world.readPower() }, hasSessionMarker: { world.marker },
        lock: {
          held.take()
          return { held.release() }
        },
        revertSleep: {
          #expect(held.isHeld)
          return world.revert()
        }, sleep: { _ in }, jobAttempts: 3)
      await migration.run()
      #expect(migration.record?.outcome == .restoredSleep)
      #expect(held.takes == 1 && !held.isHeld)
    }

    @Test func aRevertThatCantTakeTheLockNeverWritesAndAsksForARestore() async {
      struct Unavailable: Error {}
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      let service = FakeHelperRegistration(status: .enabled)
      service.onUnregister = { world.job = .absent }
      let migration = makeMigration(service, world, directory, lock: { throw Unavailable() })
      await migration.run()
      #expect(world.reverts == 0)
      #expect(migration.record?.outcome == .needsRestore)
    }

    @Test func aSessionThatStartsWhileWaitingForTheLockIsLeftAlone() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      let service = FakeHelperRegistration(status: .enabled)
      service.onUnregister = { world.job = .absent }
      let migration = makeMigration(
        service, world, directory,
        lock: {
          world.marker = true
          return {}
        })
      await migration.run()
      #expect(world.reverts == 0)
      #expect(migration.record?.outcome == .removed)
    }

    @Test func aFailedRevertSurfacesRestoreNormalSleepAndClearsOnceItWorks() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      world.revertWorks = false
      let service = FakeHelperRegistration(status: .enabled)
      service.onUnregister = { world.job = .absent }
      let migration = makeMigration(service, world, directory)
      await migration.run()
      #expect(migration.record?.outcome == .needsRestore)
      #expect(migration.needsAttention)
      migration.sleepRestored()
      #expect(migration.record?.outcome == .restoredSleep && !migration.needsAttention)
      #expect(migration.record?.displayText == "Normal sleep is back on.")
      #expect(migration.record?.displayText == migration.record?.message)
      // sleepRestored only touches a pending restore.
      migration.dismiss()
      migration.sleepRestored()
      #expect(migration.record == nil)
    }

    @Test func sleepDisabledByADilatedSessionIsLeftToTheSessionGuard() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      world.marker = true
      let service = FakeHelperRegistration(status: .enabled)
      service.onUnregister = { world.job = .absent }
      let migration = makeMigration(service, world, directory)
      await migration.run()
      #expect(world.reverts == 0)
      #expect(migration.record?.outcome == .removed)
    }

    @Test func aStaleFailureIsClearedOnceNothingIsRegisteredAndTheJobIsGone() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld()
      let failing = FakeHelperRegistration(status: .enabled)
      failing.unregisterError = UnregisterFailure()
      await makeMigration(failing, world, directory).run()
      #expect(makeMigration(failing, world, directory).record?.outcome == .failed)
      world.job = .absent
      let later = makeMigration(FakeHelperRegistration(status: .notRegistered), world, directory)
      await later.run()
      #expect(later.record == nil)
      #expect(makeMigration(failing, world, directory).record == nil)
    }

    @Test func aFailureIsKeptWhileLaunchdStateIsUnknown() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(job: .loaded)
      let failing = FakeHelperRegistration(status: .enabled)
      failing.unregisterError = UnregisterFailure()
      await makeMigration(failing, world, directory).run()
      world.job = .unknown
      let later = makeMigration(FakeHelperRegistration(status: .notRegistered), world, directory)
      await later.run()
      #expect(later.record?.outcome == .failed)
    }

    @Test func aPendingRestoreIsClearedOnlyOnceSleepReadsNormal() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      world.revertWorks = false
      let service = FakeHelperRegistration(status: .enabled)
      service.onUnregister = { world.job = .absent }
      await makeMigration(service, world, directory).run()
      let stillOff = makeMigration(
        FakeHelperRegistration(status: .notRegistered), world, directory)
      await stillOff.run()
      #expect(stillOff.record?.outcome == .needsRestore)
      world.revertWorks = true
      _ = world.revert()
      let restored = makeMigration(
        FakeHelperRegistration(status: .notRegistered), world, directory)
      await restored.run()
      #expect(restored.record == nil)
    }

    @Test func helperJobStillPresentIsTrueUnlessLaunchdConfirmsAbsent() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(job: .absent)
      let migration = makeMigration(
        FakeHelperRegistration(status: .notRegistered), world, directory)
      #expect(await migration.helperJobStillPresent() == false)
      world.job = .unknown
      #expect(await migration.helperJobStillPresent())
      world.job = .loaded
      #expect(await migration.helperJobStillPresent())
    }

    @Test(
      arguments: [
        (HelperMigrationRecord.Outcome.removed, false, "Removed the old background helper."),
        (
          .restoredSleep, false,
          "Removed the old background helper and turned normal sleep back on."
        ),
        (.restoredSleep, true, "Normal sleep is back on."),
        (
          .needsRestore, false,
          "Removed the old background helper, but it left sleep turned off. Use Restore normal sleep."
        ),
        (
          .failed, false,
          "Dilated couldn't remove its old background helper (launchd still lists the job.). Turn off Dilated under Login Items & Extensions in System Settings."
        ),
      ])
    func theDisplayTextComesFromTheSavedFacts(
      outcome: HelperMigrationRecord.Outcome, restoredByUser: Bool, text: String
    ) {
      let record = HelperMigrationRecord(
        outcome: outcome, message: "saved", date: Date(), restoredByUser: restoredByUser)
      #expect(record.displayText == text)
    }

    @Test func aFailureShowsTheSavedUnregisterError() {
      let record = HelperMigrationRecord(
        outcome: .failed, message: "saved", date: Date(), detail: "Operation not permitted",
        restoredByUser: false)
      #expect(record.displayText.contains("(Operation not permitted)"))
    }

    @Test(arguments: [true, false])
    func theRunSavesWhatItsDisplayTextNeeds(unregisterFails: Bool) async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      let service = FakeHelperRegistration(status: .enabled)
      if unregisterFails {
        service.unregisterError = UnregisterFailure()
      } else {
        service.onUnregister = { world.job = .absent }
      }
      let migration = makeMigration(service, world, directory)
      await migration.run()
      let reopened = makeMigration(service, world, directory).record
      #expect(reopened?.detail == (unregisterFails ? "Operation not permitted" : nil))
      #expect(reopened?.restoredByUser == false)
      // Without a catalog the localized text is the English that was saved.
      #expect(reopened?.displayText == reopened?.message)
    }

    @Test(arguments: ["removed", "restoredSleep", "needsRestore", "failed"])
    func aFileWithoutTheNewFieldsShowsItsSavedMessage(outcome: String) throws {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let json = """
        {"outcome":"\(outcome)","message":"As 2.4.1 wrote it","date":"2026-12-25T00:00:00Z"}
        """
      try Data(json.utf8).write(to: directory.appendingPathComponent(HelperMigration.fileName))
      let migration = makeMigration(
        FakeHelperRegistration(status: .notRegistered), MigrationWorld(job: .absent), directory)
      #expect(migration.record?.displayText == "As 2.4.1 wrote it")
    }

    @Test func anOlderBuildCanStillReadTheWrittenFile() async throws {
      /// The record as 2.4.1 declares it.
      struct Older: Decodable {
        var outcome: HelperMigrationRecord.Outcome
        var message: String
        var date: Date
      }
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld()
      let service = FakeHelperRegistration(status: .enabled)
      service.unregisterError = UnregisterFailure()
      await makeMigration(service, world, directory).run()
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      let older = try decoder.decode(
        Older.self,
        from: Data(contentsOf: directory.appendingPathComponent(HelperMigration.fileName)))
      #expect(older.outcome == .failed)
      #expect(
        older.message
          == "Dilated couldn't remove its old background helper (Operation not permitted). Turn off Dilated under Login Items & Extensions in System Settings."
      )
    }

    @Test func theRecordSurvivesUndecodableFilesAndIgnoresThem() throws {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try Data("not json".utf8).write(
        to: directory.appendingPathComponent(HelperMigration.fileName))
      let migration = makeMigration(
        FakeHelperRegistration(status: .notRegistered), MigrationWorld(job: .absent), directory)
      #expect(migration.record == nil)
    }

    @Test func aFailedMigrationNeverBlocksLaunchAndShowsAMessage() async {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld()
      let service = FakeHelperRegistration(status: .enabled)
      service.unregisterError = UnregisterFailure()
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() },
        closedLid: inertClosedLid(),
        helperMigration: makeMigration(service, world, directory),
        closedLidPermission: readyPermissionModel())
      defer { model.shutdown() }
      model.begin()
      // begin() returns before the migration finishes; the result arrives afterwards.
      for _ in 0..<200 where model.helperMigration.record == nil {
        try? await Task.sleep(for: .milliseconds(10))
      }
      #expect(model.helperMigration.record?.outcome == .failed)
      for _ in 0..<200 where model.message == nil {
        try? await Task.sleep(for: .milliseconds(10))
      }
      #expect(model.message?.contains("old background helper") == true)
      model.start(duration: 60)
      #expect(model.engine.holds.count == 1)
    }

    @Test func aSavedRestoreNoticeShowsAgainAtEveryLaunch() async throws {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld(sleepDisabled: true)
      world.revertWorks = false
      let service = FakeHelperRegistration(status: .enabled)
      service.onUnregister = { world.job = .absent }
      await makeMigration(service, world, directory).run()
      // A restart: the record is on disk, nothing is registered, sleep is still off.
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() },
        closedLid: inertClosedLid(),
        helperMigration: makeMigration(
          FakeHelperRegistration(status: .notRegistered), world, directory),
        closedLidPermission: readyPermissionModel())
      defer { model.shutdown() }
      model.begin()
      // Set synchronously, before the migration task has run.
      #expect(model.message?.contains("Restore normal sleep") == true)
    }

    @Test func packagePreparationRetriesTheMigrationAndRefusesWhileTheJobRemains() async throws {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      let world = MigrationWorld()
      let service = FakeHelperRegistration(status: .enabled)
      service.unregisterError = UnregisterFailure()
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() },
        closedLid: inertClosedLid(),
        helperMigration: makeMigration(service, world, directory),
        closedLidPermission: readyPermissionModel())
      defer { model.shutdown() }
      let app = URL(fileURLWithPath: "/Applications/Dilated.app")
      #expect(!(await model.prepareForPackage(.update, app: app)))
      #expect(service.unregisterCalls == 1)
      #expect(model.message?.contains("Operation not permitted") == true)
      #expect(throws: (any Error).self) {
        try PackageHandoffStore(directory: directory).requirePrepared(app: app)
      }
      // The user fixed it; the next attempt retries and goes through.
      service.unregisterError = nil
      service.onUnregister = { world.job = .absent }
      #expect(await model.prepareForPackage(.update, app: app))
      #expect(service.unregisterCalls == 2)
      let handoff = try PackageHandoffStore(directory: directory).requirePrepared(app: app)
      #expect(handoff.helperWasApproved)
    }

    @Test func anApprovedHelperWithNoUsableSudoRuleGetsAOneTimeNotice() async throws {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      try PackageHandoffStore(directory: directory).save(
        .init(
          intent: .update, appPath: "/Applications/Dilated.app", preparedAt: Date(),
          helperWasApproved: true))
      func launch() async -> String? {
        let model = AppModel(
          endpoint: .init(stateDirectory: directory), power: { .init() },
          closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
          closedLidPermission: missingPermissionModel())
        defer { model.shutdown() }
        model.begin()
        for _ in 0..<200 where model.message == nil {
          try? await Task.sleep(for: .milliseconds(10))
        }
        return model.message
      }
      #expect(await launch() == AppModel.helperApprovalNotice)
      #expect(await launch() == nil)
    }

    @Test func noNoticeWhenTheSudoRuleIsAlreadyUsable() async throws {
      let directory = scratch()
      defer { try? FileManager.default.removeItem(at: directory) }
      try PackageHandoffStore(directory: directory).save(
        .init(
          intent: .update, appPath: "/Applications/Dilated.app", preparedAt: Date(),
          helperWasApproved: true))
      let permission = readyPermissionModel()
      let model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() },
        closedLid: inertClosedLid(), helperMigration: inertMigration(directory),
        closedLidPermission: permission)
      defer { model.shutdown() }
      model.begin()
      for _ in 0..<200 where permission.state == nil {
        try? await Task.sleep(for: .milliseconds(10))
      }
      #expect(permission.state == .ready)
      #expect(model.message == nil)
    }
  }
#endif
