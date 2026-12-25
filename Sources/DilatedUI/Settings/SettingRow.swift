import DilatedControl
import Foundation

/// Every setting row in the window. The screens build their rows from this list and search reads it, so a row
/// can't be on screen without being findable.
enum SettingRow: Hashable, Sendable {
  // General
  case launchAtLogin, keepAwakeAtLaunch, keepAwakeAfterWake, showInDock, menuClicks, globalShortcut
  case movePreferences, appUpdates, checkAutomatically
  // Keep awake
  case keepAwakeFor, durationPresets, mouseJiggler, displaySleep, screenSaverWhileAwake
  case screenSaverAfter, lockWithScreenSaver
  // Battery and safety
  case batteryFloor, ignoreFloorOnAC, heatStop, overrideLowPower, stopOnSleep, stopOnUserSwitch
  case resumeOnReturn, stopOnScreenLock, stopOnBattery
  // Menu bar
  case menuBarClicks, preview, menuBarIcon, customPNGs, activePNG, idlePNG, animation
  case sessionTime, timeFormat, seconds, endTimeClock, timeTextSize, dimIdle
  // Shortcuts
  case shortcut(ShortcutAction)
  // Notifications
  case showNotifications, sessionStarts, sessionEnds, triggerStarts, triggerEnds, safetyStops
  case includeAutomation, reminder, expiryWarnings, warningLeadTime
  case sound(FeedbackCue)
  // Drives
  case driveAlive, writeInterval, volumeDefault, chooseVolumes
  // Advanced
  case automationLinks, automationPaused, commandLineTool, commandLineExamples, eventActions
  case activeAssertions, powerSource, battery, exportDiagnostics, resetPreferences
  // About
  case version, aboutUpdates
  case link(Int)
  // Agents
  case releaseWhileWaiting
  case agent(AgentHookTool)
  // Closed lid
  case closedLidPermission, checkPermission, sleepRecovery, oldHelper, powerSetting, lid
  case closedLidFloor, closedLidMinutes, closedLidACOnly, closedLidSound, lidScreenSaver, lockDelay
  case lidLinks
  // Triggers
  case enableTriggers, automationState, restoreTriggers, armClosedLid
  // History
  case saveHistory, recordPower, retention

  static var all: [SettingRow] {
    var general: [SettingRow] = [
      .launchAtLogin, .keepAwakeAtLaunch, .keepAwakeAfterWake, .showInDock, .menuClicks,
      .globalShortcut, .movePreferences,
    ]
    var keepAwake: [SettingRow] = [
      .keepAwakeFor, .durationPresets, .displaySleep, .screenSaverWhileAwake, .screenSaverAfter,
      .lockWithScreenSaver,
    ]
    var advanced: [SettingRow] = [
      .automationLinks, .automationPaused, .eventActions, .activeAssertions, .powerSource,
      .battery, .exportDiagnostics, .resetPreferences,
    ]
    var about: [SettingRow] = [.version]
    about += AboutInfo.links.indices.map { .link($0) }
    var closedLid: [SettingRow] = [
      .closedLidPermission, .checkPermission, .sleepRecovery, .powerSetting, .lid,
      .closedLidFloor, .closedLidMinutes, .closedLidACOnly, .closedLidSound, .lidLinks,
    ]
    var agents: [SettingRow] = []
    #if !MAS_CHANNEL
      general += [.appUpdates, .checkAutomatically]
      keepAwake.insert(.mouseJiggler, at: 2)
      advanced += [.commandLineTool, .commandLineExamples]
      about.append(.aboutUpdates)
      closedLid += [.oldHelper, .lidScreenSaver, .lockDelay]
      agents = [.releaseWhileWaiting] + AgentHookTool.allCases.map { .agent($0) }
    #endif
    let safety: [SettingRow] = [
      .batteryFloor, .ignoreFloorOnAC, .heatStop, .overrideLowPower, .stopOnSleep,
      .stopOnUserSwitch, .resumeOnReturn, .stopOnScreenLock, .stopOnBattery,
    ]
    let menuBar: [SettingRow] = [
      .menuBarClicks, .preview, .menuBarIcon, .customPNGs, .activePNG, .idlePNG, .animation,
      .sessionTime, .timeFormat, .seconds, .endTimeClock, .timeTextSize, .dimIdle,
    ]
    let shortcuts: [SettingRow] = ShortcutAction.allCases.map { .shortcut($0) }
    var notifications: [SettingRow] = [
      .showNotifications, .sessionStarts, .sessionEnds, .triggerStarts, .triggerEnds,
      .safetyStops, .includeAutomation, .reminder, .expiryWarnings, .warningLeadTime,
    ]
    notifications += FeedbackCue.allCases.map { .sound($0) }
    let drives: [SettingRow] = [.driveAlive, .writeInterval, .volumeDefault, .chooseVolumes]
    let triggers: [SettingRow] = [
      .enableTriggers, .automationState, .restoreTriggers, .armClosedLid,
    ]
    let history: [SettingRow] = [.saveHistory, .recordPower, .retention]
    return general + keepAwake + safety + menuBar + shortcuts + notifications + drives + advanced
      + about + triggers + agents + closedLid + history
  }

