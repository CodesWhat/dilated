import AppKit
import DilatedControl
import DilatedCore
import IOKit.ps
import os

@MainActor public final class ApplicationDelegate: NSObject, NSApplicationDelegate {
  var model: AppModel?
  private var server: LocalSocketServer?
  private var menu: MenuBarController?
  private var settings: SettingsWindow?
  private var dock: DockPresence?
  var awakeControlPublisher: AwakeControlPublisher?
  private let shortcuts = GlobalShortcuts()
  /// A test replaces it so nothing registers a real hot key.
  lazy var shortcutBindings = ShortcutBindings(registrar: shortcuts)
  private var powerSource: CFRunLoopSource?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
  private var stopObservingApplications: (() -> Void)?
  var started = false
  private lazy var quitController = QuitController(
    confirmQuitAnyway: { reason in
      await RunLoopAlert.run { ApplicationDelegate.quitAnywayAlert(reason) }
        == .alertSecondButtonReturn
    },
    stayedOpen: { [weak self] in
      guard let self, let model = self.model else { return }
      AutomationService.shared.bind(model)
      self.showSettings()
    })

  static func makeControlServer(
    endpoint: SocketEndpoint,
    handler: @escaping @Sendable (ControlRequest) async -> ControlResponse
  ) throws -> LocalSocketServer {
    try LocalSocketServer(endpoint: endpoint, handler: handler)
  }

