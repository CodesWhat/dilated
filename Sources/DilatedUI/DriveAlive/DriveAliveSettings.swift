import AppKit
import SwiftUI

@MainActor struct DriveAliveSettingsView: View {
  @Bindable var model: AppModel
  @State private var mounted: [MountedDrive] = []
  @State private var issue: String?
  @State private var primaryPaths: Set<String> = []
  @State private var refreshing = false

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(
        eyebrow: "KEEP DRIVES AWAKE",
        footer:
          "Stop pauses Keep Drives Awake until Resume automation. It doesn't wake a sleeping Mac or create an awake hold. A drive's own power settings may still take precedence."
      ) {
        SettingsRow(
          title: "Enable Keep Drives Awake",
          detail: "Write a few bytes to the selected volumes, then remove the temporary file."
        ) {
          Toggle("Enable Keep Drives Awake", isOn: $model.settings.driveAlive.enabled)
            .labelsHidden()
            .accessibilityHint(
              "Write a few bytes to the selected volumes, then remove the temporary file.")
        }
        SettingsRow(title: "Write interval") {
          Stepper(value: $model.settings.driveAlive.intervalSeconds, in: 30...3600, step: 30) {
            Text("\(model.settings.driveAlive.intervalSeconds) seconds").monospacedDigit()
          }.frame(width: 170, alignment: .trailing)
        }
        SettingsRow(title: "Default for volumes", detail: "Each selected volume can override this.")
        {
          Picker("When to write", selection: $model.settings.driveAlive.onlyWhileAwake) {
            Text("While Dilated keeps awake").tag(true)
            Text("Always while Dilated is open").tag(false)
          }.labelsHidden().frame(maxWidth: 260, alignment: .trailing)
        }
      }
      if let validation = model.settings.driveAlive.validationMessage {
        SettingsNote(verbatim: validation, tone: DesignPalette.danger)
      }
      if model.engine.automationPaused && model.settings.driveAlive.enabled {
        SettingsNote(text: "Paused until you choose Resume automation.")
      }
      SettingsGroup(
        eyebrow: "VOLUMES",
        footer:
          "Only selected mounted volumes are written to. Removed or read-only volumes are left alone. The volume root must be writable by your account."
      ) {
        HStack {
          Text("Choose volumes").font(DesignFont.sans(SettingsFont.body, .semibold))
          Spacer()
          Button("Refresh") { Task { await refresh() } }.disabled(refreshing)
        }
        if let issue { SettingsNote(verbatim: issue, tone: DesignPalette.danger) }
        if DownloadTargetRecord.isSandboxed {
          SettingsNote(
            text:
              "macOS only lets Dilated write to a volume you grant. Turning a volume on asks you to choose its root folder."
          )
        }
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
          SettingsRow(verbatim: saved.name, detail: "Not mounted. No writes.") {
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
  }

  private func driveRows(_ drives: [MountedDrive]) -> some View {
    ForEach(drives, id: \.volume.path) { drive in
      SettingsRow(
        verbatim: drive.volume.name,
        verbatimDetail: drive.volume.path + "\n" + status(for: drive)
      ) {
        if selected(drive.volume.id) {
          if needsGrant(drive.volume.id) {
            Button("Grant access…") { grantAccess(to: drive) }
          }
          modePicker(for: drive.volume)
        }
        Toggle("Use \(drive.volume.name)", isOn: binding(for: drive))
          .labelsHidden().disabled(
            (drive.readOnly || ambiguous(drive.volume.id)) && !selected(drive.volume.id))
      }
    }
  }
  private func selected(_ id: String) -> Bool {
    model.settings.driveAlive.volumes.contains { $0.id == id }
  }
  private func needsGrant(_ id: String) -> Bool {
    model.settings.driveAlive.volumes.first { $0.id == id }?.needsGrant() ?? false
  }
  /// Turning a mounted volume on asks for its grant in the sandboxed build.
  private func binding(for drive: MountedDrive) -> Binding<Bool> {
    let plain = binding(for: drive.volume)
    guard DownloadTargetRecord.isSandboxed else { return plain }
    return Binding(
      get: { plain.wrappedValue },
      set: { enabled in
        if enabled { grantAccess(to: drive) } else { plain.wrappedValue = false }
      })
  }
  private func grantAccess(to drive: MountedDrive) {
    let panel = NSOpenPanel()
    panel.canChooseFiles = false
    panel.canChooseDirectories = true
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: drive.volume.path, isDirectory: true)
    panel.message = String(
      localized: "Choose the root folder of \(drive.volume.name) to let Dilated write to it.")
    panel.prompt = String(localized: "Grant access")
    panel.begin { response in
      guard response == .OK, let url = panel.url else { return }
      do {
        let existing = model.settings.driveAlive.volumes.first { $0.id == drive.volume.id }
        let volume = try DriveAliveGrants().grant(
          for: drive, chosen: url, mode: existing?.mode ?? .inherit)
        var settings = model.settings.driveAlive
        settings.volumes.removeAll { $0.id == volume.id }
        settings.volumes.append(volume)
        model.settings.driveAlive = settings
        issue = nil
      } catch { issue = error.localizedDescription }
    }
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
    Picker(
      "When to write to \(volume.name)",
      selection: Binding(
        get: { model.settings.driveAlive.volumes.first { $0.id == volume.id }?.mode ?? .inherit },
        set: { mode in
          var settings = model.settings.driveAlive
          guard let index = settings.volumes.firstIndex(where: { $0.id == volume.id }) else {
            return
          }
          settings.volumes[index].mode = mode
          model.settings.driveAlive = settings
        })
    ) {
      ForEach(DriveAliveMode.allCases, id: \.rawValue) { Text(verbatim: $0.label).tag($0) }
    }.labelsHidden().fixedSize()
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
    if saved.needsGrant() { return String(localized: "Grant required. No writes.") }
    if model.engine.automationPaused { return String(localized: "Paused") }
    if !saved.eligible(
      awake: !model.engine.holds.isEmpty,
      defaultOnlyWhileAwake: model.settings.driveAlive.onlyWhileAwake)
    {
      return String(localized: "Waiting for an awake hold")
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
      let (drives, paths) = try await Task.detached(priority: .utility) {
        let drives = try NativeDriveAlive.mounted()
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
