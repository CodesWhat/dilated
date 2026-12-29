import SwiftUI

@MainActor struct DriveAliveSettingsView: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
  #endif
  @Bindable var model: AppModel
  /// Replaced in tests, so a render never lists this Mac's volumes.
  var readDrives: @Sendable () throws -> [MountedDrive] = { try NativeDriveAlive.mounted() }
  @State private var mounted: [MountedDrive] = []
  @State private var issue: String?
  @State private var primaryPaths: Set<String> = []
  @State private var refreshing = false

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(
        eyebrow: "Keep drives awake",
        footer:
          "Stop pauses this until you resume automation. It doesn't keep your Mac awake or wake it, and a drive's own power settings may still win."
      ) {
        SettingsRow(.driveAlive) {
          Toggle(SettingRow.driveAlive.title, isOn: $model.settings.driveAlive.enabled)
            .labelsHidden()
            .accessibilityHint(SettingRow.driveAlive.detail ?? "")
        }
        SettingsRow(.writeInterval) {
          Stepper(value: $model.settings.driveAlive.intervalSeconds, in: 30...3600, step: 30) {
            Text("\(model.settings.driveAlive.intervalSeconds) seconds").monospacedDigit()
          }.frame(width: 170, alignment: .trailing)
        }
        SettingsRow(.volumeDefault) {
          DesignPopup(
            title: String(localized: "When to write"),
            selection: $model.settings.driveAlive.onlyWhileAwake,
            choices: [
              .init(String(localized: "While Dilated keeps awake"), true),
              .init(String(localized: "Always while Dilated is open"), false),
            ])
        }
      }
      if let validation = model.settings.driveAlive.validationMessage {
        SettingsNote(verbatim: validation, tone: DesignPalette.danger)
      }
      if model.engine.automationPaused && model.settings.driveAlive.enabled {
        SettingsNote(text: "Paused until you choose Resume automation.")
      }
      SettingsGroup(
        eyebrow: "Volumes",
        footer:
          "Only selected, mounted volumes are written to, never removed or read-only ones. Your account must be able to write to the volume's root."
      ) {
        SettingsRow(.chooseVolumes) {
          Button("Refresh") { Task { await refresh() } }.disabled(refreshing).designColumnControl()
        }
        if let issue { SettingsNote(verbatim: issue, tone: DesignPalette.danger) }
        if mounted.isEmpty && issue == nil {
          SettingsNote(text: refreshing ? "Reading volumes…" : "No volumes available.")
        }
        let selectedDrives = mounted.filter { selected($0.volume.id) }
        let remaining = mounted.filter { !selected($0.volume.id) }
        driveRows(selectedDrives)
        ForEach(
          model.settings.driveAlive.volumes.filter { saved in
            !mounted.contains { $0.volume.id == saved.id }
          }
        ) { saved in
          SettingsRow(data: saved.name, detail: String(localized: "Not mounted. No writes.")) {
            modePicker(for: saved)
            Toggle("Use \(saved.name)", isOn: binding(for: saved)).labelsHidden()
          }
        }
        driveRows(remaining.filter { primaryPaths.contains($0.volume.path) })
        let other = remaining.filter { !primaryPaths.contains($0.volume.path) }
        if !other.isEmpty {
          DisclosureGroup("Other volumes (\(other.count))") {
            driveRows(other)
          }
        }
      }
    }.task { await refresh() }
      #if DEBUG
        .onAppear { didAppear?(self) }
      #endif
  }

  private func driveRows(_ drives: [MountedDrive]) -> some View {
    ForEach(drives, id: \.volume.path) { drive in
      SettingsRow(
        data: drive.volume.name, detail: drive.volume.path + "\n" + status(for: drive)
      ) {
        if selected(drive.volume.id) {
          modePicker(for: drive.volume)
        }
        Toggle("Use \(drive.volume.name)", isOn: binding(for: drive.volume))
          .labelsHidden().disabled(
            (drive.readOnly || ambiguous(drive.volume.id)) && !selected(drive.volume.id))
      }
    }
  }
  private func selected(_ id: String) -> Bool {
    model.settings.driveAlive.volumes.contains { $0.id == id }
  }
  private func binding(for volume: DriveAliveVolume) -> Binding<Bool> {
    Binding(
      get: { selected(volume.id) },
      set: { enabled in
        var settings = model.settings.driveAlive
        settings.volumes.removeAll { $0.id == volume.id }
        if enabled { settings.volumes.append(volume) }
        model.settings.driveAlive = settings
      })
  }
  private func modePicker(for volume: DriveAliveVolume) -> some View {
    DesignPopup(
      title: String(localized: "When to write to \(volume.name)"),
      selection: Binding(
        get: { model.settings.driveAlive.volumes.first { $0.id == volume.id }?.mode ?? .inherit },
        set: { mode in
          var settings = model.settings.driveAlive
          guard let index = settings.volumes.firstIndex(where: { $0.id == volume.id }) else {
            return
          }
          settings.volumes[index].mode = mode
          model.settings.driveAlive = settings
        }),
      choices: DriveAliveMode.allCases.map { .init($0.label, $0) })
  }
  private func ambiguous(_ id: String) -> Bool { mounted.filter { $0.volume.id == id }.count > 1 }
  private func status(for drive: MountedDrive) -> String {
    if ambiguous(drive.volume.id) {
      return String(localized: "Multiple mounts have this identity. No writes.")
    }
    if drive.readOnly { return String(localized: "Read-only. No writes.") }
    guard let saved = model.settings.driveAlive.volumes.first(where: { $0.id == drive.volume.id }),
      model.settings.driveAlive.enabled
    else { return String(localized: "Off") }
    if model.engine.automationPaused { return String(localized: "Paused") }
    if !saved.eligible(
      awake: !model.engine.holds.isEmpty,
      defaultOnlyWhileAwake: model.settings.driveAlive.onlyWhileAwake)
    {
      return String(localized: "Waiting until Dilated keeps your Mac awake")
    }
    return model.driveAlive.statuses[drive.volume.id] ?? String(localized: "Waiting")
  }
  nonisolated static func isPrimary(
    path: String, internalDisk: Bool?, removable: Bool?, local: Bool?
  ) -> Bool {
    guard path.hasPrefix("/Volumes/") || path.hasPrefix("/Network/") else { return false }
    return local == false || removable == true || internalDisk == false
  }

  private func refresh() async {
    guard !refreshing else { return }
    refreshing = true
    defer { refreshing = false }
    do {
      let read = readDrives
      let (drives, paths) = try await Task.detached(priority: .utility) {
        let drives = try read()
        let paths = drives.map(\.volume.path).filter { path in
          let values = try? URL(fileURLWithPath: path).resourceValues(forKeys: [
            .volumeIsInternalKey, .volumeIsRemovableKey, .volumeIsLocalKey,
          ])
          return Self.isPrimary(
            path: path, internalDisk: values?.volumeIsInternal,
            removable: values?.volumeIsRemovable, local: values?.volumeIsLocal)
        }
        return (drives, Set(paths))
      }.value
      guard !Task.isCancelled else { return }
      primaryPaths = paths
      mounted = drives
      issue = nil
    } catch {
      mounted = []
      issue = error.localizedDescription
    }
  }
}