  static func makeLoginRecovery(
    isolated: Bool, environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> LoginRecovery? {
    guard !isolated, environment[DilatedStateDirectory.environmentKey] == nil else { return nil }
    return LoginRecovery()
  }

  func observeSystem(
    _ model: AppModel, isolated: Bool, app: NotificationCenter = .default,
    workspace: NotificationCenter = NSWorkspace.shared.notificationCenter,
    distributed: NotificationCenter = DistributedNotificationCenter.default(),
    observeRunningApplications: RunningApplicationsObserver = observeWorkspaceRunningApplications
  ) {
    observe(.NSProcessInfoPowerStateDidChange, center: app) { model.refreshPower() }
    observe(.NSSystemClockDidChange, center: app) { model.tick() }
    observe(.NSSystemTimeZoneDidChange, center: app) { model.tick() }
    if !isolated {
      observe(NSApplication.didBecomeActiveNotification, center: app) {
        model.refreshClosedLidPermission()
      }
    }
    // Another app may have held a shortcut macOS refused, and let it go since.
    observe(NSApplication.didBecomeActiveNotification, center: app) { [weak self] in
      self?.retryRefusedShortcuts()
    }
    // The quit notification skips menu bar and background apps, and this list includes them.
    stopObservingApplications = observeRunningApplications { [weak self] in
      self?.retryRefusedShortcuts()
    }
    observe(NSWorkspace.willSleepNotification, center: workspace) {
      model.handleSystemTransition(.sleep)
    }
    observe(
      NSWorkspace.sessionDidResignActiveNotification, center: workspace
    ) {
      model.handleSystemTransition(.userSwitch)
    }
    observe(
      NSWorkspace.sessionDidBecomeActiveNotification, center: workspace
    ) {
      model.handleSystemTransition(.userReturn)
    }
    observe(.init("com.apple.screenIsLocked"), center: distributed) {
      model.handleSystemTransition(.screenLock)
    }
    observe(
      NSWorkspace.screensDidSleepNotification, center: workspace
    ) {
      model.setMouseJiggler(false)
    }
    observe(NSWorkspace.didWakeNotification, center: workspace) {
      model.capturePowerHistory(.wake)
      model.resetScreenSaverForWake()
      model.refreshPower()
      model.systemDidWake()
      model.tick()
      // not localized: saved, matched hold label
      if model.settings.startAfterWake { model.automaticStart(label: "After wake") }
    }
    observe(
      NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
      center: workspace
    ) { [weak self] in self?.menu?.displayOptionsDidChange() }
  }

  public func applicationDidFinishLaunching(_ notification: Notification) {
    installMainMenu()
    FontRegistry.registerBundledFonts()
    let isolated = UISmokeIsolation.isActive()
    let model = isolated ? UISmokeIsolation.makeModel() : AppModel()
    model.loginRecovery = Self.makeLoginRecovery(isolated: isolated)
    self.model = model
    do {
      server = try Self.makeControlServer(endpoint: model.endpoint) { [weak self] request in
        let response = await model.control(request)
        await self?.settings?.dismissSheetForPackage(request, response: response)
        if response.ok, request.action == .prepareUpdate || request.action == .prepareUninstall {
          Task { await PackageQuit().run() }
        }
        return response
      }
    } catch {
      AutomationService.shared.unavailable()
      Logger(subsystem: "com.codeswhat.dilated", category: "App").error(
        "Startup failed: \(error.localizedDescription, privacy: .public)")
      let alert = NSAlert()
      alert.messageText = String(localized: "Dilated couldn't start")
      alert.informativeText = error.localizedDescription
      NSApp.activate()
      alert.runModal()
      NSApp.terminate(nil)
      return
    }
    started = true
    settings = SettingsWindow(model: model)
    menu = MenuBarController(
      model: model, openSettings: { [weak self] in self?.showPreferences() },
      openAbout: { [weak self] in self?.showAbout() },
      openInspector: { [weak self] in self?.showInspector() },
      openTriggers: { [weak self] in self?.showTriggers() })
    dock = DockPresence(mode: {
      DockIconMode(rawValue: model.settings.dockMode) ?? .whileWindowOpen
    })
    dock?.start()
    // The smoke run never touches the app group, so it can't prompt or overwrite the installed app's state.
    awakeControlPublisher = isolated ? nil : AwakeControlPublisher.live()
    model.onChange = { [weak self, weak model] in
      self?.menu?.refresh()
      self?.dock?.refresh()
      self?.refreshShortcuts()
      if let model { self?.awakeControlPublisher?.publish(model.engine.snapshot) }
    }
    let confirmBatteryOverride:
      @MainActor (AppModel, @escaping @MainActor @Sendable () -> Void) -> Void = { model, start in
        let percent = String(model.engine.power.batteryPercent ?? 0)
        RunLoopAlert.present {
          ApplicationDelegate.belowBatteryFloorAlert(percent)
        } then: { response in
          if response == .alertSecondButtonReturn { start() }
        }
      }
    model.onBatteryOverrideNeeded = { [weak model] accept in
      guard let model else { return }
      confirmBatteryOverride(model, accept)
    }
    model.onAppRunBatteryOverrideNeeded = { [weak model] app in
      guard let model else { return }
      confirmBatteryOverride(model) { model.startAppRun(app, batteryOverride: true) }
    }
    model.onClosedLidBatteryWarning = {
      await RunLoopAlert.run { ApplicationDelegate.closedLidBatteryAlert() }
        == .alertSecondButtonReturn
    }
    model.onSleepRestoreFailed = { [weak model] reason in
      RunLoopAlert.present {
        ApplicationDelegate.restoreFailedAlert(reason)
      } then: { response in
        guard response == .alertFirstButtonReturn else { return }
        Task { await model?.restoreNormalSleep() }
      }
    }
    model.onShortcutAssignment = { [weak self] configuration in
      guard let self else { return String(localized: "Dilated is quitting.") }
      return self.shortcutBindings.update(configuration) { [weak self] in self?.performShortcut($0)
      }
    }
    refreshShortcuts()
    powerSource = IOPSNotificationCreateRunLoopSource(
      { context in
        guard let context else { return }
        let owner = Unmanaged<ApplicationDelegate>.fromOpaque(context).takeUnretainedValue()
        MainActor.assumeIsolated { owner.model?.refreshPower() }
      }, Unmanaged.passUnretained(self).toOpaque())?.takeRetainedValue()
    if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
    observeSystem(model, isolated: isolated)
    model.begin()
    AutomationService.shared.bind(model)
    awakeControlPublisher?.publish(model.engine.snapshot)
    if !model.settings.onboardingComplete || CommandLine.arguments.contains("--settings") {
      showSettings()
    }
  }
  func installMainMenu() {
    let main = NSMenu()
    let appItem = NSMenuItem()
    let appMenu = NSMenu(title: "Dilated")  // not localized: product name
    appMenu.addItem(
      AwakeMenu.action(String(localized: "About Dilated")) { [weak self] in self?.showAbout() })
    appMenu.addItem(
      AwakeMenu.action(String(localized: "Settings…"), key: ",") { [weak self] in
        self?.showPreferences()
      })
    appMenu.addItem(
      AwakeMenu.action(String(localized: "Check for Updates…")) { [weak self] in
        self?.model?.updater.checkForUpdates()
      })
    appMenu.addItem(
      AwakeMenu.action(String(localized: "Open menu bar menu")) { [weak self] in
        self?.menu?.showMenu()
      })
    appMenu.addItem(.separator())
    appMenu.addItem(
      AwakeMenu.action(String(localized: "Quit Dilated"), key: "q", worksWhenModal: true) {
        ApplicationDelegate.requestQuit()
      })
    appItem.submenu = appMenu
    main.addItem(appItem)
    let editItem = NSMenuItem()
    let edit = NSMenu(title: String(localized: "Edit"))
    for (title, selector, key) in [
      (String(localized: "Undo"), "undo:", "z"), (String(localized: "Cut"), "cut:", "x"),
      (String(localized: "Copy"), "copy:", "c"),
      (String(localized: "Paste"), "paste:", "v"),
      (String(localized: "Select All"), "selectAll:", "a"),
    ] {
      edit.addItem(NSMenuItem(title: title, action: Selector(selector), keyEquivalent: key))
    }
    editItem.submenu = edit
    main.addItem(editItem)
    NSApp.mainMenu = main
  }
  func refreshShortcuts() {
    guard let model else { return }
    if model.shortcutRecording {
      shortcutBindings.suspend()
      return
    }
    if let error = shortcutBindings.apply(
      saved: model.settings.shortcuts, action: { [weak self] in self?.performShortcut($0) })
    {
      model.message = error
    }
  }
  private func retryRefusedShortcuts() {
    // The bindings are suspended while a shortcut is being recorded, and stay that way.
    guard let model, !model.shortcutRecording else { return }
    let warning = shortcutBindings.refusal
    // Only the warning about these shortcuts is brought up to date.
    guard shortcutBindings.retryRefused(), model.message == warning else { return }
    model.message = shortcutBindings.refusal
    model.onChange?()
  }
  func performShortcut(_ action: ShortcutAction) {
    guard let model else { return }
    switch action {
    case .toggle: model.toggle()
    case .startDefault: model.startDefault()
    case .stop: model.stopAll()
    case .start15: model.start(duration: 900)
    case .start60: model.start(duration: 3600)
    case .toggleDisplay: model.toggleDisplaySleep()
    case .openMenu: menu?.showMenu()
    }
  }
  private func observe(
    _ name: Notification.Name, center: NotificationCenter, action: @escaping @MainActor () -> Void
  ) {
    observers.append(
      (
        center,
        center.addObserver(forName: name, object: nil, queue: .main) { _ in
          MainActor.assumeIsolated { action() }
        }
      ))
  }
  /// The window as it was left.
  private func showSettings() {
    settings?.present()
    dock?.refresh()
  }
  /// "Settings…" in either menu.
  private func showPreferences() {
    settings?.present(page: .general)
    dock?.refresh()
  }
  private func showInspector() {
    settings?.present(page: .inspector)
    dock?.refresh()
  }
  private func showTriggers() {
    settings?.present(page: .triggers)
    dock?.refresh()
  }
  private func showAbout() {
    settings?.present(page: .about)
    dock?.refresh()
  }
  public func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool)
    -> Bool
  {
    showSettings()
    return true
  }
  public func application(_ application: NSApplication, open urls: [URL]) {
    Task { [weak self] in
      for url in urls { await self?.model?.openURL(url) }
    }
  }
  public func applicationWillTerminate(_ notification: Notification) {
    AutomationService.shared.unavailable()
    guard started else { return }
    model?.shutdown()
    awakeControlPublisher?.quit()
    server?.stop()
    shortcutBindings.stop()
    menu?.stop()
    if let powerSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), powerSource, .commonModes) }
    for (center, observer) in observers { center.removeObserver(observer) }
    observers.removeAll()
    stopObservingApplications?()
    stopObservingApplications = nil
  }
  public func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard started, let model else { return .terminateNow }
    AutomationService.shared.unavailable()
    return quitController.shouldTerminate(model)
  }

  /// Both Quit commands. A sheet or modal window makes AppKit refuse to terminate, so a sheet's
  /// unsaved draft goes first and anything still modal stops objecting.
  static func requestQuit() {
    (NSApp.delegate as? ApplicationDelegate)?.settings?.dismissSheetsForQuit()
    for window in NSApp.windows { window.preventsApplicationTerminationWhenModal = false }
    NSApp.terminate(nil)
  }

  static func belowBatteryFloorAlert(_ percent: String) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = String(localized: "Start below your battery limit?")
    alert.informativeText =
      String(
        localized:
          "Battery is at \(percent)%. Start anyway overrides the battery limit for this hold only."
      )
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.addButton(withTitle: String(localized: "Start anyway"))
    return alert
  }

  static func closedLidBatteryAlert() -> NSAlert {
    let alert = NSAlert()
    alert.messageText = String(localized: "Keep working with the lid closed on battery?")
    alert.informativeText =
      String(
        localized:
          "Keep your Mac ventilated. Don't put it in a bag while it's working. Closed-lid mode replaces macOS sleep protections with Dilated's battery, temperature and time limits."
      )
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.addButton(withTitle: String(localized: "Enable closed lid"))
    return alert
  }

  static func quitAnywayAlert(_ reason: String) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = String(localized: "Dilated couldn't turn sleep back on")
    alert.informativeText =
      String(
        localized:
          "\(reason) If you quit now, your Mac may stay awake with the lid closed until sleep is restored."
      )
    alert.addButton(withTitle: String(localized: "Keep Dilated Open"))
    alert.addButton(withTitle: String(localized: "Quit Anyway"))
    return alert
  }

  static func restoreFailedAlert(_ reason: String) -> NSAlert {
    let alert = NSAlert()
    alert.messageText = String(localized: "Dilated couldn't turn sleep back on")
    alert.informativeText =
      String(
        localized:
          "\(reason) Dilated keeps retrying. Restore normal sleep asks for your password. Updates stay blocked until sleep is confirmed normal."
      )
    alert.addButton(withTitle: String(localized: "Restore normal sleep"))
    alert.addButton(withTitle: String(localized: "Not Now"))
    return alert
  }
}