  /// The screen the row is on.
  var page: SettingsPage {
    switch self {
    case .launchAtLogin, .keepAwakeAtLaunch, .keepAwakeAfterWake, .showInDock, .menuClicks,
      .globalShortcut, .movePreferences, .appUpdates, .checkAutomatically:
      .general
    case .keepAwakeFor, .durationPresets, .mouseJiggler, .displaySleep, .screenSaverWhileAwake,
      .screenSaverAfter, .lockWithScreenSaver:
      .keepAwake
    case .batteryFloor, .ignoreFloorOnAC, .heatStop, .overrideLowPower, .stopOnSleep,
      .stopOnUserSwitch, .resumeOnReturn, .stopOnScreenLock, .stopOnBattery:
      .safety
    case .menuBarClicks, .preview, .menuBarIcon, .customPNGs, .activePNG, .idlePNG, .animation,
      .sessionTime, .timeFormat, .seconds, .endTimeClock, .timeTextSize, .dimIdle:
      .menuBar
    case .shortcut: .hotKeys
    case .showNotifications, .sessionStarts, .sessionEnds, .triggerStarts, .triggerEnds,
      .safetyStops, .includeAutomation, .reminder, .expiryWarnings, .warningLeadTime, .sound:
      .notifications
    case .driveAlive, .writeInterval, .volumeDefault, .chooseVolumes: .driveAlive
    case .automationLinks, .automationPaused, .commandLineTool, .commandLineExamples,
      .eventActions, .activeAssertions, .powerSource, .battery, .exportDiagnostics,
      .resetPreferences:
      .advanced
    case .version, .aboutUpdates, .link: .about
    case .releaseWhileWaiting, .agent: .agents
    case .closedLidPermission, .checkPermission, .sleepRecovery, .oldHelper, .powerSetting, .lid,
      .closedLidFloor, .closedLidMinutes, .closedLidACOnly, .closedLidSound, .lidScreenSaver,
      .lockDelay, .lidLinks:
      .closedLid
    case .enableTriggers, .automationState, .restoreTriggers, .armClosedLid: .triggers
    case .saveHistory, .recordPower, .retention: .statistics
    }
  }

