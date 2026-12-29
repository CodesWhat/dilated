// Window and settings shell adapted from CodesWhat/Mouthtype, Scott Benson, MIT.
import AppKit
import DilatedControl
import DilatedCore
import SwiftUI

@MainActor final class SettingsWindow: NSWindowController, NSWindowDelegate {
  private let model: AppModel
  private let hosting: NSHostingView<SettingsContent>
  let navigation = SettingsNavigation()
  var onClose: (() -> Void)?
  private var presented = false

  /// `prepare` lets a render replace what the content reads from this Mac before it is first drawn.
  init(model: AppModel, prepare: (inout SettingsContent) -> Void = { _ in }) {
    self.model = model
    var content = SettingsContent(model: model, navigation: navigation)
    prepare(&content)
    hosting = NSHostingView(rootView: content)
    hosting.sizingOptions = []
    let window = SettingsNSWindow(
      contentRect: NSRect(origin: .zero, size: SettingsTheme.windowSize),
      styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
      backing: .buffered, defer: false)
    window.title = String(localized: "Dilated Settings")
    window.titlebarAppearsTransparent = true
    window.titleVisibility = .hidden
    window.isReleasedWhenClosed = false
    window.backgroundColor = DesignPalette.NS.bg
    super.init(window: window)
    window.delegate = self
    window.openSettings = { [weak self] in
      guard let self, navigation.pane == nil else { return }
      present(page: .general)
    }
    window.contentView = hosting
    let visible = (window.screen ?? NSScreen.main)?.visibleFrame.size
    let minimum = SettingsTheme.fitted(SettingsTheme.minimumSize, visible: visible)
    window.contentMinSize = minimum
    window.setContentSize(
      model.isolatedForUISmoke && !UISmokeIsolation.isFullSize()
        ? minimum : SettingsTheme.fitted(SettingsTheme.windowSize, visible: visible))
    window.center()
  }
  required init?(coder: NSCoder) { nil }
  var hostingViewForTesting: NSView { hosting }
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
    markPresented()
    showWindow(nil)
    NSApp.activate()
    window?.makeKeyAndOrderFront(nil)
  }
  /// The state half of `present()`, without putting the window on screen.
  func markPresented() {
    navigation.didPresent()
    navigation.loadPage()
    presented = true
    setVisible(true)
    // The page is laid out before the window is ordered front, so it never shows empty.
    hosting.layoutSubtreeIfNeeded()
  }
  func windowDidMiniaturize(_ notification: Notification) { readVisibility() }
  func windowDidDeminiaturize(_ notification: Notification) { readVisibility() }
  func windowDidChangeOcclusionState(_ notification: Notification) { readVisibility() }
  private func readVisibility() {
    guard let window else { return }
    visibilityChanged(miniaturized: window.isMiniaturized, occlusion: window.occlusionState)
  }
  /// A minimized or fully covered window stops updating, and catches up as soon as it shows again.
  func visibilityChanged(miniaturized: Bool, occlusion: NSWindow.OcclusionState) {
    guard presented else { return }
    setVisible(!miniaturized && occlusion.contains(.visible))
  }
  private func setVisible(_ visible: Bool) {
    let returned = visible && !navigation.windowVisible
    navigation.windowVisible = visible
    model.settingsWindowOpen = visible
    if returned { model.tick() }
  }
  func present(page: SettingsPage) {
    navigate(to: page)
    present()
  }
  func navigate(to page: SettingsPage) {
    // A pane would open underneath a sheet the page has up, where nobody can reach it.
    if !page.isPane || navigation.pane != nil || window?.attachedSheet == nil {
      navigation.show(page)
    }
  }
  func windowWillClose(_ notification: Notification) {
    navigation.closePanel()
    presented = false
    setVisible(false)
    navigation.unloadPage()
    // A closed window may not be laid out again, and the page's onDisappear work shouldn't wait.
    hosting.layoutSubtreeIfNeeded()
    // Unloading a page that has a sheet up skips the sheet's onDisappear.
    model.shortcutRecording = false
    if !model.settings.onboardingComplete { model.settings.onboardingComplete = true }
    onClose?()
  }
}

