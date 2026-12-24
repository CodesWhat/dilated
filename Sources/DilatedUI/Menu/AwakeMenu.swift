// NSMenu composition follows CodesWhat/Mouthtype's DailyMenu, Scott Benson, MIT.
import AppKit
import DilatedCore

@MainActor private final class MenuCommand: NSObject {
  let body: () -> Void
  init(_ body: @escaping () -> Void) { self.body = body }
  @objc func runCommand() { body() }
}

@MainActor enum AwakeMenu {
  static func durationTitle(_ minutes: Int) -> String {
    if minutes >= 60 && minutes % 60 == 0 {
      return "\(minutes / 60) hour\(minutes == 60 ? "" : "s")"
    }
    return "\(minutes) minute\(minutes == 1 ? "" : "s")"
  }

  static func action(
    _ title: String, key: String = "", state: Bool = false, body: @escaping () -> Void
  ) -> NSMenuItem {
    let command = MenuCommand(body)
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
    #if !MAS_CHANNEL
      let agents = model.agentMenuTitles
      if !agents.isEmpty {
        let item = NSMenuItem(title: "Agent activity", action: nil, keyEquivalent: "")
        let activity = NSMenu()
        activity.autoenablesItems = false
        for title in agents { activity.addItem(information(title)) }
        item.submenu = activity
        menu.addItem(item)
      }
    #endif
    if model.closedLid.active { menu.addItem(information("Closed-lid armed")) }
    if model.engine.automationPaused { menu.addItem(information("Automation paused")) }
    if let armed = model.engine.leavingAction { menu.addItem(information(armed.armedTitle)) }
    if let attention = model.attention { menu.addItem(information(attention)) }
    menu.addItem(.separator())
    menu.addItem(
      action(model.engine.holds.isEmpty ? "Keep Awake" : ShortcutAction.stop.label, key: "d") {
        model.toggle()
      })
    if model.engine.automationPaused {
      menu.addItem(action("Resume automation") { model.resumeAutomation() })
    }
    let durations = NSMenu()
    durations.autoenablesItems = false
    for minutes in model.settings.presets {
      let title = durationTitle(minutes)
      durations.addItem(action(title) { model.start(duration: Double(minutes * 60)) })
    }
    durations.addItem(.separator())
    durations.addItem(action("For a duration…") { prompt(model: model, until: false) })
    durations.addItem(action("Until a time…") { prompt(model: model, until: true) })
    durations.addItem(action("Indefinitely") { model.start() })
    durations.addItem(.separator())
    durations.addItem(
      action("While a file downloads…") { chooseDownload(model: model, folder: false) })
    durations.addItem(
      action("While a folder downloads…") { chooseDownload(model: model, folder: true) })
    durations.addItem(runningAppsItem(model: model))
    let durationItem = NSMenuItem(title: "Keep awake for", action: nil, keyEquivalent: "")
    durationItem.submenu = durations
    menu.addItem(durationItem)
    if !model.engine.holds.isEmpty {
      let reasons = NSMenu()
      reasons.autoenablesItems = false
      for hold in model.engine.holds.prefix(6) {
        let remaining =
          hold.expiry.map { AppModel.remaining(until: $0, now: model.now) + " left" }
          ?? "Indefinite"
        reasons.addItem(action("End \(hold.label) (\(remaining))") { model.stop(id: hold.id) })
      }
      if model.engine.holds.count > 6 {
        reasons.addItem(
          action("\(model.engine.holds.count - 6) more in Settings…", body: openSettings))
      }
      let item = NSMenuItem(title: "Awake reasons", action: nil, keyEquivalent: "")
      item.submenu = reasons
      menu.addItem(item)
    }
    let timed = model.engine.holds.filter { $0.expiry != nil }
    if !timed.isEmpty {
      let extend = NSMenu()
      extend.autoenablesItems = false
      for hold in timed {
        for seconds in [900.0, 3600.0] {
          let label = timed.count == 1 ? "" : "\(hold.label): "
          extend.addItem(
            action("\(label)+\(seconds == 900 ? "15 minutes" : "1 hour")") {
              model.extend(id: hold.id, seconds: seconds)
            })
        }
      }
      let item = NSMenuItem(title: "Extend", action: nil, keyEquivalent: "")
      item.submenu = extend
      menu.addItem(item)
    }
    if let hold = model.engine.holds.last(where: { $0.source == .manual })
      ?? model.engine.holds.last
    {
      menu.addItem(
        action("Allow display sleep for \(hold.label)", state: !hold.displayAwake) {
          model.setDisplayAwake(id: hold.id, enabled: !hold.displayAwake)
        })
      let lid = action("Work with lid closed for \(hold.label)", state: hold.closedLid == true) {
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
      menu.addItem(action("Sleep now") { Task { await model.sleepNow() } })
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
    menu.addItem(action("Why is my Mac awake?", body: openInspector))
    let settings = action("Settings…", key: ",", body: openSettings)
    #if MAS_CHANNEL
      menu.addItem(settings)
    #else
      let updates = model.updater.isAvailable ? updatesItem(model: model) : nil
      // A found update sits above Settings so it isn't missed; otherwise the check stays below.
      if model.updater.hasUpdate, let updates { menu.addItem(updates) }
      menu.addItem(settings)
      if !model.updater.hasUpdate, let updates { menu.addItem(updates) }
    #endif
    menu.addItem(action("About Dilated", body: openAbout))
    #if !MAS_CHANNEL
      menu.addItem(supportItem())
    #endif
    menu.addItem(action("Quit Dilated", key: "q") { NSApp.terminate(nil) })
    return menu
  }

  private static let appRunLimit = 12
  private static let triggerLimit = 8

  private static func leavingItem(model: AppModel) -> NSMenuItem {
    let submenu = NSMenu()
    submenu.autoenablesItems = false
    for choice in LeavingAction.offered {
      submenu.addItem(
        action(choice.title) {
          do { try model.leaveWhenIdle(choice) } catch {
            model.message = error.localizedDescription
          }
        })
    }
    let item = NSMenuItem(title: "When holds finish", action: nil, keyEquivalent: "")
    item.submenu = submenu
    return item
  }

  private static func runningAppsItem(model: AppModel) -> NSMenuItem {
    let submenu = NSMenu()
    submenu.autoenablesItems = false
    let apps = RunningApp.menuList(model.runningApps.list(), limit: appRunLimit)
    if apps.isEmpty { submenu.addItem(information("No apps running")) }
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
    let item = NSMenuItem(title: "While an app runs", action: nil, keyEquivalent: "")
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
          "paused until \(pauseEnd(until, now: now))"
        } else if model.engine.automationPaused {
          "automation paused"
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
        action("\(rules.count - triggerLimit) more in Settings…", body: openTriggers))
    }
    submenu.addItem(.separator())
    let enabled = rules.filter(\.enabled)
    if !enabled.isEmpty {
      submenu.addItem(
        action("Pause all for 1 hour") {
          model.pauseAllTriggers(until: Date().addingTimeInterval(3600))
        })
      submenu.addItem(
        action("Pause all until tomorrow") {
          let calendar = Calendar.current
          model.pauseAllTriggers(
            until: calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: Date()))
              ?? Date().addingTimeInterval(86400))
        })
    }
    if enabled.contains(where: { $0.pausedUntil.map { $0 > now } ?? false }) {
      submenu.addItem(action("Resume triggers") { model.resumePausedTriggers() })
    }
    submenu.addItem(
      action("Triggers on", state: model.settings.triggersEnabled) {
        do { try model.setTriggersEnabled(!model.settings.triggersEnabled) } catch {
          model.message = error.localizedDescription
        }
        model.onChange?()
      })
    submenu.addItem(action("Edit Triggers…", body: openTriggers))
    let item = NSMenuItem(title: "Triggers", action: nil, keyEquivalent: "")
    item.submenu = submenu
    return item
  }

  private static func pauseEnd(_ date: Date, now: Date) -> String {
    Calendar.current.isDate(date, inSameDayAs: now)
      ? date.formatted(date: .omitted, time: .shortened)
      : date.formatted(date: .abbreviated, time: .shortened)
  }

  #if !MAS_CHANNEL
    static let updatesIdentifier = NSUserInterfaceItemIdentifier("dilated.updates")

    private static func updatesItem(model: AppModel) -> NSMenuItem {
      let item = action(updatesTitle(model)) { model.updater.checkForUpdates() }
      item.identifier = updatesIdentifier
      item.isEnabled = model.updater.canCheckForUpdates
      return item
    }

    private static func updatesTitle(_ model: AppModel) -> String {
      model.updater.hasUpdate ? "Update Available…" : "Check for Updates…"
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
  #endif

  static func refreshStatus(in menu: NSMenu, model: AppModel) {
    menu.items.first?.title = model.statusText
    menu.items.first { $0.keyEquivalent == "d" }?.title =
      model.engine.holds.isEmpty ? "Keep Awake" : ShortcutAction.stop.label
    #if !MAS_CHANNEL
      if let updates = menu.items.first(where: { $0.identifier == updatesIdentifier }) {
        updates.title = updatesTitle(model)
        updates.isEnabled = model.updater.canCheckForUpdates
      }
    #endif
  }

  private static func information(_ title: String) -> NSMenuItem {
    let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
    item.isEnabled = false
    return item
  }

  private static func chooseDownload(model: AppModel, folder: Bool) {
    let panel = NSOpenPanel()
    panel.title = folder ? "Choose a download folder" : "Choose a downloading file"
    panel.message =
      folder
      ? "Watch .crdownload, .part, .download and .partial items in this folder."
      : "Watch this file until it stops changing."
    panel.canChooseFiles = !folder
    panel.canChooseDirectories = folder
    panel.allowsMultipleSelection = false
    panel.prompt = "Choose"
    NSApp.activate()
    guard panel.runModal() == .OK, let url = panel.url else { return }
    let alert = NSAlert()
    alert.messageText = "Keep awake while downloading"
    alert.informativeText =
      "End this hold after the download stops changing for this many seconds (5–3600). "
      + "A stalled download also ends the hold. Other awake holds keep running."
    let input = NSTextField(string: "30")
    input.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    input.setAccessibilityLabel("Seconds without download activity")
    alert.accessoryView = input
    alert.addButton(withTitle: "Keep Awake")
    alert.addButton(withTitle: "Cancel")
    alert.window.initialFirstResponder = input
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    do {
      guard let seconds = Int(input.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)),
        (5...3600).contains(seconds)
      else { throw DownloadInputError() }
      try model.startDownload(
        DownloadTargetRecord(chosen: url, isFolder: folder), quietSeconds: Double(seconds))
    } catch { model.message = error.localizedDescription }
    model.onChange?()
  }

  private static func prompt(model: AppModel, until: Bool) {
    let alert = NSAlert()
    alert.messageText = until ? "Keep awake until" : "Keep awake for"
    alert.informativeText =
      until
      ? "Enter a time such as 17:00, 5pm or tomorrow 9am. A past time means tomorrow."
      : "Enter 90m, 2h30, for 1 hour or until 5pm."
    let input = NSTextField(string: until ? "17:00" : "90m")
    input.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
    alert.accessoryView = input
    alert.addButton(withTitle: "Keep Awake")
    alert.addButton(withTitle: "Cancel")
    NSApp.activate()
    alert.window.initialFirstResponder = input
    guard alert.runModal() == .alertFirstButtonReturn else { return }
    applyDurationInput(model: model, text: input.stringValue, until: until)
  }

  static func applyDurationInput(model: AppModel, text: String, until: Bool) {
    do {
      let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
      let seconds: TimeInterval
      if until, let date = try? TimeInput.until(value) {
        seconds = date.timeIntervalSinceNow
      } else {
        let phrase = until && !value.lowercased().hasPrefix("until ") ? "until " + value : value
        seconds = try TimeInput.sessionDuration(phrase)
      }
      model.start(duration: seconds)
    } catch { model.message = error.localizedDescription }
  }
}

private struct DownloadInputError: LocalizedError {
  var errorDescription: String? { "Choose an inactivity interval from 5 seconds to 1 hour." }
}