  var title: String {
    switch self {
    case .launchAtLogin: String(localized: "Launch at login")
    case .keepAwakeAtLaunch: String(localized: "Keep awake at launch")
    case .keepAwakeAfterWake: String(localized: "Keep awake after wake")
    case .showInDock: String(localized: "Show in Dock")
    case .menuClicks, .menuBarClicks: String(localized: "Menu bar clicks")
    case .globalShortcut: String(localized: "Global shortcut")
    case .movePreferences: String(localized: "Move preferences to another Mac")
    case .appUpdates, .aboutUpdates: String(localized: "App updates")
    case .checkAutomatically: String(localized: "Check automatically")
    case .keepAwakeFor: String(localized: "Keep awake for")
    case .durationPresets: String(localized: "Duration presets")
    case .mouseJiggler: String(localized: "Mouse jiggler")
    case .displaySleep: String(localized: "Allow display sleep")
    case .screenSaverWhileAwake: String(localized: "Start screen saver while keeping awake")
    case .screenSaverAfter: String(localized: "Screen saver after")
    case .lockWithScreenSaver: String(localized: "Lock when the screen saver starts")
    case .batteryFloor: String(localized: "Battery floor")
    case .ignoreFloorOnAC: String(localized: "Ignore battery floor on AC")
    case .heatStop: String(localized: "Stop when the Mac gets too hot")
    case .overrideLowPower: String(localized: "Override Low Power Mode")
    case .stopOnSleep: String(localized: "Stop when the Mac sleeps")
    case .stopOnUserSwitch: String(localized: "Stop when switching users")
    case .resumeOnReturn: String(localized: "Resume when you return")
    case .stopOnScreenLock: String(localized: "Stop when the screen locks")
    case .stopOnBattery: String(localized: "Stop when switching to battery")
    case .preview: String(localized: "Preview")
    case .menuBarIcon: String(localized: "Menu bar icon")
    case .customPNGs: String(localized: "Use custom PNGs")
    case .activePNG: String(localized: "Active PNG")
    case .idlePNG: String(localized: "Idle PNG (optional)")
    case .animation: String(localized: "Animation")
    case .sessionTime: String(localized: "Show session time")
    case .timeFormat: String(localized: "Time format")
    case .seconds: String(localized: "Seconds")
    case .endTimeClock: String(localized: "End-time clock")
    case .timeTextSize: String(localized: "Time text size")
    case .dimIdle: String(localized: "Dim the glyph when idle")
    case .shortcut(let action): action.label
    case .showNotifications: String(localized: "Show notifications")
    case .sessionStarts: String(localized: "Session starts")
    case .sessionEnds: String(localized: "Session ends")
    case .triggerStarts: String(localized: "Trigger starts")
    case .triggerEnds: String(localized: "Trigger ends")
    case .safetyStops: String(localized: "Safety stops")
    case .includeAutomation: String(localized: "Include agent and script activity")
    case .reminder: String(localized: "Remind me while awake")
    case .expiryWarnings: String(localized: "Warn before a timed hold ends")
    case .warningLeadTime: String(localized: "Warning lead time")
    case .sound(let cue): String(localized: cue.title)
    case .driveAlive: String(localized: "Enable Keep Drives Awake")
    case .writeInterval: String(localized: "Write interval")
    case .volumeDefault: String(localized: "Default for volumes")
    case .chooseVolumes: String(localized: "Choose volumes")
    case .automationLinks: String(localized: "Allow automation links")
    case .automationPaused: String(localized: "Automation paused")
    case .commandLineTool: String(localized: "Command line tool")
    case .commandLineExamples: String(localized: "Command line examples")
    case .eventActions: String(localized: "When something happens")
    case .activeAssertions: String(localized: "Active power assertions")
    case .powerSource: String(localized: "Power source")
    case .battery: String(localized: "Battery")
    case .exportDiagnostics: String(localized: "Export diagnostics")
    case .resetPreferences: String(localized: "Reset preferences")
    case .version: String(localized: "Copy Version")
    case .link(let index): AboutInfo.links[index].title
    case .releaseWhileWaiting: String(localized: "Release while waiting for input")
    case .agent(let tool):
      tool == .opencode
        ? String(localized: "OpenCode plugin") : String(localized: "\(tool.title) hooks")
    case .closedLidPermission: String(localized: "Permission")
    case .checkPermission: String(localized: "Check permission")
    case .sleepRecovery: String(localized: "Restore normal sleep")
    case .oldHelper: String(localized: "Old helper removed")
    case .powerSetting: String(localized: "Power setting")
    case .lid: String(localized: "Lid")
    case .closedLidFloor: String(localized: "Closed-lid battery floor")
    case .closedLidMinutes: String(localized: "Maximum time closed on battery")
    case .closedLidACOnly: String(localized: "Require a power adapter")
    case .closedLidSound: String(localized: "Play a sound when closed-lid stops")
    case .lidScreenSaver: String(localized: "Start screen saver when the lid closes")
    case .lockDelay: String(localized: "Lock delay")
    case .lidLinks: String(localized: "Allow closed-lid automation links")
    case .enableTriggers: String(localized: "Enable triggers")
    case .automationState: String(localized: "Automation running")
    case .restoreTriggers: String(localized: "Triggers couldn't be loaded")
    case .armClosedLid: String(localized: "Closed-lid automation off")
    case .saveHistory: String(localized: "Save awake history")
    case .recordPower: String(localized: "Record sleep and wake")
    case .retention: String(localized: "Keep recent history")
    }
  }