final class SettingsNSWindow: NSWindow {
  var openSettings: (() -> Void)?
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
    if event.type == .keyDown,
      event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
      event.charactersIgnoringModifiers == ",", let openSettings
    {
      openSettings()
      return true
    }
    return super.performKeyEquivalent(with: event)
  }
}

/// What the sidebar can hold keyboard focus on.
private enum SidebarItem: Hashable {
  case page(SettingsPage)
  case settings
}

@MainActor struct SettingsContent: View {
  #if DEBUG
    var didAppear: ((Self) -> Void)?
  #endif
  @Bindable var model: AppModel
  var navigation = SettingsNavigation()
  var inspector: () -> AwakeInspectorModel = { AwakeInspectorModel() }
  var drives: @Sendable () throws -> [MountedDrive] = { try NativeDriveAlive.mounted() }
  var lockDelay: @MainActor () async -> ScreenLockDelay = { await ScreenLockDelay.read() }
  /// Raised in renders so a pane's rows below the fold are drawn too.
  var panelHeight = SettingsTheme.panelSize.height
  /// Whose agent config files the Awake and Agents pages read.
  var agentHome = FileManager.default.homeDirectoryForCurrentUser
  /// Where the sidebar's version line comes from.
  var bundleInfo = Bundle.main.infoDictionary
  @FocusState private var focused: SidebarItem?
  @State private var presets = ""
  @State private var presetsLoaded = false
  /// The saved presets the field was last filled from, which tells a draft from a stale value.
  @State private var presetsSource: [Int] = []
  @FocusState private var presetsFocused: Bool
  @State private var confirmSettingsReset = false
  @State private var recoveryError: String?
  @State private var recoveryNote: String?
  @State private var confirmFullReset = false
  @State private var exportedReport: URL?
  @State private var advancedNote: String?

  private struct Place: Equatable {
    let page: SettingsPage
    let pane: SettingsPage?
  }
  private var page: SettingsPage { navigation.page }

  /// Everything that reads the model, so a closed window has nothing to redraw.
  private var loadedPage: some View {
    let panelOpen = navigation.pane != nil
    return ZStack {
      Group {
        if welcoming {
          FirstRunCard(model: model, navigation: navigation)
        } else {
          HStack(alignment: .top, spacing: 0) {
            sidebar.frame(width: SettingsTheme.sidebarWidth)
            pagePanel
              .padding(.top, SettingsTheme.pageTopInset)
              .padding([.trailing, .bottom], SettingsTheme.pageEdgeInset)
          }
        }
      }
      // The title bar is transparent, so the strip above the page drags the window.
      .overlay(alignment: .top) {
        Color.clear.frame(height: SettingsTheme.pageTopInset).contentShape(Rectangle())
          .gesture(WindowDragGesture()).allowsWindowActivationEvents(true)
          .accessibilityHidden(true)
      }
      .environment(\.designBehindPanel, panelOpen)
      .disabled(panelOpen)
      .accessibilityHidden(panelOpen)
      if let pane = navigation.pane {
        DesignPalette.scrim.contentShape(Rectangle())
          .onTapGesture { navigation.closePanel() }
          .accessibilityHidden(true)
        GeometryReader { space in
          let frame = SettingsTheme.panelFrame(in: space.size, maxHeight: panelHeight)
          SettingsPanel(model: model, navigation: navigation, pane: pane) {
            banners
            if model.settingsRecoveryIssue == nil { paneContent(pane) }
          }
          .frame(width: frame.width, height: frame.height)
          .position(x: frame.midX, y: frame.midY)
        }
      }
    }
    .onAppear {
      if !presetsLoaded || presetsSource != model.settings.presets {
        presets = AppModel.presetsText(model.settings.presets)
        presetsSource = model.settings.presets
        presetsLoaded = true
      }
      #if DEBUG
        didAppear?(self)
      #endif
    }
    .onChange(of: model.settings.presets) { _, saved in
      presetsSource = saved
      if !presetsFocused { presets = AppModel.presetsText(saved) }
    }
  }

