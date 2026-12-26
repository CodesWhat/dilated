import AppKit
import DilatedControl
import DilatedCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor struct TriggersSettings: View {
  @Bindable var model: AppModel
  @State private var editing: TriggerRule?
  @State private var confirmingRestore = false
  @State private var restoreError: String?

  @State private var deleting: TriggerRule?

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      PageHeader(page: .triggers) { addMenu }
      if let recovery = model.triggerRecovery {
        SettingsGroup(eyebrow: "Restore") {
          SettingsRow(.restoreTriggers) {
            Button("Restore last good…") { confirmingRestore = true }
          }
          if let restoreError {
            Text(verbatim: restoreError).foregroundStyle(DesignPalette.danger).fixedSize(
              horizontal: false, vertical: true)
          }
        }
        .alert("Restore automation rules?", isPresented: $confirmingRestore) {
          Button("Restore") {
            do {
              try model.restoreTriggerBackup(confirmed: true)
              restoreError = nil
            } catch { restoreError = error.localizedDescription }
          }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text(verbatim: recovery.confirmation)
        }
      }
      if model.engine.automationPaused { automationRow }
      if !model.triggerRules.isEmpty {
        VStack(spacing: 0) { ForEach(model.triggerRules) { rule in row(rule) } }
      }
      if model.triggerRules.isEmpty {
        SettingsNote(text: "Try a schedule to keep your Mac awake on weekdays during work hours.")
      }
      // The two switches for all triggers sit together under the list.
      VStack(alignment: .leading, spacing: 4) {
        SettingsRow(.enableTriggers) {
          Toggle(SettingRow.enableTriggers.title, isOn: $model.settings.triggersEnabled)
            .labelsHidden()
        }
        .listRow()
        if !model.engine.automationPaused {
          Button(ShortcutAction.stop.label) { model.stopAll() }
            .help(SettingRow.automationState.detail ?? "")
            .accessibilityHint(SettingRow.automationState.detail ?? "")
            .settingAnchor(.automationState)
        }
      }
      SettingsNote(text: "Every condition has to match. Triggers can't wake a sleeping Mac.")
      if model.triggerRules.contains(where: \.closedLid) {
        SettingsNote(
          text:
            "Turn closed lid on for a trigger again after Dilated restarts, Stop or a safety stop."
        )
      }
    }
    .sheet(item: $editing) { rule in
      TriggerRuleEditor(rule: rule) { edited in
        try model.saveEditedTrigger(edited)
      } remove: {
        model.removeTrigger(id: rule.id)
      }
    }
    .confirmationDialog(
      "Delete this trigger?",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      presenting: deleting
    ) { rule in
      Button("Delete trigger", role: .destructive) { model.removeTrigger(id: rule.id) }
      Button("Cancel", role: .cancel) {}
    } message: { rule in
      Text(verbatim: rule.name)
    }
  }

  private var automationRow: some View {
    SettingsRow(
      .automationState, title: String(localized: "Automation paused"),
      detail: String(
        localized: "Resume to let triggers, links and agents keep your Mac awake again.")
    ) {
      Button("Resume automation") { model.resumeAutomation() }.designColumnControl()
    }
    .listRow()
  }

  private var addMenu: some View {
    Menu {
      ForEach(TriggerKind.offered, id: \.rawValue) { kind in
        Button(String(localized: kind.title)) {
          editing = Self.newRule(kind.initial)
        }
      }
      #if !MAS_CHANNEL
        Menu("Agent preset…") {
          ForEach([AgentHookTool.claude, .codex, .opencode], id: \.rawValue) { tool in
            Button(String(localized: "\(tool.title) CLI")) {
              editing = AgentPreset.rule(process: tool.rawValue)
            }
          }
        }
      #endif
    } label: {
      Label("Add trigger", systemImage: "plus")
    }
    .menuStyle(.button).buttonStyle(.designPrimary).menuIndicator(.hidden).fixedSize()
  }

  /// What the trigger is doing, when that isn't the ordinary waiting or keeping awake.
  private func status(_ rule: TriggerRule, holding: Bool) -> String? {
    if model.engine.automationPaused { return String(localized: "Automation paused") }
    guard let status = model.triggerStatuses[rule.id] else { return nil }
    let ordinary = [
      String(localized: "Waiting for conditions"), String(localized: "Off"),
      String(localized: "Keeping awake"),
    ]
    return ordinary.contains(status) ? nil : status
  }

  private func row(_ rule: TriggerRule) -> some View {
    let holding = model.isTriggerHolding(rule.id)
    return VStack(alignment: .leading, spacing: 8) {
      HStack(spacing: 16) {
        VStack(alignment: .leading, spacing: 2) {
          Text(verbatim: rule.name).font(DesignFont.sans(SettingsFont.triggerName, .semibold))
            .fixedSize(horizontal: false, vertical: true)
          Text(verbatim: rule.sentence()).secondaryText()
          if let status = status(rule, holding: holding) {
            Text(verbatim: status).secondaryText()
          }
          if rule.focusControlled && rule.enabled {
            Text("Enabled by the current Focus filter").secondaryText()
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        if holding {
          HStack(spacing: 8) {
            StatusDot()
            Text("Awake now").font(DesignFont.sans(SettingsFont.control, .medium)).fixedSize()
          }
          .accessibilityElement(children: .combine)
        }
        more(rule)
        Toggle(
          "Enable \(rule.name)",
          isOn: Binding(
            get: { rule.enabled }, set: { value in change(rule.id) { $0.enabled = value } }
          )
        ).labelsHidden()
      }
      if rule.closedLid { TriggerClosedLidControls(model: model, rule: rule) }
    }
    .listRow(height: 88)
  }

  private func more(_ rule: TriggerRule) -> some View {
    Menu {
      Button("Edit") { editing = rule }
      Menu("Pause") {
        Button("5 minutes") {
          change(rule.id) { $0.pausedUntil = Date().addingTimeInterval(300) }
        }
        Button("1 hour") {
          change(rule.id) { $0.pausedUntil = Date().addingTimeInterval(3600) }
        }
        Button("Until tomorrow") {
          change(rule.id) {
            $0.pausedUntil = Calendar.current.date(
              byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))
          }
        }
        Button("Resume this trigger") { model.resumeTrigger(id: rule.id) }
        Button("Turn off") { change(rule.id) { $0.enabled = false } }
      }
      if rule.closedLid {
        let controls = TriggerClosedLidControls(model: model, rule: rule)
        Button(controls.title) { controls.toggle() }.disabled(controls.blocked)
      }
      Divider()
      Button("Delete trigger…", role: .destructive) { deleting = rule }
    } label: {
      Image(systemName: "ellipsis")
    }
    .menuStyle(.button).buttonStyle(.designQuiet).menuIndicator(.hidden).fixedSize()
    .accessibilityLabel("More for \(rule.name)")
  }
  static func newRule(_ criterion: TriggerCriterion) -> TriggerRule {
    // Only a starting name, which the user can edit.
    var rule = TriggerRule(name: String(localized: "New trigger"), criteria: [criterion])
    if criterion.needsLoadDwell { rule.dwellSeconds = 30 }
    return rule
  }

  private func change(_ id: UUID, _ update: (inout TriggerRule) -> Void) {
    do { try model.updateTrigger(id: id, update) } catch {
      model.message = error.localizedDescription
    }
  }
}