  /// The listed detail. Rows that report live state pass their own.
  var detail: String? {
    let text: LocalizedStringResource
    switch self {
    case .keepAwakeAfterWake: text = "Respects your automation pause and safety limits."
    case .globalShortcut:
      text =
        "Starts with your default duration, or stops all app-managed holds. Stopping also pauses automation."
    case .movePreferences:
      text =
        "Transfer timer and appearance preferences with built-in icons. Custom PNGs stay local."
    case .checkAutomatically: text = "Downloading and installing always asks first."
    case .durationPresets:
      text = "Minutes, separated by commas. Saved when you press Return or leave the field."
    case .mouseJiggler:
      text =
        "After a minute of inactivity, move the pointer one pixel and back. This can delay automatic lock. Turns off when the last hold ends."
    case .displaySleep: text = "Your Mac keeps working while the screen sleeps."
    case .screenSaverWhileAwake:
      text = "Starts it once when you've been idle this long and a hold keeps the display awake."
    case .lockWithScreenSaver:
      text =
        "The Mac locks when the screen saver starts if \"Require password after screen saver begins or display is turned off\" is on and set to Immediately in System Settings > Lock Screen."
    case .batteryFloor:
      text = "Ends awake holds below this level. Start Anyway overrides it for one hold."
    case .ignoreFloorOnAC:
      text =
        "Allows holds below the floor while connected to power. Closed-lid limits are separate."
    case .heatStop:
      text =
        "Ends every hold when macOS reports serious thermal pressure. Closed-lid has its own heat limit, which is always on."
    case .overrideLowPower:
      text =
        "New holds can continue in Low Power Mode, including agent work. The battery floor still applies."
    case .stopOnSleep: text = "Applies to every system sleep."
    case .resumeOnReturn:
      text =
        "Restores the holds that were running when you switched away, with their original deadlines, and re-checks triggers. Closed-lid is never restored."
    case .stopOnBattery: text = "When the Mac disconnects from AC power."
    case .animation:
      text = "Custom and Cat cans icons stay still. Reduce Motion always uses a still frame."
    case .seconds:
      text = "Format default preserves the usual display. Clock without seconds uses hours:minutes."
    case .endTimeClock: text = "Only changes end time, not countdown durations."
    case .timeTextSize: text = "Time beside the menu bar icon."
    case .shortcut(.toggle):
      text = "Starts the default duration or stops all app-managed holds and pauses automation."
    case .safetyStops:
      text =
        "Battery, heat, Low Power Mode and closed-lid safety stops can send banners even when session and trigger end alerts are off."
    case .includeAutomation: text = "Starts, ends and extension sounds. Lease renewals stay quiet."
    case .reminder: text = "For any active hold. Off means no reminders."
    case .expiryWarnings:
      text = "The banner lets you extend that hold by 15 minutes or 1 hour, or end it."
    case .driveAlive:
      text = "Write a few bytes to the selected volumes, then remove the temporary file."
    case .volumeDefault: text = "Each selected volume can override this."
    case .automationLinks:
      text = "Allows dilated://awake, dilated://stop and dilated://toggle links."
    case .automationPaused:
      text =
        "Automation can’t start or renew holds. Enabled Stop and Toggle links can still end active holds."
    case .commandLineTool:
      text = "Install into ~/.local/bin. Add that directory to your PATH if needed."
    case .exportDiagnostics:
      text =
        "Saves one JSON file for a bug report: version, macOS, settings, trigger names and status, closed-lid state, recent history and this session's log. Home folders are shortened to ~, agent holds show only the agent name, and hook commands are never included. Hold labels and trigger names you typed are kept, so review the file before sharing."
    case .resetPreferences:
      text =
        "Saves a private copy of your current settings, then restores defaults. Running holds, triggers and history are kept, and nothing new starts. If closed-lid mode is on, it's turned off first."
    case .releaseWhileWaiting:
      text =
        "End only the waiting agent’s hold. A new prompt starts another hold. Most agents don’t report your answer, so set this longer than your longest command."
    case .closedLidFloor: text = "Always applies. Minimum 10%, even with other overrides."
    case .closedLidMinutes:
      text =
        "Counts while the lid is closed on battery. Reopening the lid or connecting power resets this limit."
    case .lidScreenSaver: text = "Only while closed-lid is armed. Your Mac keeps working."
    case .lidLinks:
      text =
        "Allows lid=closed in dilated:// links. Any website can open these links. Stop still pauses all automation."
    case .enableTriggers:
      text =
        "Turn all triggers on or off while keeping each rule's settings. Stop still pauses automation."
    case .automationState:
      text =
        "Stops all app-managed holds, including manual timers. Automation stays paused across restarts. You can start a new manual timer."
    case .restoreTriggers: text = "An earlier copy of your automation rules is available."
    case .armClosedLid:
      text =
        "Set up closed-lid permission in Closed Lid first. Arming is never saved across relaunch."
    case .saveHistory: text = "Stored only on this Mac. No analytics or uploads."
    case .recordPower:
      text = "Saves events while Dilated is running, with its holds and any cause macOS reports."
    case .retention:
      text =
        "Up to 2,000 completed reasons (2 MB), 1,024 active reasons and 2,000 sleep and wake events (2 MB)."
    case .link(let index): return AboutInfo.links[index].detail
    default: return nil
    }
    return String(localized: text)
  }
}

