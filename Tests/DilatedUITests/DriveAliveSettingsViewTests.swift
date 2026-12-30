import AppKit
import DilatedCore
import Foundation
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor struct DriveAliveSettingsViewTests {
    @Test func turningADriveOnAndOffChangesOnlyThatVolume() async throws {
      let page = try await DrivePage(drives: [drive("Alpha"), drive("Beta")])
      defer { page.close() }
      try page.toggle("Alpha").tap()
      #expect(page.saved == [volume("Alpha")])
      try page.toggle("Beta").tap()
      #expect(page.saved == [volume("Alpha"), volume("Beta")])
      #expect(try page.toggle("Alpha").isOn())
      try page.toggle("Alpha").tap()
      #expect(page.saved == [volume("Beta")])
      #expect(try !page.toggle("Alpha").isOn())
    }

    @Test func changingWhenToWriteChangesOnlyThatDrivesMode() async throws {
      let page = try await DrivePage(
        drives: [drive("Alpha"), drive("Beta")], selected: [volume("Alpha"), volume("Beta")])
      defer { page.close() }
      try page.mode("Beta").select(value: DriveAliveMode.always)
      #expect(page.saved == [volume("Alpha"), volume("Beta", mode: .always)])
      try page.mode("Beta").select(value: DriveAliveMode.awakeOnly)
      #expect(page.saved == [volume("Alpha"), volume("Beta", mode: .awakeOnly)])
    }

    @Test func aReadOnlyDriveCannotBeTurnedOnButASelectedOneCanBeTurnedOff() async throws {
      let page = try await DrivePage(
        drives: [drive("Locked", readOnly: true), drive("Kept", readOnly: true)],
        selected: [volume("Kept")])
      defer { page.close() }
      #expect(try page.toggle("Locked").isDisabled())
      #expect(try page.texts().contains(detail("Locked", "Read-only. No writes.")))
      #expect(try page.texts().contains(detail("Kept", "Read-only. No writes.")))
      #expect(try !page.toggle("Kept").isDisabled())
      try page.toggle("Kept").tap()
      #expect(page.saved.isEmpty)
      #expect(try page.toggle("Kept").isDisabled())
    }

    @Test func aSharedIdentityCannotBeTurnedOnButASelectedOneCanBeTurnedOff() async throws {
      let twins = [drive("TwinA", id: "uuid:twin"), drive("TwinB", id: "uuid:twin")]
      let ambiguous = "Multiple mounts have this identity. No writes."
      let unselected = try await DrivePage(drives: twins)
      defer { unselected.close() }
      #expect(try unselected.toggle("TwinA").isDisabled())
      #expect(try unselected.toggle("TwinB").isDisabled())
      #expect(try unselected.texts().contains(detail("TwinA", ambiguous)))
      #expect(try unselected.texts().contains(detail("TwinB", ambiguous)))

      let selected = try await DrivePage(
        drives: twins, selected: [volume("TwinA", id: "uuid:twin")])
      defer { selected.close() }
      #expect(try selected.texts().contains(detail("TwinA", ambiguous)))
      #expect(try !selected.toggle("TwinA").isDisabled())
      try selected.toggle("TwinA").tap()
      #expect(selected.saved.isEmpty)
      #expect(try selected.toggle("TwinA").isDisabled())
    }

    @Test func aDriveIsOffUntilItIsSelectedAndTheFeatureIsOn() async throws {
      let off = try await DrivePage(
        drives: [drive("Alpha"), drive("Beta")], selected: [volume("Alpha")], enabled: false)
      defer { off.close() }
      #expect(try off.texts().contains(detail("Alpha", "Off")))
      let on = try await DrivePage(drives: [drive("Alpha")])
      defer { on.close() }
      #expect(try on.texts().contains(detail("Alpha", "Off")))
    }

    @Test func aSelectedDriveWaitsForAwakeThenShowsPaused() async throws {
      let page = try await DrivePage(drives: [drive("Alpha")], selected: [volume("Alpha")])
      defer { page.close() }
      let note = "Paused until you choose Resume automation."
      #expect(
        try page.texts().contains(
          detail("Alpha", "Waiting until Dilated keeps your Mac awake")))
      #expect(try !page.texts().contains(note))
      page.model.stopAll()
      #expect(try page.texts().contains(detail("Alpha", "Paused")))
      #expect(try page.texts().contains(note))
      page.model.settings.driveAlive.enabled = false
      #expect(try !page.texts().contains(note))
      #expect(page.writes.isEmpty)
    }

    @Test func aDriveShowsWaitingThenTheResultOfItsWrite() async throws {
      for (failure, expected) in [(nil, "Active"), ("Fake drive refused.", "Fake drive refused.")] {
        let page = try await DrivePage(
          drives: [drive("Alpha")], selected: [volume("Alpha", mode: .always)], enabled: false,
          failure: failure, holdsWrite: true)
        defer { page.close() }
        page.model.settings.driveAlive.enabled = true
        #expect(try page.texts().contains(detail("Alpha", "Waiting")))
        try await stallTolerantWait { page.isWriting }
        #expect(page.writes == ["uuid:fake-Alpha"])
        page.finishWrite()
        try await stallTolerantWait { page.model.driveAlive.statuses["uuid:fake-Alpha"] != nil }
        #expect(try page.texts().contains(detail("Alpha", expected)))
      }
    }

    @Test func aSavedDriveThatIsNotMountedCanBeRemoved() async throws {
      let page = try await DrivePage(
        drives: [drive("Alpha")], selected: [volume("Alpha"), volume("Gone")])
      defer { page.close() }
      #expect(try page.texts().contains("Not mounted. No writes."))
      #expect(try page.toggle("Gone").isOn())
      try page.mode("Gone").select(value: DriveAliveMode.always)
      #expect(page.saved == [volume("Alpha"), volume("Gone", mode: .always)])
      try page.toggle("Gone").tap()
      #expect(page.saved == [volume("Alpha")])
      #expect(try !page.texts().contains("Not mounted. No writes."))
      #expect(throws: (any Error).self) { try page.toggle("Gone") }
    }

    @Test func unselectedDrivesAreGroupedUnderOtherVolumesWithTheirCount() async throws {
      let page = try await DrivePage(
        drives: [drive("Alpha"), drive("Beta"), drive("Gamma")], selected: [volume("Alpha")])
      defer { page.close() }
      let group = try page.view().inspect().find(ViewType.DisclosureGroup.self)
      #expect(try group.labelView().text().string() == "Other volumes (2)")
      let grouped = group.findAll(ViewType.Toggle.self).compactMap {
        try? $0.labelView().text().string()
      }
      #expect(Set(grouped) == ["Use Beta", "Use Gamma"])
    }

    @Test func aFailedReadShowsItsErrorAndRefreshRecovers() async throws {
      let reads = Reads([.failure(FakeReadError()), .success([drive("Alpha")])])
      let page = try await DrivePage(reads: reads)
      defer { page.close() }
      #expect(try page.texts().contains("Couldn't list the fake drives."))
      #expect(throws: (any Error).self) { try page.toggle("Alpha") }
      #expect(try !page.texts().contains("No volumes available."))
      try page.view().inspect().find(button: "Refresh").tap()
      try await stallTolerantWait { (try? page.toggle("Alpha")) != nil }
      #expect(try !page.texts().contains("Couldn't list the fake drives."))
      #expect(try page.texts().contains(detail("Alpha", "Off")))
    }

    @Test func anEmptyListSaysThereAreNoVolumes() async throws {
      let page = try await DrivePage(drives: [])
      defer { page.close() }
      #expect(try page.texts().contains("No volumes available."))
    }

    @Test func aSavedIntervalOutOfRangeShowsWhyNothingIsWritten() async throws {
      let message = "Choose a drive write interval from 30 seconds to 1 hour."
      let page = try await DrivePage(
        drives: [drive("Alpha")], selected: [volume("Alpha", mode: .always)], savedInterval: 10)
      defer { page.close() }
      #expect(try page.texts().contains(message))
      page.model.settings.driveAlive.intervalSeconds = 60
      #expect(try !page.texts().contains(message))
    }
  }

  private func volume(_ name: String, id: String? = nil, mode: DriveAliveMode = .inherit)
    -> DriveAliveVolume
  {
    // Nothing is mounted at these paths, and the writer is a fake.
    .init(
      id: id ?? "uuid:fake-\(name)", name: name, path: "/Volumes/DilatedFake-\(name)", mode: mode)
  }

  private func drive(_ name: String, id: String? = nil, readOnly: Bool = false) -> MountedDrive {
    MountedDrive(volume: volume(name, id: id), readOnly: readOnly, device0: 0, device1: 0)
  }

  private func detail(_ name: String, _ status: String) -> String {
    "/Volumes/DilatedFake-\(name)\n\(status)"
  }

  private struct FakeReadError: LocalizedError {
    var errorDescription: String? { "Couldn't list the fake drives." }
  }

  /// Answers each listing with the next result, then repeats the last one.
  private final class Reads: @unchecked Sendable {
    private let lock = NSLock()
    private var results: [Result<[MountedDrive], any Error>]
    private var count = 0
    var finished: Int { lock.withLock { count } }
    init(_ results: [Result<[MountedDrive], any Error>]) { self.results = results }
    func next() throws -> [MountedDrive] {
      try lock.withLock {
        count += 1
        return try (results.count > 1 ? results.removeFirst() : results[0]).get()
      }
    }
  }

  @MainActor private final class DrivePage {
    private final class Box { var value: DriveAliveSettingsView? }
    let model: AppModel
    private let directory: URL
    private let host: NSHostingView<DriveAliveSettingsView>
    private let box = Box()
    private(set) var writes: [String] = []
    private var held: CheckedContinuation<Void, Never>?
    var isWriting: Bool { held != nil }
    var saved: [DriveAliveVolume] { model.settings.driveAlive.volumes }

    convenience init(
      drives: [MountedDrive], selected: [DriveAliveVolume] = [], enabled: Bool = true,
      savedInterval: Int? = nil, failure: String? = nil, holdsWrite: Bool = false
    ) async throws {
      try await self.init(
        reads: Reads([.success(drives)]), selected: selected, enabled: enabled,
        savedInterval: savedInterval, failure: failure, holdsWrite: holdsWrite)
    }

    init(
      reads: Reads, selected: [DriveAliveVolume] = [], enabled: Bool = true,
      savedInterval: Int? = nil, failure: String? = nil, holdsWrite: Bool = false
    ) async throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      var settings = AppSettings()
      settings.driveAlive.enabled = enabled
      settings.driveAlive.volumes = selected
      if let savedInterval { settings.driveAlive.intervalSeconds = savedInterval }
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      try JSONEncoder().encode(settings).write(
        to: directory.appendingPathComponent("settings.json"))
      model = AppModel(
        endpoint: .init(stateDirectory: directory), power: { .init() },
        closedLid: inertClosedLid(), closedLidPermission: missingPermissionModel())
      var view = DriveAliveSettingsView(model: model, readDrives: { try reads.next() })
      let box = box
      view.didAppear = { box.value = $0 }
      host = NSHostingView(rootView: view)
      // Replaced before anything configures it, so the native writer is never reachable.
      model.driveAlive = DriveAliveController(
        pulse: { [weak self] volume in
          self?.writes.append(volume.id)
          if holdsWrite { await withCheckedContinuation { self?.held = $0 } }
          if let failure { throw DriveAliveError(failure) }
        },
        schedule: { _, _ in {} })
      host.frame = NSRect(x: 0, y: 0, width: 760, height: 900)
      host.layoutSubtreeIfNeeded()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      try await stallTolerantWait {
        guard reads.finished > 0, let shown = box.value else { return false }
        let strings = (try? shown.inspect().findAll(ViewType.Text.self))?.compactMap {
          try? $0.string()
        }
        return strings?.contains("Reading volumes…") == false
          && (try? shown.inspect().find(button: "Refresh").isDisabled()) == false
      }
    }

    func view() throws -> DriveAliveSettingsView { try #require(box.value) }
    func texts() throws -> [String] {
      try view().inspect().findAll(ViewType.Text.self).map { try $0.string() }
    }
    func toggle(_ name: String) throws -> InspectableView<ViewType.Toggle> {
      try view().inspect().find(ViewType.Toggle.self) {
        try $0.labelView().text().string() == "Use \(name)"
      }
    }
    func mode(_ name: String) throws -> InspectableView<ViewType.Picker> {
      try view().inspect().find(ViewType.Menu.self) {
        try $0.accessibilityLabel().string() == "When to write to \(name)"
      }.find(ViewType.Picker.self)
    }
    func finishWrite() {
      held?.resume()
      held = nil
    }
    func close() {
      model.shutdown()
      finishWrite()
      try? FileManager.default.removeItem(at: directory)
    }
  }
#endif