  var body: some View {
    ZStack {
      if navigation.pageLoaded {
        loadedPage
      } else {
        DesignPalette.bg
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(DesignPalette.bg)
    // Here, not on the button: the page and the panel both draw the recovery block.
    .alert("Reset unreadable settings?", isPresented: $confirmSettingsReset) {
      Button("Reset settings", role: .destructive) {
        do {
          let backup = try model.resetUnreadableSettings()
          recoveryError = nil
          recoveryNote = String(
            localized: "Settings reset. Automation is paused. Previous settings: \(backup.path)")
        } catch { recoveryError = error.localizedDescription }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text(
        "Your previous file will be saved privately before defaults are written. Saved timers won't restart. Review Battery and safety before keeping your Mac awake again."
      )
    }
    .environment(\.settingsWindowVisible, navigation.windowVisible)
    .ignoresSafeArea()
    .font(DesignFont.sans(SettingsFont.body)).foregroundStyle(DesignPalette.ink)
    .tint(SettingsTheme.control)
    .toggleStyle(DesignSwitchStyle())
    .buttonStyle(.design)
    .menuStyle(.button)
    .frame(
      minWidth: SettingsTheme.minimumSize.width, minHeight: SettingsTheme.minimumSize.height
    )
    .onChange(of: Place(page: navigation.page, pane: navigation.pane)) { old, new in
      // A field that leaves the screen doesn't report losing focus.
      if old.pane == .keepAwake, new.pane != .keepAwake {
        presetsFocused = false
        leavePresets()
      }
      let returned: SidebarItem? =
        old.page != new.page
        ? .page(new.page) : old.pane != nil && new.pane == nil ? .settings : nil
      if let returned {
        // The page is enabled again only after this update.
        Task { @MainActor in focused = returned }
      }
    }
    .onChange(of: presetsFocused) { _, focused in
      if !focused { leavePresets() }
    }
  }

  private var versionLine: String {
    var info = bundleInfo
    info?["CFBundleVersion"] = nil
    let version = AboutInfo.version(info)
    return version == AboutInfo.fallbackVersion ? version : String(localized: "Version \(version)")
  }

  private var sidebar: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 10) {
        Image(nsImage: NSApplication.shared.applicationIconImage).resizable()
          .frame(width: 36, height: 36).accessibilityHidden(true)
        Text(verbatim: "dilated").font(DesignFont.wordmark(SettingsFont.wordmark))
          .foregroundStyle(DesignPalette.red).fixedSize()
      }
      .padding(.horizontal, 8).padding(.bottom, 22)
      VStack(spacing: 4) {
        ForEach(SettingsPage.mainPages) { item in
          sidebarRow(
            .page(item), title: String(localized: item.title), symbol: item.symbol,
            identifier: item.rawValue, selected: page == item
          ) {
            navigation.show(item)
          }
        }
      }
      Spacer(minLength: 8)
      sidebarRow(
        .settings, title: String(localized: "Settings"), symbol: "gearshape",
        identifier: "Settings", selected: false
      ) {
        navigation.show(.general)
      }
      Text(verbatim: versionLine).font(DesignFont.sans(SettingsFont.version))
        .foregroundStyle(DesignPalette.ink2).padding(.horizontal, 10).padding(.top, 10)
    }
    .padding(.horizontal, 12).padding(.top, SettingsTheme.pageTopInset + 8).padding(.bottom, 14)
    .frame(maxHeight: .infinity, alignment: .top)
    .onMoveCommand { direction in
      guard direction == .up || direction == .down else { return }
      let items = SettingsPage.mainPages.map { SidebarItem.page($0) } + [.settings]
      let index = items.firstIndex(of: focused ?? .page(page)) ?? 0
      let next = items[max(0, min(items.count - 1, index + (direction == .down ? 1 : -1)))]
      if case .page(let destination) = next { navigation.show(destination) }
      focused = next
    }
  }

  private func sidebarRow(
    _ item: SidebarItem, title: String, symbol: String, identifier: String, selected: Bool,
    action: @escaping () -> Void
  ) -> some View {
    SettingsNavRow(
      title: title, symbol: symbol, selected: selected, focused: focused == item
    ) {
      focused = item
      action()
    }
    .focused($focused, equals: item)
    .accessibilityIdentifier("settings." + identifier)
  }