@MainActor struct TriggerClosedLidControls: View {
  @Bindable var model: AppModel
  var rule: TriggerRule
  private var armed: Bool { model.armedClosedLidTriggers.contains(rule.id) }
  var title: String {
    armed ? String(localized: "Turn off closed lid") : String(localized: "Turn on closed lid")
  }
  var blocked: Bool {
    !armed
      && (!rule.enabled || !model.settings.triggersEnabled
        || model.engine.automationPaused || model.armingClosedLidTrigger != nil
        || model.closedLid.busy || model.closedLidPermission.busy)
  }
  func toggle() {
    let disarm = armed
    Task {
      do {
        if disarm {
          try await model.disarmClosedLidTrigger(id: rule.id)
        } else {
          try await model.armClosedLidTrigger(id: rule.id)
        }
      } catch {
        model.message = error.localizedDescription
        model.onChange?()
      }
    }
  }
  var body: some View {
    SettingsRow(
      .armClosedLid,
      title: armed
        ? String(localized: "Closed lid is on for this trigger")
        : String(localized: "Closed lid is off for this trigger")
    ) {
      Button(title, action: toggle).disabled(blocked).designColumnControl()
    }
  }
}

@MainActor struct TriggerRuleEditor: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
    var criterionDidAppear: ((any View) -> Void)?
    var cardDidResize: ((TriggerCriteriaRows.Row.ID, CGFloat) -> Void)?
  #endif
  @State var rule: TriggerRule
  @State private var criteria: TriggerCriteriaRows
  var save: (TriggerRule) throws -> Void
  var remove: () -> Void
  @State private var error: String?
  @State private var confirmingDelete = false
  @Environment(\.dismiss) private var dismiss

  init(
    rule: TriggerRule, save: @escaping (TriggerRule) throws -> Void,
    remove: @escaping () -> Void
  ) {
    _rule = State(initialValue: rule)
    _criteria = State(initialValue: TriggerCriteriaRows(rule.criteria))
    self.save = save
    self.remove = remove
  }

  /// The name a preset starts with, while it still has the preset's two conditions.
  private var isAgentPreset: Bool {
    ["claude", "codex", "opencode"].contains {
      rule.name == AgentPreset.rule(process: $0).name
    }
  }

  @ViewBuilder private func criterionEditor(_ criterion: Binding<TriggerCriterion>) -> some View {
    #if DEBUG
      TriggerCriterionEditor(didAppear: criterionDidAppear, criterion: criterion)
    #else
      TriggerCriterionEditor(criterion: criterion)
    #endif
  }

  @ViewBuilder private func conditionCard(_ row: Binding<TriggerCriteriaRows.Row>) -> some View {
    let card = VStack(alignment: .leading, spacing: 10) {
      criterionEditor(row.value.inner)
      Toggle("Match when this isn't true", isOn: row.value.negated)
      if row.wrappedValue.value.isNegated {
        Text("If Dilated can't check this condition, the trigger doesn't match.")
          .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2).fixedSize(
            horizontal: false, vertical: true)
      }
      Button("Remove condition") { criteria.remove(id: row.wrappedValue.id) }
        .accessibilityLabel("Remove condition: \(row.wrappedValue.value.summary)")
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16).settingsSurface()
    #if DEBUG
      card.onGeometryChange(for: CGFloat.self) {
        $0.size.width
      } action: {
        cardDidResize?(row.wrappedValue.id, $0)
      }
    #else
      card
    #endif
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text("Edit trigger").font(DesignFont.heading(SettingsFont.sheetTitle))
      TextField("Name", text: $rule.name).designField()
      SettingsNote(text: "All conditions must match.")
      #if !MAS_CHANNEL
        if isAgentPreset {
          SettingsNote(
            text:
              "Agent presets combine a CLI process name with total Mac CPU load. Other work can raise that load while the agent is idle. Older npm installs of Claude Code may run as node, so the claude preset will not match. Matching node includes other Node.js processes. Review the conditions before saving; Stop still pauses automation."
          )
        }
      #endif
      ScrollView {
        VStack(alignment: .leading, spacing: 16) {
          ForEach($criteria.rows) { $row in conditionCard($row) }
          Menu("Add condition") {
            ForEach(TriggerKind.offered, id: \.rawValue) { kind in
              Button(String(localized: kind.title)) { criteria.append(kind.initial) }
            }
          }.fixedSize()
            .disabled(!criteria.canAdd)
          Toggle("Keep the display awake", isOn: $rule.displayAwake)
          Toggle("Work with the lid closed", isOn: $rule.closedLid)
          if rule.closedLid {
            Text(
              "Save, then turn on closed lid for this trigger. Stop, restarting Dilated, safety stops and edits turn it off."
            )
            .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
            .fixedSize(horizontal: false, vertical: true)
          }
          Toggle("Override Low Power Mode for this trigger", isOn: $rule.lowPowerOverride)
          HStack {
            Text("Dwell before starting (seconds)")
            Spacer()
            TextField("Dwell", value: $rule.dwellSeconds, format: .number).designField()
              .frame(width: 80)
          }
          HStack {
            Text("Grace before ending (seconds)")
            Spacer()
            TextField("Grace", value: $rule.graceSeconds, format: .number).designField()
              .frame(width: 80)
          }
          Text(
            "Battery and closed-lid safety limits still apply. Stop prevents this trigger from restarting until Resume automation."
          )
          .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2).fixedSize(
            horizontal: false, vertical: true)
        }
      }
      if let error {
        Text(verbatim: error).foregroundStyle(DesignPalette.danger).fixedSize(
          horizontal: false, vertical: true)
      }
      HStack {
        Button("Delete trigger…", role: .destructive) { confirmingDelete = true }
          .confirmationDialog("Delete this trigger?", isPresented: $confirmingDelete) {
            Button("Delete trigger", role: .destructive) {
              remove()
              dismiss()
            }
            Button("Cancel", role: .cancel) {}
          } message: {
            Text(verbatim: rule.name)
          }
        Spacer()
        Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
        Button("Save") {
          do {
            var edited = rule
            edited.criteria = criteria.values
            try save(edited)
            dismiss()
          } catch { self.error = error.localizedDescription }
        }.buttonStyle(.designPrimary).keyboardShortcut(.defaultAction)
      }
    }
    .onChange(of: criteria.values) { old, new in
      rule.criteria = new
      let hadLoad = old.contains(where: \.needsLoadDwell)
      let hasLoad = new.contains(where: \.needsLoadDwell)
      if hasLoad && !hadLoad && rule.dwellSeconds == 0 { rule.dwellSeconds = 30 }
    }
    .designSheet().frame(width: 600, height: 600)
    #if DEBUG
      .onAppear { didAppear?(self) }
    #endif
  }
}