/// Search over every row's title and detail, in the running language.
enum SettingsSearch {
  static func matches(_ query: String, _ text: String, locale: Locale = .current) -> Bool {
    text.range(of: query, options: [.caseInsensitive, .diacriticInsensitive], locale: locale) != nil
  }

  @MainActor static func results(_ query: String, model: AppModel) -> [SettingRow] {
    let query = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !query.isEmpty else { return [] }
    return SettingRow.all.filter { row in
      (matches(query, row.title) || row.detail.map { matches(query, $0) } == true)
        && isOffered(row, model: model)
    }
  }

  /// Rows that only report a state aren't offered while that state doesn't hold.
  @MainActor static func isOffered(_ row: SettingRow, model: AppModel) -> Bool {
    switch row {
    case .automationPaused: return model.engine.automationPaused
    case .restoreTriggers: return model.triggerRecovery != nil
    case .armClosedLid: return model.triggerRules.contains { $0.closedLid }
    case .sleepRecovery: return model.closedLidPermission.recoveryTitle != nil
    case .powerSetting, .lid: return model.closedLid.state != nil
    case .oldHelper:
      #if MAS_CHANNEL
        return false
      #else
        return model.helperMigration.record != nil
      #endif
    default: return true
    }
  }

  /// Where to scroll for a row another setting is hiding.
  @MainActor static func anchor(_ row: SettingRow, model: AppModel) -> SettingRow {
    let settings = model.settings
    switch row {
    case .timeFormat, .seconds, .timeTextSize:
      return settings.countdown ? row : .sessionTime
    case .endTimeClock:
      if !settings.countdown { return .sessionTime }
      return settings.countdownFormat == .endTime ? row : .timeFormat
    case .activePNG, .idlePNG:
      let custom =
        settings.customGlyph != nil || settings.customIdleGlyph != nil || settings.useCustomGlyph
      return custom ? row : .customPNGs
    case .checkAutomatically: return model.updater.isAvailable ? row : .appUpdates
    default: return row
    }
  }
}