  private var pagePanel: some View {
    let awake = page == .overview
    let shape = RoundedRectangle(cornerRadius: SettingsTheme.pageRadius)
    return ScrollViewReader { reader in
      ScrollView {
        VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
          if model.settingsRecoveryIssue != nil {
            DesignPageHeader(
              title: String(localized: page.title), identifier: "pane." + page.rawValue
            ) {}
            settingsRecovery
          } else {
            pageContent.environment(
              \.pageNotices, PageNotices(note: recoveryNote, attention: model.attention))
          }
        }
        .frame(
          maxWidth: awake ? .infinity : SettingsTheme.contentMaxWidth, alignment: .leading
        )
        .padding(.horizontal, awake ? SettingsTheme.awakeMargin : SettingsTheme.pageMargin)
        .padding(.top, SettingsTheme.pageTop).padding(.bottom, SettingsTheme.pageBottom)
        .frame(maxWidth: .infinity)
      }
      .scrollsToSetting(navigation.pane == nil ? navigation.target : nil, model: model, reader)
      .id(PageIdentity(page: page, epoch: navigation.sheetEpoch))
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(DesignPalette.panel)
    .clipShape(shape)
    .overlay(shape.strokeBorder(DesignPalette.hair2, lineWidth: 1))
  }

  /// Settings recovery, or the note and warning that sit above a page's rows.
  @ViewBuilder private var banners: some View {
    if model.settingsRecoveryIssue != nil {
      settingsRecovery
    } else {
      if let recoveryNote {
        Text(verbatim: recoveryNote).textSelection(.enabled).fixedSize(
          horizontal: false, vertical: true)
      }
      if let notice = model.attention {
        Label {
          Text(verbatim: notice).fixedSize(horizontal: false, vertical: true)
        } icon: {
          Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
        }
        .font(DesignFont.sans(SettingsFont.body, .medium))
        .foregroundStyle(DesignPalette.danger)
      }
    }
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
        .buttonStyle(.designPrimary)
    }.frame(maxWidth: .infinity, alignment: .leading)
  }
  private func agentsAreSetUp() -> Bool {
    AgentSettings.anySetUp(home: agentHome)
  }
  /// The first launch screen stands in for the sidebar and Awake page until it is finished.
  private var welcoming: Bool {
    !model.settings.onboardingComplete && page == .overview && !navigation.askedWhyAwake
      && model.settingsRecoveryIssue == nil
  }
  @ViewBuilder private var pageContent: some View {
    switch page {
    case .overview:
      OverviewSettings(model: model, navigation: navigation, agentsAreSetUp: agentsAreSetUp) {
        AwakeInspectorView(
          reasons: model.engine.holds.map(\.displayLabel), inspector: inspector()
        )
        .id(navigation.presentationEpoch)
      }
    case .triggers: TriggersSettings(model: model)
    case .agents:
      AgentSettings(model: model, home: agentHome)
    case .closedLid:
      ClosedLidSettings(model: model, readLockDelay: lockDelay)
    case .statistics: HistorySettings(model: model)
    default: EmptyView()
    }
  }
  @ViewBuilder private func paneContent(_ pane: SettingsPage) -> some View {
    switch pane {
    case .general: GeneralSettings(model: model, navigation: navigation)
    case .keepAwake: keepAwake
    case .safety: SafetySettings(model: model, navigation: navigation)
    case .menuBar: MenuBarSettings(model: model)
    case .hotKeys: ShortcutsSettings(model: model)
    case .notifications: FeedbackSettingsView(model: model)
    case .driveAlive: DriveAliveSettingsView(model: model, readDrives: drives)
    case .advanced: advanced
    case .about: AboutSettings(model: model)
    default: EmptyView()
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
      SettingsGroup(eyebrow: "Defaults") {
        SettingsRow(.keepAwakeFor) {
          DesignPopup(
            title: SettingRow.keepAwakeFor.title, selection: $model.settings.defaultMinutes,
            choices: [.init(String(localized: "Indefinitely"), 0)]
              + defaultDurationChoices.map { .init(Self.defaultDurationTitle($0), $0) })
        }
        SettingsRow(.durationPresets, detail: presetsDetail) {
          TextField("15, 30, 60", text: $presets).designField()
            .frame(width: SettingsTheme.controlColumn)
            .focused($presetsFocused)
            .onSubmit(commitPresets)
            .accessibilityLabel(SettingRow.durationPresets.title)
        }
        if presetsLoaded, AppModel.presetValues(presets) == nil {
          SettingsNote(verbatim: AppModel.presetsError, tone: DesignPalette.danger)
        }
      }
      SettingsGroup(eyebrow: "Pointer") {
        SettingsRow(
          .mouseJiggler,
          detail: model.engine.holds.isEmpty
            ? String(localized: "Keep your Mac awake first. Needs Accessibility access.") : nil
        ) {
          Toggle(
            "Mouse jiggler",
            isOn: Binding(
              get: { model.mouseJigglerEnabled }, set: { model.setMouseJiggler($0) }
            )
          ).labelsHidden().disabled(model.engine.holds.isEmpty)
        }
      }
      SettingsGroup(eyebrow: "Display and screen saver") {
        SettingsRow(.displaySleep) {
          Toggle(SettingRow.displaySleep.title, isOn: $model.settings.allowDisplaySleep)
            .labelsHidden().accessibilityHint(SettingRow.displaySleep.detail ?? "")
        }
        SettingsRow(.screenSaverWhileAwake) {
          Toggle(
            "Start screen saver while keeping awake", isOn: $model.settings.screenSaverAfterIdle
          )
          .labelsHidden()
          .accessibilityHint(SettingRow.screenSaverWhileAwake.detail ?? "")
        }
        SettingsRow(.screenSaverAfter) {
          DesignPopup(
            title: String(localized: "Screen saver after"),
            selection: $model.settings.screenSaverIdleMinutes,
            choices: ScreenSaverIdle.choices.map {
              .init(
                $0 == 60
                  ? String(localized: "1 hour idle")
                  : $0 == 1
                    ? String(localized: "\($0) minute idle")
                    : String(localized: "\($0) minutes idle"), $0)
            }
          ).disabled(!model.settings.screenSaverAfterIdle)
        }
        SettingsRow(.lockWithScreenSaver) {
          Button("Open Lock Screen settings") {
            if let url = URL(string: ScreenSaverController.lockScreenSettingsURL) {
              NSWorkspace.shared.open(url)
            }
          }.designColumnControl()
        }
      }
    }
  }
  private var presetsDetail: String? {
    guard let values = AppModel.presetValues(presets) else {
      return SettingRow.durationPresets.detail
    }
    let titles = values.map(AwakeMenu.durationTitle).joined(separator: "  ·  ")
    return String(localized: "Minutes, separated by commas. Menu: \(titles)")
  }
  private func leavePresets() {
    if presets != AppModel.presetsText(model.settings.presets) {
      commitPresets()
    } else {
      model.clearPresetsError()
    }
  }
  private func commitPresets() {
    if model.applyPresets(text: presets) {
      presets = AppModel.presetsText(model.settings.presets)
    }
  }
  private var advanced: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      AutomationSettings(model: model)
      diagnosticsGroup
      resetGroup
    }
  }
  private var diagnosticsGroup: some View {
    SettingsGroup(eyebrow: "Diagnostics") {
      SettingsRow(.activeAssertions) {
        Text(verbatim: model.nativeAssertionTypes.sorted().joined(separator: ", ")).font(
          DesignFont.mono(SettingsFont.detail)
        )
        .textSelection(.enabled)
      }
      SettingsRow(.powerSource) {
        Text(model.engine.power.onBattery ? "Battery" : "Power adapter")
      }
      SettingsRow(.battery) {
        Text(
          verbatim: model.engine.power.batteryPercent.map { "\($0)%" }
            ?? String(localized: "Not available"))
      }
      SettingsRow(.exportDiagnostics) {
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
    SettingsGroup(eyebrow: "Reset") {
      SettingsRow(.resetPreferences) {
        Button("Reset preferences…") { confirmFullReset = true }
          .designColumnControl()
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
            let saved = String(
              localized:
                "Your current settings are saved privately first. Running holds, triggers and history are kept. Review Battery and safety afterwards."
            )
            Text(verbatim: model.resetClosedLidNote + saved)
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
