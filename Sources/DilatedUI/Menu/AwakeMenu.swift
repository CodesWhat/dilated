// NSMenu composition follows CodesWhat/Mouthtype's DailyMenu, Scott Benson, MIT.
import AppKit
import DilatedCore

@MainActor private final class MenuCommand: NSObject {
  let body: () -> Void
  /// AppKit disables a menu command under an app-modal alert or panel unless its target says this.
  @objc let worksWhenModal: Bool
  init(worksWhenModal: Bool, _ body: @escaping () -> Void) {
    self.worksWhenModal = worksWhenModal
    self.body = body
  }
  @objc func runCommand() { body() }
}

/// A plain count of minutes, without digit grouping.
func minutesTitle(_ minutes: Int) -> String {
  let count = String(minutes)
  return minutes == 1
    ? String(localized: "\(count) minute") : String(localized: "\(count) minutes")
}

@MainActor enum AwakeMenu {
  static func durationTitle(_ minutes: Int) -> String {
    if minutes >= 60 && minutes % 60 == 0 {
      let hours = String(minutes / 60)
      return minutes == 60
        ? String(localized: "\(hours) hour") : String(localized: "\(hours) hours")
    }
    return minutesTitle(minutes)
  }

  static func action(
    _ title: String, key: String = "", state: Bool = false, worksWhenModal: Bool = false,
    body: @escaping () -> Void
  ) -> NSMenuItem {
    let command = MenuCommand(worksWhenModal: worksWhenModal, body)
    let item = NSMenuItem(
      title: title, action: #selector(MenuCommand.runCommand), keyEquivalent: key)
    item.target = command
    item.representedObject = command
    item.state = state ? .on : .off
    return item
  }

  static func make(
    model: AppModel, openSettings: @escaping () -> Void, openAbout: @escaping () -> Void = {},
    openInspector: @escaping () -> Void = {}, openTriggers: @escaping () -> Void = {}
  ) -> NSMenu {
    let menu = NSMenu()
    menu.autoenablesItems = false
    menu.addItem(.sectionHeader(title: model.statusText))
    let agents = model.agentMenuTitles
    // Shown with nothing running too while the closed-lid switch is on, so it can be turned off.
    if !agents.isEmpty || model.closedLidFollowsAgents {
      let item = NSMenuItem(
        title: String(localized: "Agent activity"), action: nil, keyEquivalent: "")
      let activity = NSMenu()
      activity.autoenablesItems = false
      for title in agents { activity.addItem(information(title)) }
      if !agents.isEmpty { activity.addItem(.separator()) }
      let controls = AgentClosedLidControls(model: model)
      let lid = action(
        String(localized: "Work with lid closed while agents work"),
        state: model.closedLidFollowsAgents, body: controls.click())
      lid.isEnabled = !controls.blocked
      activity.addItem(lid)
      item.submenu = activity
      menu.addItem(item)
    }
    if model.closedLid.active && !model.closedLidEndingSoon {
      menu.addItem(information(String(localized: "Closed lid is on")))
    }
    if model.engine.automationPaused {
      menu.addItem(information(String(localized: "Automation paused")))
    }
    if let armed = model.engine.leavingAction { menu.addItem(information(armed.armedTitle)) }
    if let attention = model.attention { menu.addItem(information(attention)) }
    menu.addItem(.separator())
    menu.addItem(
      action(
        model.engine.holds.isEmpty ? String(localized: "Keep Awake") : ShortcutAction.stop.label,
        key: "d"
      ) {
        model.toggle()
      })
    if model.engine.automationPaused {
      menu.addItem(action(String(localized: "Resume automation")) { model.resumeAutomation() })
    }
    let durations = NSMenu()
    durations.autoenablesItems = false
    for minutes in model.settings.presets {
      let title = durationTitle(minutes)
      durations.addItem(action(title) { model.start(duration: Double(minutes * 60)) })
    }
    durations.addItem(.separator())
    durations.addItem(
      action(String(localized: "For a duration…")) { prompt(model: model, until: false) })
    durations.addItem(
      action(String(localized: "Until a time…")) { prompt(model: model, until: true) })
    durations.addItem(action(String(localized: "Indefinitely")) { model.start() })
    durations.addItem(.separator())
    durations.addItem(
      action(String(localized: "While a file downloads…")) {
        chooseDownload(model: model, folder: false)
      })
    durations.addItem(
      action(String(localized: "While a folder downloads…")) {
        chooseDownload(model: model, folder: true)
      })
    durations.addItem(runningAppsItem(model: model))
    let durationItem = NSMenuItem(
      title: String(localized: "Keep awake for"), action: nil, keyEquivalent: "")
    durationItem.submenu = durations
    menu.addItem(durationItem)
    if !model.engine.holds.isEmpty {
      let reasons = NSMenu()
      reasons.autoenablesItems = false
      for hold in model.engine.holds.prefix(6) {
        // A renewed deadline isn't time left, so it says how long it has run, as the page does.
        let remaining =
          if hold.deadlineRenews {
            String(
              localized: "\(shortDuration(model.now.timeIntervalSince(hold.createdAt))) so far")
          } else if let end = hold.expiry {
            String(localized: "\(AppModel.remaining(until: end, now: model.now)) left")
          } else {
            String(localized: "Indefinite")
          }
        let name = hold.displayLabel
        reasons.addItem(
          action(String(localized: "End \(name) (\(remaining))")) { model.stop(id: hold.id) })
      }
      if model.engine.holds.count > 6 {
        reasons.addItem(
          action(
            String(localized: "\(String(model.engine.holds.count - 6)) more in Dilated…"),
            body: openInspector))
      }
      let item = NSMenuItem(
        title: String(localized: "Awake reasons"), action: nil, keyEquivalent: "")
      item.submenu = reasons
      menu.addItem(item)
    }
    let timed = model.engine.holds.filter { $0.expiry != nil && !$0.deadlineRenews }
    if !timed.isEmpty {
      let extend = NSMenu()
      extend.autoenablesItems = false
      for hold in timed {
        for seconds in [900.0, 3600.0] {
          let label = timed.count == 1 ? "" : "\(hold.displayLabel): "
          let amount =
            seconds == 900 ? String(localized: "+15 minutes") : String(localized: "+1 hour")
          extend.addItem(
            action(label + amount) {
              model.extend(id: hold.id, seconds: seconds)
            })
        }
      }
      let item = NSMenuItem(title: String(localized: "Extend"), action: nil, keyEquivalent: "")
      item.submenu = extend
      menu.addItem(item)
    }
    if let hold = model.engine.holds.last(where: { $0.source == .manual })
      ?? model.engine.holds.last
    {
      let name = hold.displayLabel
      menu.addItem(
        action(
          String(localized: "Allow display sleep for \(name)"), state: !hold.displayAwake
        ) {
          model.setDisplayAwake(id: hold.id, enabled: !hold.displayAwake)
        })
      let lid = action(
        String(localized: "Work with lid closed for \(name)"), state: hold.closedLid == true
      ) {
        Task {
          do { try await model.setClosedLid(id: hold.id, enabled: hold.closedLid != true) } catch {
            model.message = error.localizedDescription
            model.onChange?()
          }
        }
      }
      lid.isEnabled = !model.closedLid.busy && !model.closedLidPermission.busy
      menu.addItem(lid)
    }
    if model.closedLid.active || model.closedLid.state?.readback.effectiveDisabled == true {
      menu.addItem(action(String(localized: "Sleep now")) { Task { await model.sleepNow() } })
    }
    if let armed = model.engine.leavingAction {
      menu.addItem(action(armed.cancelTitle) { model.cancelLeaving() })
    } else {
      menu.addItem(leavingItem(model: model))
    }
    if let triggers = triggersItem(model: model, openTriggers: openTriggers) {
      menu.addItem(triggers)
    }
    menu.addItem(.separator())
    menu.addItem(action(String(localized: "Why is my Mac awake?"), body: openInspector))
    let settings = action(String(localized: "Settings…"), key: ",", body: openSettings)
    let updates = model.updater.isAvailable ? updatesItem(model: model) : nil
    // A found update sits above Settings so it isn't missed; otherwise the check stays below.
    if model.updater.hasUpdate, let updates { menu.addItem(updates) }
    menu.addItem(settings)
    if !model.updater.hasUpdate, let updates { menu.addItem(updates) }
    menu.addItem(action(String(localized: "About Dilated"), body: openAbout))
    menu.addItem(supportItem())
    menu.addItem(
      action(String(localized: "Quit Dilated"), key: "q", worksWhenModal: true) {
        ApplicationDelegate.requestQuit()
      })
    return menu
  }

  private static let appRunLimit = 12
  private static let triggerLimit = 8

  private static func leavingItem(model: AppModel) -> NSMenuItem {
    let submenu = NSMenu()
    submenu.autoenablesItems = false
    for choice in LeavingAction.allCases {
      submenu.addItem(
        action(choice.title) {
          do { try model.leaveWhenIdle(choice) } catch {
            model.message = error.localizedDescription
          }
        })
    }
    let item = NSMenuItem(
      title: String(localized: "When holds finish"), action: nil, keyEquivalent: "")
    item.submenu = submenu
    return item
  }

  private static func runningAppsItem(model: AppModel) -> NSMenuItem {
    let submenu = NSMenu()
    submenu.autoenablesItems = false
    let apps = RunningApp.menuList(model.runningApps.list(), limit: appRunLimit)
    if apps.isEmpty { submenu.addItem(information(String(localized: "No apps running"))) }
    for app in apps {
      let existing = model.appRunHoldID(pid: app.pid)
      let item = action(app.name, state: existing != nil) {
        if let existing { model.stop(id: existing) } else { model.startAppRun(app) }
      }
      if let icon = app.icon?.copy() as? NSImage {
        icon.size = NSSize(width: 16, height: 16)
        item.image = icon
      }
      submenu.addItem(item)
    }
    let item = NSMenuItem(
      title: String(localized: "While an app runs"), action: nil, keyEquivalent: "")
    item.submenu = submenu
    return item
  }

  private static func triggersItem(model: AppModel, openTriggers: @escaping () -> Void)
    -> NSMenuItem?
  {
    let rules = model.triggerRules
    guard !rules.isEmpty else { return nil }
    let now = Date()
    let submenu = NSMenu()
    submenu.autoenablesItems = false
    for rule in rules.prefix(triggerLimit) {
      let status: String? =
        if let until = rule.pausedUntil, until > now {
          String(localized: "paused until \(pauseEnd(until, now: now))")
        } else if model.engine.automationPaused {
          String(localized: "automation paused")
        } else {
          model.triggerStatuses[rule.id]
        }
      let title = status.map { "\(rule.name) (\($0))" } ?? rule.name
      submenu.addItem(
        action(title, state: rule.enabled) {
          guard var edited = model.triggerRules.first(where: { $0.id == rule.id }) else { return }
          edited.enabled = !rule.enabled
          do { try model.saveTrigger(edited) } catch { model.message = error.localizedDescription }
          model.onChange?()
        })
    }
    if rules.count > triggerLimit {
      submenu.addItem(
        action(
          String(localized: "\(String(rules.count - triggerLimit)) more in Dilated…"),
          body: openTriggers))
    }
    submenu.addItem(.separator())
    let enabled = rules.filter(\.enabled)
    if !enabled.isEmpty {
      submenu.addItem(
        action(String(localized: "Pause all for 1 hour")) {
          model.pauseAllTriggers(until: Date().addingTimeInterval(3600))
        })
      submenu.addItem(
        action(String(localized: "Pause all until tomorrow")) {
          let calendar = Calendar.current
          model.pauseAllTriggers(
            until: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))
              ?? Date().addingTimeInterval(86400))
        })
    }
    if enabled.contains(where: { $0.pausedUntil.map { $0 > now } ?? false }) {
      submenu.addItem(action(String(localized: "Resume triggers")) { model.resumePausedTriggers() })
    }
    submenu.addItem(
      action(String(localized: "Triggers on"), state: model.settings.triggersEnabled) {
        do { try model.setTriggersEnabled(!model.settings.triggersEnabled) } catch {
          model.message = error.localizedDescription
        }
        model.onChange?()
      })
    submenu.addItem(action(String(localized: "Edit Triggers…"), body: openTriggers))
    let item = NSMenuItem(title: String(localized: "Triggers"), action: nil, keyEquivalent: "")
    item.submenu = submenu
    return item
  }

  private static func pauseEnd(_ date: Date, now: Date) -> String {
    Calendar.current.isDate(date, inSameDayAs: now)
      ? date.formatted(date: .omitted, time: .shortened)
      : date.formatted(date: .abbreviated, time: .shortened)
  }

  static let updatesIdentifier = NSUserInterfaceItemIdentifier("dilated.updates")

  private static func updatesItem(model: AppModel) -> NSMenuItem {
    let item = action(updatesTitle(model)) { model.updater.checkForUpdates() }
    item.identifier = updatesIdentifier
    item.isEnabled = model.updater.canCheckForUpdates
    return item
  }

  private static func updatesTitle(_ model: AppModel) -> String {
    model.updater.hasUpdate
      ? String(localized: "Update Available…") : String(localized: "Check for Updates…")
  }

  private static func supportItem() -> NSMenuItem {
    let submenu = NSMenu(title: SupportLinks.menuTitle)
    submenu.autoenablesItems = false
    for destination in SupportLinks.all {
      submenu.addItem(action(destination.title) { NSWorkspace.shared.open(destination.url) })
    }
    let item = NSMenuItem(title: SupportLinks.menuTitle, action: nil, keyEquivalent: "")
    item.submenu = submenu
    return item
  }

  static func refreshStatus(in menu: NSMenu, model: AppModel) {
    menu.items.first?.title = model.statusText
    menu.items.first { $0.keyEquivalent == "d" }?.title =
      model.engine.holds.isEmpty ? String(localized: "Keep Awake") : ShortcutAction.stop.label
    if let updates = menu.items.first(where: { $0.identifier == updatesIdentifier }) {
      updates.title = updatesTitle(model)
      updates.isEnabled = model.updater.canCheckForUpdates
    }
  }

  private static func information(_ title: String) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
  }

  private static func chooseDownload(model: AppModel, folder: Bool) {
    let panel = NSOpenPanel()
    panel.title =
      folder
      ? String(localized: "Choose a download folder")
      : String(localized: "Choose a downloading file")
    panel.message =
      folder
      ? String(localized: "Watch .crdownload, .part, .download and .partial items in this folder.")
      : String(localized: "Watch this file until it stops changing.")
    panel.canChooseFiles = !folder
    panel.canChooseDirectories = folder
    panel.allowsMultipleSelection = false
    panel.prompt = String(localized: "Choose")
    NSApp.activate()
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let alert = NSAlert()
    alert.messageText = String(localized: "Keep awake while downloading")
    alert.informativeText = String(
      localized: """
        End this hold after the download stops changing for this many seconds (5–3600). \
        A stalled download also ends the hold. Other awake holds keep running.
        """)
    let input = NSTextField(string: "30")
    input.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    input.setAccessibilityLabel(String(localized: "Seconds without download activity"))
    alert.accessoryView = input
    alert.addButton(withTitle: String(localized: "Keep Awake"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    alert.window.initialFirstResponder = input
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    do {
      guard let seconds = Int(input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
        (5...3600).contains(seconds)
      else { throw DownloadInputError() }
      try model.startDownload(
        DownloadTarget(url: URL(fileURLWithPath: url.path), mode: folder ? .folder : .file),
        quietSeconds: Double(seconds))
    } catch { model.message = error.localizedDescription }
    model.onChange?()
  }

  private static func prompt(model: AppModel, until: Bool) {
    let alert = NSAlert()
    alert.messageText =
      until ? String(localized: "Keep awake until") : String(localized: "Keep awake for")
    alert.informativeText =
      until
      ? String(
        localized: "Enter a time such as 17:00, 5pm or tomorrow 9am. A past time means tomorrow.")
      : String(localized: "Enter 90m, 2h30, for 1 hour or until 5pm.")
    let input = NSTextField(string: until ? "17:00" : "90m")  // not localized: parsed as input
    input.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    alert.accessoryView = input
    alert.addButton(withTitle: String(localized: "Keep Awake"))
    alert.addButton(withTitle: String(localized: "Cancel"))
    NSApp.activate()
    alert.window.initialFirstResponder = input
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    applyDurationInput(model: model, text: input.stringValue, until: until)
  }

  static func applyDurationInput(
    model: AppModel, text: String, until: Bool, now: Date = Date(), calendar: Calendar = .current
  ) {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let phrase = until && !value.lowercased().hasPrefix("until ") ? "until " + value : value
    do {
      model.start(
        duration: try TimeInput.sessionDuration(phrase, now: now, calendar: calendar))
    } catch WakeError.invalidDuration where phrase.lowercased().hasPrefix("until") {
      model.message = String(
        localized: "That time isn’t clear. Use a time such as 5pm, 17:00 or tomorrow 9am.")
    } catch { model.message = error.localizedDescription }
  }
}

private struct DownloadInputError: LocalizedError {
  var errorDescription: String? {
    String(localized: "Choose an inactivity interval from 5 seconds to 1 hour.")
  }
}