extension TriggerCriterion {
  /// The condition under the toggle. Replacing it keeps the toggle's state.
  var inner: TriggerCriterion {
    get { base }
    set { self = isNegated ? .not(newValue.base) : newValue }
  }
  var negated: Bool {
    get { isNegated }
    set { self = newValue ? .not(base) : base }
  }
  fileprivate var needsLoadDwell: Bool {
    switch base {
    case .cpu, .networkThroughput, .diskThroughput: true
    default: false
    }
  }
}

enum TriggerKind: String, CaseIterable {
  case application = "Application"
  case process = "Process"
  case schedule = "Schedule"
  case power = "Power source"
  case processInstance = "Specific process"
  case mirrored = "Display mirroring"
  case battery = "Battery level"
  case displays = "Displays"
  case network = "IP address or subnet"
  case gateway = "Gateway"
  case dns = "DNS server"
  case wifi = "Wi-Fi network"
  case volume = "Mounted volume"
  case audioOutput = "Audio output"
  case usb = "USB device"
  case bluetooth = "Paired Bluetooth device"
  case cpu = "CPU load"
  case networkThroughput = "Network throughput"
  case diskThroughput = "Disk throughput"
  case idle = "Idle time"
  case mediaInUse = "Camera or microphone in use"
  case audioPlaying = "Audio is playing"
  case remoteSession = "Remote session"
  case calendarEvent = "Calendar event"
  /// The kinds the picker lists. The public process list call returns nothing in the Mac App Store sandbox, so that build
  /// offers neither process kind.
  static var offered: [TriggerKind] {
    #if MAS_CHANNEL
      allCases.filter { $0 != .process && $0 != .processInstance }
    #else
      allCases
    #endif
  }
  var title: LocalizedStringResource {
    switch self {
    case .application: "Application"
    case .process: "Process"
    case .schedule: "Schedule"
    case .power: "Power source"
    case .processInstance: "Specific process"
    case .mirrored: "Display mirroring"
    case .battery: "Battery level"
    case .displays: "Displays"
    case .network: "IP address or subnet"
    case .gateway: "Gateway"
    case .dns: "DNS server"
    case .wifi: "Wi-Fi network"
    case .volume: "Mounted volume"
    case .audioOutput: "Audio output"
    case .usb: "USB device"
    case .bluetooth: "Paired Bluetooth device"
    case .cpu: "CPU load"
    case .networkThroughput: "Network throughput"
    case .diskThroughput: "Disk throughput"
    case .idle: "Idle time"
    case .mediaInUse: "Camera or microphone in use"
    case .audioPlaying: "Audio is playing"
    case .remoteSession: "Remote session"
    case .calendarEvent: "Calendar event"
    }
  }
  var initial: TriggerCriterion {
    switch self {
    case .application: .application(bundleID: "", frontmostOnly: false)
    case .process: .process(name: "")
    case .processInstance: .processInstance(.init(pid: 0, startedAtMicroseconds: 0))
    case .mirrored: .mirrored(true)
    case .schedule: .schedule(.init(weekdays: [2, 3, 4, 5, 6], startMinute: 540, endMinute: 1020))
    case .power: .power(onBattery: false)
    case .battery: .battery(minimum: 20, maximum: 100)
    case .displays: .displays(minimum: 1, maximum: 32, externalOnly: true)
    case .network: .network(address: "")
    case .gateway: .gateway(address: "")
    case .dns: .dns(address: "")
    case .wifi: .wifi(ssid: Data())
    case .volume: .volume(path: "")
    case .audioOutput: .audioOutput(uid: "", name: "")
    case .usb: .usb(device: .init(vendorID: 0, productID: 0), name: "")
    case .bluetooth: .bluetooth(device: nil, name: "")
    case .cpu: .cpu(percent: 20, atLeast: true)
    case .networkThroughput: .networkThroughput(kilobytesPerSecond: 100, atLeast: true)
    case .diskThroughput: .diskThroughput(kilobytesPerSecond: 1_000, atLeast: true)
    case .idle: .idle(seconds: 300, atLeast: false)
    case .mediaInUse: .mediaInUse(source: .either)
    case .audioPlaying: .audioPlaying
    case .remoteSession: .remoteSession(kind: .either)
    case .calendarEvent: .calendarEvent(leadMinutes: 5, trailMinutes: 0, includeAllDay: false)
    }
  }
}

