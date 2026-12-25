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
  private lazy var shortcutBindings = ShortcutBindings(registrar: shortcuts)
  private var powerSource: CFRunLoopSource?
  private var observers: [(NotificationCenter, NSObjectProtocol)] = []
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

  /// The sandboxed Mac App Store build doesn't ship the CLI, and its automation goes through AppleEvents and
  /// App Intents, so it never opens the control socket (the sandbox denies the `/tmp` directory it needs).
  static func makeControlServer(
    endpoint: SocketEndpoint,
    handler: @escaping @Sendable (ControlRequest) async -> ControlResponse
  ) throws -> LocalSocketServer? {
    #if MAS_CHANNEL
      return nil
    #else
      return try LocalSocketServer(endpoint: endpoint, handler: handler)
    #endif
  }

  #if !MAS_CHANNEL
    static func makeLoginRecovery(
      isolated: Bool, environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> LoginRecovery? {
      guard !isolated, environment[DilatedStateDirectory.environmentKey] == nil else { return nil }
      return LoginRecovery()
    }
  #endif

  public func applicationDidFinishLaunching(_ notification: Notification) {
    installMainMenu()
    FontRegistry.registerBundledFonts()
    let isolated = UISmokeIsolation.isActive()
    let model = isolated ? UISmokeIsolation.makeModel() : AppModel()
    #if !MAS_CHANNEL
      model.loginRecovery = Self.makeLoginRecovery(isolated: isolated)
    #endif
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
    model.onBatteryOverrideNeeded = { [weak model] duration in
      guard let model else { return }
      confirmBatteryOverride(model) { model.start(duration: duration, batteryOverride: true) }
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
    observe(.NSProcessInfoPowerStateDidChange, center: .default) { model.refreshPower() }
    observe(.NSSystemClockDidChange, center: .default) { model.tick() }
    observe(.NSSystemTimeZoneDidChange, center: .default) { model.tick() }
    if !isolated {
      observe(NSApplication.didBecomeActiveNotification, center: .default) {
        model.refreshClosedLidPermission()
      }
    }
    observe(NSWorkspace.willSleepNotification, center: NSWorkspace.shared.notificationCenter) {
      model.handleSystemTransition(.sleep)
    }
    observe(
      NSWorkspace.sessionDidResignActiveNotification, center: NSWorkspace.shared.notificationCenter
    ) {
      model.handleSystemTransition(.userSwitch)
    }
    observe(
      NSWorkspace.sessionDidBecomeActiveNotification, center: NSWorkspace.shared.notificationCenter
    ) {
      model.handleSystemTransition(.userReturn)
    }
    observe(.init("com.apple.screenIsLocked"), center: DistributedNotificationCenter.default()) {
      model.handleSystemTransition(.screenLock)
    }
    #if !MAS_CHANNEL
      observe(
        NSWorkspace.screensDidSleepNotification, center: NSWorkspace.shared.notificationCenter
      ) {
        model.setMouseJiggler(false)
      }
    #endif
    observe(NSWorkspace.didWakeNotification, center: NSWorkspace.shared.notificationCenter) {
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
      center: NSWorkspace.shared.notificationCenter
    ) { [weak self] in self?.menu?.displayOptionsDidChange() }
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
    #if !MAS_CHANNEL
      appMenu.addItem(
        AwakeMenu.action(String(localized: "Check for Updates…")) { [weak self] in
          self?.model?.updater.checkForUpdates()
        })
    #endif
    appMenu.addItem(
      AwakeMenu.action(String(localized: "Open Menu Bar Menu")) { [weak self] in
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
  private func refreshShortcuts() {
    guard let model else { return }
    if model.shortcutRecording {
      shortcutBindings.suspend()
      return
    }
    if let error = shortcutBindings.update(
      model.settings.shortcuts, action: { [weak self] in self?.performShortcut($0) })
    {
      model.message = error
    }
  }
  private func performShortcut(_ action: ShortcutAction) {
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
          "Battery is at \(percent)%. Start Anyway overrides the battery limit for this hold only."
      )
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.addButton(withTitle: String(localized: "Start Anyway"))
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
    alert.addButton(withTitle: String(localized: "Enable Closed-Lid"))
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
    alert.addButton(withTitle: String(localized: "Restore Normal Sleep"))
    alert.addButton(withTitle: String(localized: "Not Now"))
    return alert
  }
}
