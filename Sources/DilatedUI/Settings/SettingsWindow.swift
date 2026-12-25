// Glass window and grouped settings shell adapted from CodesWhat/Mouthtype, Scott Benson, MIT.
import AppKit
import DilatedControl
import DilatedCore
import SwiftUI

@MainActor final class SettingsWindow: NSWindowController, NSWindowDelegate {
  private let model: AppModel
  private let hosting: NSHostingView<SettingsContent>
  let navigation = SettingsNavigation()
  private var glass: NSGlassEffectView?
  private var solid: Bool?
  private var accessibilityObserver: NSObjectProtocol?
  var onClose: (() -> Void)?

  init(model: AppModel) {
    self.model = model
    hosting = NSHostingView(
      rootView: SettingsContent(model: model, solid: false, navigation: navigation) {})
    hosting.sizingOptions = []
    let window = SettingsNSWindow(
      contentRect: NSRect(origin: .zero, size: SettingsTheme.windowSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.title = String(localized: "Dilated Settings")
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    super.init(window: window)
    window.delegate = self
    applyContent(solid: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame.size
    let minimum = SettingsTheme.fitted(SettingsTheme.minimumSize, visible: visible)
    window.contentMinSize = minimum
    window.setContentSize(
      model.isolatedForUISmoke
        ? minimum : SettingsTheme.fitted(SettingsTheme.windowSize, visible: visible))
    window.center()
    accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil,
      queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated {
        self?.applyContent(
          solid: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
      }
    }
  }
  required init?(coder: NSCoder) { nil }
  var hostingViewForTesting: NSView { hosting }
  func applyContent(solid: Bool) {
    guard let window, solid != self.solid else { return }
    self.solid = solid
    hosting.rootView = SettingsContent(model: model, solid: solid, navigation: navigation) {
      [weak self] in self?.close()
    }
    if solid {
      glass?.contentView = nil
      window.backgroundColor = .windowBackgroundColor
      window.contentView = hosting
    } else {
      window.backgroundColor = .clear
      let glass = self.glass ?? NSGlassEffectView()
      self.glass = glass
      window.contentView = glass
      glass.contentView = hosting
    }
  }
  func dismissSheetForPackage(_ request: ControlRequest, response: ControlResponse) {
    guard response.ok, request.action == .prepareUpdate || request.action == .prepareUninstall,
      let window
    else { return }
    dismissSheets(of: window)
    if NSApp.modalWindow != nil { NSApp.abortModal() }
  }
  /// Unsaved sheet drafts are dropped. A quit must not be held up by one.
  func dismissSheetsForQuit() {
    guard let window, window.attachedSheet != nil else { return }
    dismissSheets(of: window)
  }
  private func dismissSheets(of window: NSWindow) {
    navigation.dismissSheets()
    // Tearing a sheet down this way skips its onDisappear, which is what normally clears this.
    model.shortcutRecording = false
    Self.endSheets(of: window, depth: 0)
  }
  /// Ends the deepest sheet first, then forces it off screen if AppKit still lists it. Bounded by
  /// depth and by one pass per sheet, so it can't loop.
  private static func endSheets(of window: NSWindow, depth: Int) {
    guard depth < 8, let sheet = window.attachedSheet else { return }
    endSheets(of: sheet, depth: depth + 1)
    window.endSheet(sheet, returnCode: .cancel)
    if window.attachedSheet === sheet { sheet.orderOut(nil) }
  }

  func present() {
    navigation.didPresent()
    model.settingsWindowOpen = true
    showWindow(nil)
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }
  func present(page: SettingsPage) {
    navigation.show(page)
    present()
  }
  func windowWillClose(_ notification: Notification) {
    model.settingsWindowOpen = false
    if !model.settings.onboardingComplete { model.settings.onboardingComplete = true }
    onClose?()
  }
  func stop() {
    if let accessibilityObserver {
      NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
    }
    accessibilityObserver = nil
  }
}

final class SettingsNSWindow: NSWindow {
  /// Logout ends the app without going through the Quit command, and a sheet would veto it.
  override func beginSheet(
    _ sheetWindow: NSWindow,
    completionHandler handler: ((NSApplication.ModalResponse) -> Void)? = nil
  ) {
    sheetWindow.preventsApplicationTerminationWhenModal = false
    super.beginSheet(sheetWindow, completionHandler: handler)
  }
  override func performKeyEquivalent(with event: NSEvent) -> Bool {
    if event.type == .keyDown,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
      event.charactersIgnoringModifiers?.lowercased() == "w"
    {
      performClose(nil)
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

enum SettingsPage: String, CaseIterable, Identifiable {
  case overview = "Overview"
  case inspector = "Why Awake"
  case statistics = "History"
  case general = "General"
  case menuBar = "Menu Bar"
  case keepAwake = "Keep Awake"
  case safety = "Battery & Safety"
  case closedLid = "Closed Lid"
  case hotKeys = "Keyboard Shortcuts"
  case notifications = "Notifications & Sounds"
  case triggers = "Triggers"
  case driveAlive = "Keep Drives Awake"
  case automation = "Automation"
  case advanced = "Advanced"
  case about = "About"
  var title: LocalizedStringResource {
    switch self {
    case .overview: "Overview"
    case .inspector: "Why Awake"
    case .statistics: "History"
    case .general: "General"
    case .menuBar: "Menu Bar"
    case .keepAwake: "Keep Awake"
    case .safety: "Battery & Safety"
    case .closedLid: "Closed Lid"
    case .hotKeys: "Keyboard Shortcuts"
    case .notifications: "Notifications & Sounds"
    case .triggers: "Triggers"
    case .driveAlive: "Keep Drives Awake"
    case .automation: "Automation"
    case .advanced: "Advanced"
    case .about: "About"
    }
  }
  var section: String? {
    switch self {
    case .overview: String(localized: "Activity")
    case .general: String(localized: "Preferences")
    case .triggers: String(localized: "Automation")
    case .advanced: String(localized: "Support")
    default: nil
    }
  }
  var sidebarTitle: String {
    self == .notifications ? String(localized: "Notifications") : String(localized: title)
  }
  var id: String { rawValue }
  var symbol: String {
    switch self {
    case .overview: "eye"
    case .general: "gearshape"
    case .menuBar: "menubar.rectangle"
    case .keepAwake: "sun.max"
    case .safety: "battery.50percent"
    case .closedLid: "laptopcomputer"
    case .hotKeys: "command"
    case .triggers: "switch.2"
    case .driveAlive: "externaldrive"
    case .notifications: "bell"
    case .inspector: "list.bullet.rectangle"
    case .statistics: "chart.bar"
    case .automation: "terminal"
    case .advanced: "wrench.and.screwdriver"
    case .about: "info.circle"
    }
  }
  var detail: String {
    switch self {
    case .overview: String(localized: "What's keeping your Mac awake, and why.")
    case .general: String(localized: "Make Dilated fit how you work.")
    case .menuBar: String(localized: "A small sign that your Mac is staying awake.")
    case .keepAwake: String(localized: "Choose what happens when you start keeping awake.")
    case .safety: String(localized: "Set limits for battery use, heat and Low Power Mode.")
    case .closedLid:
      String(localized: "Keep work running with the lid shut, within your safety limits.")
    case .hotKeys: String(localized: "Assign shortcuts to your awake controls.")
    case .triggers: String(localized: "Keep awake while your conditions match.")
    case .driveAlive: String(localized: "Keep selected drives active with small periodic writes.")
    case .notifications: String(localized: "Choose when Dilated speaks up.")
    case .inspector: String(localized: "See the processes asking macOS to stay awake.")
    case .statistics: String(localized: "Recent awake reasons, end causes and local totals.")
    case .automation: String(localized: "Keep work alive from scripts and agents.")
    case .advanced: String(localized: "Inspect the current state and export diagnostics.")
    case .about: String(localized: "Version, license and links.")
    }
  }
}

/// A page's SwiftUI identity. Bumping `epoch` rebuilds the page, which drops every sheet it presented.
struct PageIdentity: Hashable {
  let page: SettingsPage?
  let epoch: Int
}

/// Carries a requested Settings page to the view, so callers can open a page while the window is already showing.
@MainActor @Observable final class SettingsNavigation {
  var requested: SettingsPage?
  private(set) var sheetEpoch = 0
  private(set) var presentationEpoch = 0
  func didPresent() { presentationEpoch += 1 }
  /// `NSWindow.endSheet` leaves the SwiftUI presentation state set, so SwiftUI puts the sheet back.
  /// Rebuilding the page is what actually clears that state.
  func dismissSheets() { sheetEpoch += 1 }
  func show(_ page: SettingsPage) { requested = page }
}

@MainActor struct SettingsContent: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
  #endif
  @Bindable var model: AppModel
  var solid = false
  var navigation = SettingsNavigation()
  var close: () -> Void = {}
  var inspector: () -> AwakeInspectorModel = { AwakeInspectorModel() }
  @State private var page: SettingsPage? = .overview
  @FocusState private var focusedPage: SettingsPage?
  @State private var presets = ""
  @State private var presetsLoaded = false
  @FocusState private var presetsFocused: Bool
  @State private var confirmSettingsReset = false
  @State private var recoveryError: String?
  @State private var recoveryNote: String?
  @State private var confirmFullReset = false
  @State private var exportedReport: URL?
  @State private var advancedNote: String?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion

  var body: some View {
    HStack(spacing: 0) {
      VStack(alignment: .leading, spacing: 12) {
        HStack(spacing: 10) {
          if let eyes = Glyph.bugEyes.image(frame: Glyph.bugEyes.stillFrame) {
            Image(nsImage: eyes).resizable().interpolation(.none)
              .frame(width: 36, height: 34).accessibilityHidden(true)
          }
          Text(verbatim: "dilated").font(DesignFont.wordmark(SettingsFont.wordmark)).fixedSize()
        }
        .foregroundStyle(DesignPalette.sideSelection)
        .padding(.horizontal, 22).padding(.top, 8)
        sidebar
        Spacer(minLength: 0).frame(height: 14)
      }
      .frame(width: SettingsTheme.sidebarWidth).background(DesignSidebarBackground(solid: solid))
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
          if !model.settings.onboardingComplete, model.settingsRecoveryIssue == nil,
            (page ?? .overview) == .overview
          {
            welcome
          }
          VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: String(localized: (page ?? .overview).title).uppercased()).font(
              DesignFont.heading(SettingsFont.title)
            )
            .accessibilityAddTraits(.isHeader).accessibilityIdentifier(
              "pane." + (page ?? .overview).rawValue)
            Text(verbatim: (page ?? .overview).detail)
              .font(DesignFont.sans(SettingsFont.headerDescription))
              .foregroundStyle(DesignPalette.ink2).fixedSize(horizontal: false, vertical: true)
          }
          if model.settingsRecoveryIssue != nil {
            settingsRecovery
          } else {
            if let recoveryNote {
              Text(verbatim: recoveryNote).textSelection(.enabled).fixedSize(
                horizontal: false, vertical: true)
            }
            if let attention = model.attention {
              Text(verbatim: attention).fixedSize(horizontal: false, vertical: true)
                .padding(SettingsTheme.rowPaddingHorizontal)
                .frame(maxWidth: .infinity, alignment: .leading).settingsSurface()
            }
            pageContent
          }
        }
        .frame(maxWidth: SettingsTheme.contentMaxWidth, alignment: .leading)
        .padding(.horizontal, SettingsTheme.pageMargin).padding(.top, 20)
        .padding(.bottom, SettingsTheme.pageMargin)
        .frame(maxWidth: .infinity)
      }.background(DesignPalette.bg).id(PageIdentity(page: page, epoch: navigation.sheetEpoch))
    }
    .font(DesignFont.sans(SettingsFont.body)).foregroundStyle(DesignPalette.ink).tint(
      SettingsTheme.control
    )
    .toggleStyle(EdgedCheckboxStyle())
    .frame(
      minWidth: SettingsTheme.minimumSize.width, minHeight: SettingsTheme.minimumSize.height
    )
    .onChange(of: navigation.requested) { _, _ in applyRequestedPage() }
    .onAppear {
      applyRequestedPage()
      if !presetsLoaded {
        presets = AppModel.presetsText(model.settings.presets)
        presetsLoaded = true
      }
      #if DEBUG
        didAppear?(self)
      #endif
    }
    .onChange(of: model.settings.presets) { _, saved in
      if !presetsFocused { presets = AppModel.presetsText(saved) }
    }
    .onChange(of: presetsFocused) { _, focused in
      guard !focused else { return }
      if presets != AppModel.presetsText(model.settings.presets) {
        commitPresets()
      } else {
        model.clearPresetsError()
      }
    }
  }
  private var sidebar: some View {
    ScrollViewReader { reader in
      ScrollView {
        VStack(spacing: 2) {
          ForEach(SettingsPage.allCases) { item in
            if let section = item.section {
              Text(verbatim: section.uppercased())
                .font(DesignFont.sans(SettingsFont.sidebarSection, .semibold)).foregroundStyle(
                  DesignPalette.ink2
                )
                .frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12).padding(
                  .top, 8
                )
                .accessibilityAddTraits(.isHeader)
            }
            Button {
              page = item
              focusedPage = item
            } label: {
              HStack(spacing: 10) {
                Image(systemName: item.symbol)
                  .font(.system(size: SettingsTheme.sidebarIconSize))
                  .frame(width: SettingsTheme.sidebarIconColumn).accessibilityHidden(true)
                Text(verbatim: item.sidebarTitle).font(
                  DesignFont.sans(SettingsFont.sidebarItem, .semibold))
                Spacer(minLength: 0)
              }
              .padding(.horizontal, 10).padding(.vertical, 4)
              .frame(minHeight: SettingsTheme.sidebarRowMinHeight)
              .foregroundStyle(page == item ? Color.primary : DesignPalette.sideInk)
              .background(
                page == item ? Color.primary.opacity(0.10) : .clear,
                in: RoundedRectangle(cornerRadius: SettingsTheme.cornerRadius)
              )
              .overlay {
                RoundedRectangle(cornerRadius: SettingsTheme.cornerRadius)
                  .strokeBorder(
                    focusedPage == item
                      ? Color.primary.opacity(0.75) : .clear, lineWidth: 1)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain).focusable(true, interactions: [.activate, .edit])
            .focusEffectDisabled()
            .help(item.detail)
            .focused($focusedPage, equals: item)
            .accessibilityLabel(String(localized: item.title))
            .accessibilityIdentifier("settings." + item.rawValue)
            .id(item)
            .accessibilityAddTraits(page == item ? .isSelected : [])
          }
        }.padding(.horizontal, 12)
          .onMoveCommand { direction in
            guard direction == .up || direction == .down else { return }
            let pages = SettingsPage.allCases
            let index = pages.firstIndex(of: focusedPage ?? page ?? .overview) ?? 0
            let next = pages[
              max(0, min(pages.count - 1, index + (direction == .down ? 1 : -1)))]
            page = next
            focusedPage = next
          }
      }.onChange(of: page, initial: true) { _, selected in
        if let selected { reader.scrollTo(selected) }
      }
    }
  }
  private func applyRequestedPage() {
    guard let requested = navigation.requested else { return }
    page = requested
    focusedPage = requested
    navigation.requested = nil
  }
  private var settingsRecovery: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Settings couldn't be read").font(DesignFont.heading(SettingsFont.sheetTitle))
      Text(
        "No saved timers were restored. Holds and automation stay off until you recover settings, so unreadable battery and safety preferences can't be bypassed."
      ).fixedSize(horizontal: false, vertical: true)
      Text(verbatim: model.settingsRecoveryIssue ?? "").foregroundStyle(DesignPalette.ink2)
        .fixedSize(horizontal: false, vertical: true)
      if let message = model.message, model.messageOrigin != .settingsLoad {
        Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
      }
      Text(
        "Reset saves a private copy of the unreadable file and restores defaults. Triggers and history are kept. Automation stays paused until you resume it."
      ).fixedSize(horizontal: false, vertical: true)
      if let recoveryError {
        Text(verbatim: recoveryError).fixedSize(horizontal: false, vertical: true)
      }
      Button("Reset unreadable settings…") { confirmSettingsReset = true }
        .buttonStyle(.borderedProminent).controlSize(.large)
        .alert("Reset unreadable settings?", isPresented: $confirmSettingsReset) {
          Button("Reset settings", role: .destructive) {
            do {
              let backup = try model.resetUnreadableSettings()
              recoveryError = nil
              recoveryNote = String(
                localized:
                  "Settings reset. Automation is paused. Previous settings: \(backup.path)")
            } catch { recoveryError = error.localizedDescription }
          }
          Button("Cancel", role: .cancel) {}
        } message: {
          Text(
            "Your previous file will be saved privately before defaults are written. Saved timers won't restart. Review Battery & Safety before starting another hold."
          )
        }
    }.padding(20).frame(maxWidth: .infinity, alignment: .leading).settingsSurface()
  }
  private var welcome: some View {
    FirstRunCard(model: model, navigation: navigation, close: close)
  }
  @ViewBuilder private var pageContent: some View {
    switch page ?? .overview {
    case .overview: OverviewSettings(model: model, navigation: navigation)
    case .general: GeneralSettings(model: model, navigation: navigation)
    case .menuBar: MenuBarSettings(model: model)
    case .keepAwake: keepAwake
    case .safety: SafetySettings(model: model, navigation: navigation)
    case .closedLid: ClosedLidSettings(model: model)
    case .hotKeys: ShortcutsSettings(model: model) { focusedPage = .hotKeys }
    case .triggers: TriggersSettings(model: model)
    case .driveAlive: DriveAliveSettingsView(model: model)
    case .notifications: FeedbackSettingsView(model: model)
    case .inspector:
      AwakeInspectorView(
        reasons: model.engine.holds.map(\.displayLabel), inspector: inspector()
      )
      .id(navigation.presentationEpoch)
    case .statistics: HistorySettings(model: model)
    case .automation: AutomationSettings(model: model)
    case .advanced: advanced
    case .about: AboutSettings(model: model)
    }
  }
  /// The presets plus the current default when it isn't one of them (an imported or older
  /// default can sit outside the presets), so the picker always has a row to select.
  private var defaultDurationChoices: [Int] {
    let current = model.settings.defaultMinutes
    guard current > 0, !model.settings.presets.contains(current) else {
      return model.settings.presets
    }
    return (model.settings.presets + [current]).sorted()
  }
  /// Unlike `minutesTitle`, larger numbers keep their digit grouping.
  static func defaultDurationTitle(_ minutes: Int) -> String {
    minutes == 1 ? minutesTitle(minutes) : String(localized: "\(minutes) minutes")
  }
  private var keepAwake: some View {
    VStack(spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "DEFAULTS") {
        SettingsRow(title: "Keep awake for") {
          Picker("Default duration", selection: $model.settings.defaultMinutes) {
            Text("Indefinitely").tag(0)
            ForEach(defaultDurationChoices, id: \.self) {
              Text(Self.defaultDurationTitle($0)).tag($0)
            }
          }.labelsHidden().fixedSize()
        }
        SettingsRow(
          title: "Duration presets",
          detail: "Minutes, separated by commas. Saved when you press Return or leave the field."
        ) {
          TextField("15, 30, 60", text: $presets).frame(width: 180)
            .focused($presetsFocused)
            .onSubmit(commitPresets)
        }
        if let values = AppModel.presetValues(presets) {
          let titles = values.map(AwakeMenu.durationTitle).joined(separator: "  ·  ")
          SettingsNote(verbatim: String(localized: "Menu · \(titles)"))
        } else if presetsLoaded {
          SettingsNote(verbatim: AppModel.presetsError, tone: DesignPalette.danger)
        }
      }
      #if !MAS_CHANNEL
        SettingsGroup(eyebrow: "POINTER") {
          SettingsRow(
            title: "Mouse jiggler",
            detail: model.engine.holds.isEmpty
              ? "Start a hold first. Requires Accessibility access."
              : "After a minute of inactivity, move the pointer one pixel and back. This can delay automatic lock. Turns off when the last hold ends."
          ) {
            Toggle(
              "Mouse jiggler",
              isOn: Binding(
                get: { model.mouseJigglerEnabled }, set: { model.setMouseJiggler($0) }
              )
            ).labelsHidden().disabled(model.engine.holds.isEmpty)
          }
        }
      #endif
      SettingsGroup(eyebrow: "DISPLAY & SCREEN SAVER") {
        SettingsRow(
          title: "Allow display sleep", detail: "Your Mac keeps working while the screen sleeps."
        ) {
          Toggle("Allow display sleep", isOn: $model.settings.allowDisplaySleep).labelsHidden()
            .accessibilityHint("Your Mac keeps working while the screen sleeps.")
        }
        SettingsRow(
          title: "Start screen saver while keeping awake",
          detail:
            "Starts it once when you've been idle this long and a hold keeps the display awake."
        ) {
          Toggle(
            "Start screen saver while keeping awake", isOn: $model.settings.screenSaverAfterIdle
          )
          .labelsHidden()
          .accessibilityHint(
            "Starts the screen saver once when you've been idle this long and a hold keeps the display awake."
          )
        }
        SettingsRow(title: "Screen saver after") {
          Picker("Screen saver after", selection: $model.settings.screenSaverIdleMinutes) {
            ForEach(ScreenSaverIdle.choices, id: \.self) {
              Text(
                $0 == 60 ? "1 hour idle" : $0 == 1 ? "\($0) minute idle" : "\($0) minutes idle"
              ).tag($0)
            }
          }.labelsHidden().fixedSize().disabled(!model.settings.screenSaverAfterIdle)
        }
        SettingsRow(
          title: "Lock when the screen saver starts",
          detail:
            "The Mac locks when the screen saver starts if \"Require password after screen saver begins or display is turned off\" is on and set to Immediately in System Settings > Lock Screen."
        ) {
          Button("Open Lock Screen settings") {
            if let url = URL(string: ScreenSaverController.lockScreenSettingsURL) {
              NSWorkspace.shared.open(url)
            }
          }
        }
      }
    }
  }
  private func commitPresets() {
    if model.applyPresets(text: presets) {
      presets = AppModel.presetsText(model.settings.presets)
    }
  }
  private var advanced: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      diagnosticsGroup
      resetGroup
    }
  }
  private var diagnosticsGroup: some View {
    SettingsGroup(eyebrow: "DIAGNOSTICS") {
      SettingsRow(title: "Active power assertions") {
        Text(verbatim: model.nativeAssertionTypes.sorted().joined(separator: ", ")).font(
          DesignFont.mono(SettingsFont.detail)
        )
        .textSelection(.enabled)
      }
      SettingsRow(title: "Power source") {
        Text(model.engine.power.onBattery ? "Battery" : "Power adapter")
      }
      SettingsRow(title: "Battery") {
        Text(
          verbatim: model.engine.power.batteryPercent.map { "\($0)%" }
            ?? String(localized: "Not available"))
      }
      SettingsRow(
        title: "Export diagnostics",
        detail:
          "Saves one JSON file for a bug report: version, macOS, settings, trigger names and status, closed-lid state, recent history and this session's log. Home folders are shortened to ~, agent holds show only the agent name, and hook commands are never included. Hold labels and trigger names you typed are kept, so review the file before sharing."
      ) {
        if let exportedReport {
          Button("Show in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([exportedReport])
          }
        }
        Button("Export…", action: exportDiagnostics)
      }
    }
  }
  private var resetGroup: some View {
    SettingsGroup(eyebrow: "RESET") {
      SettingsRow(
        title: "Reset preferences",
        detail:
          "Saves a private copy of your current settings, then restores defaults. Running holds, triggers and history are kept, and nothing new starts. If closed-lid mode is on, it's turned off first."
      ) {
        Button("Reset preferences…") { confirmFullReset = true }
          .alert("Reset preferences?", isPresented: $confirmFullReset) {
            Button("Reset settings", role: .destructive) {
              Task {
                do {
                  let backup = try await model.resetAllSettings()
                  advancedNote = String(
                    localized: "Settings reset. Previous settings: \(backup.path)")
                } catch { advancedNote = error.localizedDescription }
              }
            }
            Button("Cancel", role: .cancel) {}
          } message: {
            let closedLid =
              model.resetEndsClosedLid
              ? String(
                localized:
                  "Closed-lid mode is on. Resetting turns it off, so closing the lid will sleep the Mac. The session keeps running. "
              ) : ""
            let saved = String(
              localized:
                "Your current settings are saved privately first. Running holds, triggers and history are kept. Review Battery & Safety afterwards."
            )
            Text(verbatim: closedLid + saved)
          }
      }
      if let advancedNote {
        Text(verbatim: advancedNote).textSelection(.enabled).fixedSize(
          horizontal: false, vertical: true
        )
      }
    }
  }
  private func exportDiagnostics() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "Dilated-diagnostics.json"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
      // The unified log can take a moment to read, so it stays off the main actor.
      let lines = await Task.detached(priority: .userInitiated) {
        Result { try DiagnosticsLog.currentProcess() }
      }.value
      do {
        let report = model.diagnosticsExport(log: { try lines.get() })
        try report.encoded().write(to: url, options: .atomic)
        exportedReport = url
      } catch { model.message = error.localizedDescription }
    }
  }
}