@MainActor private struct TriggerCriterionEditor: View {
  #if DEBUG
    var didAppear: ((any View) -> Void)?
  #endif
  @Binding var criterion: TriggerCriterion
  #if !MAS_CHANNEL
    @State private var processes: [NativeProcess] = []
  #endif
  @State private var audioOutputs: [NativeAudioOutput] = []
  @State private var usbDevices: [NativeUSBDevice] = []
  private var kind: TriggerKind { Self.kind(of: criterion) }
  private static func kind(of criterion: TriggerCriterion) -> TriggerKind {
    switch criterion {
    case .not(let inner): kind(of: inner)
    case .application: .application
    case .process: .process
    case .processInstance: .processInstance
    case .mirrored: .mirrored
    case .schedule: .schedule
    case .power: .power
    case .battery: .battery
    case .displays: .displays
    case .network: .network
    case .gateway: .gateway
    case .dns: .dns
    case .wifi: .wifi
    case .volume: .volume
    case .audioOutput: .audioOutput
    case .usb: .usb
    case .bluetooth: .bluetooth
    case .cpu: .cpu
    case .networkThroughput: .networkThroughput
    case .diskThroughput: .diskThroughput
    case .idle: .idle
    case .mediaInUse: .mediaInUse
    case .audioPlaying: .audioPlaying
    case .remoteSession: .remoteSession
    case .calendarEvent: .calendarEvent
    }
  }
  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("Condition", selection: Binding(get: { kind }, set: { criterion = $0.initial })) {
        ForEach(TriggerKind.offered, id: \.self) {
          Text(verbatim: String(localized: $0.title)).tag($0)
        }
      }
      switch criterion {
      case .application(let bundleID, let frontmostOnly):
        HStack {
          TextField(
            "Bundle identifier",
            text: Binding(
              get: { bundleID },
              set: { criterion = .application(bundleID: $0, frontmostOnly: frontmostOnly) }))
          Button("Choose app…") { chooseApplication(frontmostOnly: frontmostOnly) }
        }
        Toggle(
          "Only while frontmost",
          isOn: Binding(
            get: { frontmostOnly },
            set: { criterion = .application(bundleID: bundleID, frontmostOnly: $0) }))
      #if MAS_CHANNEL
        case .process, .processInstance:
          Text("Process conditions aren't available in the Mac App Store version.")
            .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
      #else
        case .process(let name):
          TextField(
            "Executable name or full path",
            text: Binding(get: { name }, set: { criterion = .process(name: $0) }))
          Text(
            "Exact name, such as make, or a full executable path. Ends when the last matching process exits."
          )
          .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
        case .processInstance(let identity):
          Picker(
            "Process",
            selection: Binding(get: { identity }, set: { criterion = .processInstance($0) })
          ) {
            if !processes.contains(where: { $0.identity == identity }) {
              Text(identity.pid == 0 ? "Choose a process" : "PID \(identity.pid) (ended)").tag(
                identity)
            }
            ForEach(processes) { process in
              Text("\(process.name) (\(process.id))").tag(process.identity)
            }
          }
          Button("Refresh processes") {
            processes = ProcessCatalog.pickerList()
          }
          Text("Tracks this process instance. A future process with the same PID won't match.")
            .font(DesignFont.sans(SettingsFont.detail))
            .foregroundStyle(DesignPalette.ink2)
            .onAppear { processes = ProcessCatalog.pickerList() }
      #endif
      // The card binds this editor to the inner condition, so there's no `not` to draw.
      case .not:
        EmptyView()
      case .mirrored(let mirrored):
        Toggle(
          "Displays are mirrored",
          isOn: Binding(get: { mirrored }, set: { criterion = .mirrored($0) }))
      case .power(let onBattery):
        Picker(
          "Source",
          selection: Binding(get: { onBattery }, set: { criterion = .power(onBattery: $0) })
        ) {
          Text("Power adapter").tag(false)
          Text("Battery").tag(true)
        }
      case .battery(let minimum, let maximum):
        Stepper(
          "At least \(minimum)%",
          value: Binding(
            get: { minimum }, set: { criterion = .battery(minimum: $0, maximum: max($0, maximum)) }),
          in: 0...100)
        Stepper(
          "At most \(maximum)%",
          value: Binding(
            get: { maximum }, set: { criterion = .battery(minimum: min(minimum, $0), maximum: $0) }),
          in: 0...100)
      case .displays(let minimum, let maximum, let externalOnly):
        Stepper(
          "At least \(minimum)",
          value: Binding(
            get: { minimum },
            set: {
              criterion = .displays(
                minimum: $0, maximum: max($0, maximum), externalOnly: externalOnly)
            }), in: 0...32)
        Stepper(
          "At most \(maximum)",
          value: Binding(
            get: { maximum },
            set: {
              criterion = .displays(
                minimum: min(minimum, $0), maximum: $0, externalOnly: externalOnly)
            }), in: 0...32)
        Toggle(
          "Ignore built-in display",
          isOn: Binding(
            get: { externalOnly },
            set: { criterion = .displays(minimum: minimum, maximum: maximum, externalOnly: $0) }))
      case .volume(let path):
        TextField(
          "Mount path", text: Binding(get: { path }, set: { criterion = .volume(path: $0) }))
        Menu("Choose mounted volume") {
          let paths = NativeActivityInputs.mountedVolumes()?.sorted() ?? []
          if paths.isEmpty { Text("No mounted volumes available") }
          ForEach(paths, id: \.self) { path in
            Button(path) { criterion = .volume(path: path) }
          }
        }
        Text(
          "Matches the exact mount path, including a disk image or network volume. Doesn't read or write its files."
        ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
      case .audioOutput(let uid, let name):
        Picker(
          "Sound output",
          selection: Binding(
            get: { uid },
            set: { selected in
              if let output = audioOutputs.first(where: { $0.uid == selected }) {
                criterion = .audioOutput(uid: output.uid, name: output.name)
              }
            })
        ) {
          if !audioOutputs.contains(where: { $0.uid == uid }) {
            Text(uid.isEmpty ? "Choose an output" : "\(name) (unavailable)").tag(uid)
          }
          ForEach(audioOutputs) { output in Text(verbatim: output.name).tag(output.uid) }
        }
        Button("Refresh outputs") { audioOutputs = AudioOutputCatalog.read() ?? [] }
        Text("Matches the Mac’s selected sound output. It doesn’t require audio to be playing.")
          .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
          .onAppear { audioOutputs = AudioOutputCatalog.read() ?? [] }
      case .usb(let device, let name):
        Picker(
          "USB device",
          selection: Binding(
            get: { device },
            set: { selected in
              if let connected = usbDevices.first(where: { $0.identity == selected }) {
                criterion = .usb(device: connected.identity, name: connected.name)
              }
            })
        ) {
          if !usbDevices.contains(where: { $0.identity == device }) {
            Text(device.isValid ? "\(name) (not connected)" : "Choose a USB device").tag(device)
          }
          ForEach(usbDevices) { connected in Text(verbatim: connected.label).tag(connected.identity)
          }
        }
        Button("Refresh devices") { usbDevices = USBDeviceCatalog.read() ?? [] }
        Text(
          device.serialNumber == nil
            ? "Without a serial number, this matches any connected device of the same model."
            : "Matches this device by its serial number, including after reconnecting to another port."
        ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
          .onAppear { usbDevices = USBDeviceCatalog.read() ?? [] }
      case .cpu(let percent, let atLeast):
        Picker(
          "CPU load",
          selection: Binding(
            get: { atLeast }, set: { criterion = .cpu(percent: percent, atLeast: $0) })
        ) {
          Text("At least").tag(true)
          Text("At most").tag(false)
        }
        Stepper(
          "\(percent)%",
          value: Binding(
            get: { percent }, set: { criterion = .cpu(percent: $0, atLeast: atLeast) }), in: 0...100
        )
        Text(
          "System-wide CPU use, sampled every five seconds. Use 30 seconds of dwell to avoid short spikes."
        ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
      case .networkThroughput(let kilobytes, let atLeast):
        throughputEditor(
          "Network throughput", kilobytes: kilobytes, atLeast: atLeast,
          help:
            "Combined received and sent bytes on active non-loopback interfaces. 1 KB = 1,000 bytes. VPN traffic may count on both tunnel and physical interfaces. Sampled every five seconds; use dwell and grace to filter bursts."
        ) { .networkThroughput(kilobytesPerSecond: $0, atLeast: $1) }
      case .diskThroughput(let kilobytes, let atLeast):
        throughputEditor(
          "Disk throughput", kilobytes: kilobytes, atLeast: atLeast,
          help:
            "Combined read and write bytes across block devices, including other apps. Virtual devices may also count on their backing drive. 1 KB = 1,000 bytes. Sampled every five seconds; use dwell and grace to filter bursts."
        ) { .diskThroughput(kilobytesPerSecond: $0, atLeast: $1) }
      case .idle(let seconds, let atLeast):
        Picker(
          "Idle time",
          selection: Binding(
            get: { atLeast }, set: { criterion = .idle(seconds: seconds, atLeast: $0) })
        ) {
          Text("At least").tag(true)
          Text("At most").tag(false)
        }
        HStack {
          Text("Minutes since last input")
          TextField(
            "Minutes",
            value: Binding(
              get: { seconds / 60 }, set: { criterion = .idle(seconds: $0 * 60, atLeast: atLeast) }),
            format: .number
          ).frame(width: 100)
        }
        Text(
          "Quartz session idle time, checked every five seconds. This reads elapsed time without recording input or changing presence."
        ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
      case .mediaInUse(let source):
        Picker(
          "Watch",
          selection: Binding(
            get: { source }, set: { criterion = .mediaInUse(source: $0) })
        ) {
          Text("Camera or microphone").tag(MediaSource.either)
          Text("Camera").tag(MediaSource.camera)
          Text("Microphone").tag(MediaSource.microphone)
        }
        Text(
          "Matches while any app is using the camera or an input device, such as during a call. Playing audio doesn't count. This reads on/off state only and never opens the camera or microphone."
        ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
      case .audioPlaying:
        Text(
          "Matches while another app has sound output open, which some keep while paused or silent. A grace delay covers gaps between songs."
        ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
      case .remoteSession(let watched):
        Picker(
          "Watch",
          selection: Binding(
            get: { watched }, set: { criterion = .remoteSession(kind: $0) })
        ) {
          Text("SSH or Screen Sharing").tag(RemoteSessionKind.either)
          Text("SSH").tag(RemoteSessionKind.ssh)
          Text("Screen Sharing").tag(RemoteSessionKind.screenSharing)
        }
        Text(
          "Matches while someone is connected to this Mac, checked every five seconds. Dilated sees that a session exists, not who connected or what they do."
        ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
      case .calendarEvent(let lead, let trail, let includeAllDay):
        CalendarConditionEditor(criterion: $criterion, lead: lead, trail: trail, all: includeAllDay)
      case .schedule(let schedule):
        scheduleEditor(schedule)
      case .wifi(let ssid):
        WiFiConditionEditor(
          ssid: Binding(get: { ssid }, set: { criterion = .wifi(ssid: $0) }))
      case .bluetooth(let device, let name):
        BluetoothConditionEditor(device: device, name: name) { selected in
          criterion = .bluetooth(device: selected.id, name: selected.name)
        }
      case .network(let address), .gateway(let address), .dns(let address):
        TextField(
          "IPv4, IPv6 or CIDR range",
          text: Binding(
            get: { address },
            set: { value in
              switch kind {
              case .gateway: criterion = .gateway(address: value)
              case .dns: criterion = .dns(address: value)
              default: criterion = .network(address: value)
              }
            }))
        Text("Uses network configuration without Location permission.").font(
          DesignFont.sans(SettingsFont.detail)
        )
        .foregroundStyle(DesignPalette.ink2)
      }
    }
    #if DEBUG
      .onAppear { didAppear?(self) }
    #endif
  }
  private func throughputEditor(
    _ title: LocalizedStringResource, kilobytes: Int, atLeast: Bool, help: LocalizedStringResource,
    make: @escaping (Int, Bool) -> TriggerCriterion
  ) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker(
        String(localized: title),
        selection: Binding(get: { atLeast }, set: { criterion = make(kilobytes, $0) })
      ) {
        Text("At least").tag(true)
        Text("At most").tag(false)
      }
      HStack {
        TextField(
          "KB/s", value: Binding(get: { kilobytes }, set: { criterion = make($0, atLeast) }),
          format: .number.grouping(.never)
        ).frame(width: 120).accessibilityLabel("\(String(localized: title)) in KB/s")
        Text("KB/s")
      }
      Text(verbatim: String(localized: help)).font(DesignFont.sans(SettingsFont.detail))
        .foregroundStyle(DesignPalette.ink2)
    }
  }
  private func scheduleEditor(_ schedule: WeeklySchedule) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      WeeklyScheduleGrid(
        schedule: Binding(get: { schedule }, set: { criterion = .schedule($0) }))
      HStack {
        ForEach(1...7, id: \.self) { day in
          Toggle(
            Calendar.current.shortWeekdaySymbols[day - 1],
            isOn: Binding(
              get: { schedule.weekdays.contains(day) },
              set: { selected in
                var edited = schedule
                if selected { edited.weekdays.insert(day) } else { edited.weekdays.remove(day) }
                criterion = .schedule(edited)
              }
            )
          ).toggleStyle(.button)
        }
      }
      DatePicker(
        "From", selection: minuteBinding(schedule, start: true), displayedComponents: .hourAndMinute
      )
      DatePicker(
        "Until", selection: minuteBinding(schedule, start: false),
        displayedComponents: .hourAndMinute)
      Text("Overnight windows finish the following day. Equal times mean the whole selected day.")
        .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
    }
  }
  private func minuteBinding(_ schedule: WeeklySchedule, start: Bool) -> Binding<Date> {
    Binding(
      get: {
        let minute = start ? schedule.startMinute : schedule.endMinute
        return Calendar.current.date(
          bySettingHour: minute / 60, minute: minute % 60, second: 0, of: Date()) ?? Date()
      },
      set: { date in
        var edited = schedule
        let minute =
          Calendar.current.component(.hour, from: date) * 60
          + Calendar.current.component(.minute, from: date)
        if start { edited.startMinute = minute } else { edited.endMinute = minute }
        criterion = .schedule(edited)
      })
  }
  private func chooseApplication(frontmostOnly: Bool) {
    let panel = NSOpenPanel()
    panel.allowedContentTypes = [.applicationBundle]
    panel.allowsMultipleSelection = false
    panel.directoryURL = URL(fileURLWithPath: "/Applications")
    guard panel.runModal() == .OK, let url = panel.url, let id = Bundle(url: url)?.bundleIdentifier
    else { return }
    criterion = .application(bundleID: id, frontmostOnly: frontmostOnly)
  }
}

extension TriggerCriterion {
  /// Numbers go in as strings so a large one isn't digit grouped.
  var summary: String {
    switch self {
    case .not(let inner): String(localized: "Not: \(inner.summary)")
    case .application(let bundleID, let frontmost):
      frontmost
        ? String(localized: "\(bundleID) is frontmost")
        : String(localized: "\(bundleID) is running")
    case .process(let name): String(localized: "\(name) is running")
    case .processInstance(let identity):
      String(localized: "Process \(String(identity.pid)) is running")
    case .mirrored(let mirrored):
      mirrored
        ? String(localized: "Displays are mirrored")
        : String(localized: "Displays are not mirrored")
    case .schedule(let schedule): Self.scheduleSummary(schedule)
    case .power(let onBattery):
      onBattery
        ? String(localized: "On battery") : String(localized: "Power adapter connected")
    case .battery(let minimum, let maximum):
      String(localized: "Battery \(String(minimum))–\(String(maximum))%")
    case .displays(let minimum, let maximum, let external):
      external
        ? String(localized: "\(String(minimum))–\(String(maximum)) external displays")
        : String(localized: "\(String(minimum))–\(String(maximum)) displays")
    case .network(let address): String(localized: "IP address in \(address)")
    case .gateway(let address): String(localized: "Gateway in \(address)")
    case .dns(let address): String(localized: "DNS server in \(address)")
    case .wifi(let ssid): String(localized: "Wi-Fi network is \(WiFiSSID.label(ssid))")
    case .volume(let path): String(localized: "Volume mounted at \(path)")
    case .audioOutput(_, let name): String(localized: "Sound output is \(name)")
    case .usb(let device, let name):
      device.serialNumber == nil
        ? String(localized: "USB connected: \(name) (any matching model)")
        : String(localized: "USB connected: \(name)")
    case .bluetooth(_, let name): String(localized: "Paired Bluetooth connected: \(name)")
    case .cpu(let percent, let atLeast):
      atLeast
        ? String(localized: "CPU use at least \(String(percent))%")
        : String(localized: "CPU use at most \(String(percent))%")
    case .networkThroughput(let kilobytes, let atLeast):
      atLeast
        ? String(localized: "Network at least \(String(kilobytes)) KB/s")
        : String(localized: "Network at most \(String(kilobytes)) KB/s")
    case .diskThroughput(let kilobytes, let atLeast):
      atLeast
        ? String(localized: "Disk at least \(String(kilobytes)) KB/s")
        : String(localized: "Disk at most \(String(kilobytes)) KB/s")
    case .idle(60, true): String(localized: "Idle at least 1 minute")
    case .idle(60, false): String(localized: "Idle at most 1 minute")
    case .idle(let seconds, let atLeast):
      atLeast
        ? String(localized: "Idle at least \((seconds / 60).formatted()) minutes")
        : String(localized: "Idle at most \((seconds / 60).formatted()) minutes")
    case .mediaInUse(let source):
      switch source {
      case .either: String(localized: "Camera or microphone in use")
      case .camera: String(localized: "Camera in use")
      case .microphone: String(localized: "Microphone in use")
      }
    case .audioPlaying: String(localized: "Audio is playing")
    case .remoteSession(let kind):
      switch kind {
      case .either: String(localized: "SSH or Screen Sharing session")
      case .ssh: String(localized: "SSH session")
      case .screenSharing: String(localized: "Screen Sharing session")
      }
    case .calendarEvent(let lead, let trail, _):
      Self.calendarSummary(lead: lead, trail: trail)
    }
  }
  private static func scheduleSummary(_ schedule: WeeklySchedule) -> String {
    let days = schedule.weekdays.sorted().map { Calendar.current.shortWeekdaySymbols[$0 - 1] }
      .joined(separator: ", ")
    return String(
      localized:
        "Schedule: \(days) · \(time(schedule.startMinute))–\(time(schedule.endMinute))")
  }
  private static func calendarSummary(lead: Int, trail: Int) -> String {
    var parts: [String] = []
    if lead != 0 { parts.append(String(localized: "\(String(lead)) min before")) }
    if trail != 0 { parts.append(String(localized: "\(String(trail)) min after")) }
    let extra = parts.joined(separator: ", ")
    return extra.isEmpty
      ? String(localized: "During a calendar event")
      : String(localized: "During a calendar event (\(extra))")
  }
  private static func time(_ minute: Int) -> String {
    String(format: "%02d:%02d", minute / 60, minute % 60)
  }
}
