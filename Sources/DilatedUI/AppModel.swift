import AppKit
import DilatedControl
import DilatedCore
import Foundation
import IOKit.ps
import Observation
import os

public enum SystemTransition: Sendable {
  case sleep, userSwitch, userReturn, screenLock, batteryPower
}

/// Reports the moment the Mac moves from AC to battery. The first reading only sets the baseline, so
/// launching on battery, or a repeated battery reading, never reports a transition.
struct BatteryTransitionDetector: Equatable, Sendable {
  private var wasOnBattery: Bool?
  init(initial: Bool? = nil) { wasOnBattery = initial }
  /// Records `onBattery` and returns true only when the previous reading was AC and this one is battery.
  mutating func update(onBattery: Bool) -> Bool {
    defer { wasOnBattery = onBattery }
    return wasOnBattery == false && onBattery
  }
}

public struct AppSettings: Codable, Equatable, Sendable {
  public var defaultMinutes = 0
  public var allowDisplaySleep = true
  public var screenSaverAfterIdle = false
  public var screenSaverIdleMinutes = 5
  public var glyph = Glyph.bugEyes
  public var useCustomGlyph = false
  public var customGlyph: CustomGlyph?
  public var customIdleGlyph: CustomGlyph?
  public var customGlyphDimIdle = true
  public var motion = Motion.subtle
  public var countdown = false
  public var countdownFormat = CountdownFormat.compact
  public var countdownSeconds = CountdownSeconds.automatic
  public var countdownHourCycle = CountdownHourCycle.system
  public var countdownTextSize = CountdownTextSize.standard
  public var swapClicks = false
  public var lowOpacityIdle = false
  public var batteryFloor = 0
  public var batteryFloorIgnoresAC = true
  public var overrideLowPower = false
  /// A safety limit for this Mac: left out of the preferences file, like the battery floor.
  public var heatStop = false
  public var startAtLaunch = false
  public var startAfterWake = false
  public var stopOnSystemSleep = false
  public var stopOnUserSwitch = false
  public var stopOnScreenLock = false
  public var stopOnBattery = false
  public var resumeOnUserReturn = false
  public var triggersEnabled = true
  public var agentWaitMinutes = 0
  public var feedback = FeedbackSettings()
  public var driveAlive = DriveAliveSettings()
  public var historyEnabled = true
  public var powerHistoryEnabled = false
  public var historyRetentionDays = 30
  public var dockMode = "whileWindowOpen"
  public var urlAutomation = true
  public var onboardingComplete = false
  public var closedLidBatteryFloor = 20
  public var closedLidBatteryMinutes = 480
  public var closedLidACOnly = false
  public var closedLidBatteryWarningAccepted = false
  public var closedLidURLAutomation = false
  public var closedLidWarningSound = false
  public var closedLidScreenSaver = false
  public var presets = [15, 30, 60, 120, 240, 480]
  public var shortcuts = AwakeShortcut.defaults
  /// Local to this Mac: left out of the preferences file and diagnostics.
  public var eventActions: [EventAction] = []
  public init() {}
  public init(from decoder: any Decoder) throws {
    self.init()
    let values = try decoder.container(keyedBy: CodingKeys.self)
    defaultMinutes = try values.decodeIfPresent(Int.self, forKey: .defaultMinutes) ?? defaultMinutes
    allowDisplaySleep =
      try values.decodeIfPresent(Bool.self, forKey: .allowDisplaySleep) ?? allowDisplaySleep
    screenSaverAfterIdle =
      try values.decodeIfPresent(Bool.self, forKey: .screenSaverAfterIdle) ?? screenSaverAfterIdle
    screenSaverIdleMinutes =
      try values.decodeIfPresent(Int.self, forKey: .screenSaverIdleMinutes)
      ?? screenSaverIdleMinutes
    glyph = try values.decodeIfPresent(Glyph.self, forKey: .glyph) ?? glyph
    useCustomGlyph =
      try values.decodeIfPresent(Bool.self, forKey: .useCustomGlyph) ?? useCustomGlyph
    customGlyph = try? values.decodeIfPresent(CustomGlyph.self, forKey: .customGlyph)
    customIdleGlyph = try? values.decodeIfPresent(CustomGlyph.self, forKey: .customIdleGlyph)
    customGlyphDimIdle =
      try values.decodeIfPresent(Bool.self, forKey: .customGlyphDimIdle) ?? customGlyphDimIdle
    motion = try values.decodeIfPresent(Motion.self, forKey: .motion) ?? motion
    countdown = try values.decodeIfPresent(Bool.self, forKey: .countdown) ?? countdown
    countdownFormat =
      (try values.decodeIfPresent(String.self, forKey: .countdownFormat))
      .flatMap(CountdownFormat.init(rawValue:)) ?? countdownFormat
    countdownSeconds =
      (try values.decodeIfPresent(String.self, forKey: .countdownSeconds))
      .flatMap(CountdownSeconds.init(rawValue:)) ?? countdownSeconds
    countdownHourCycle =
      (try? values.decode(String.self, forKey: .countdownHourCycle))
      .flatMap(CountdownHourCycle.init(rawValue:)) ?? countdownHourCycle
    countdownTextSize =
      (try? values.decode(String.self, forKey: .countdownTextSize))
      .flatMap(CountdownTextSize.init(rawValue:)) ?? countdownTextSize
    swapClicks = try values.decodeIfPresent(Bool.self, forKey: .swapClicks) ?? swapClicks
    lowOpacityIdle =
      try values.decodeIfPresent(Bool.self, forKey: .lowOpacityIdle) ?? lowOpacityIdle
    batteryFloor = try values.decodeIfPresent(Int.self, forKey: .batteryFloor) ?? batteryFloor
    if values.contains(.batteryFloorIgnoresAC) {
      batteryFloorIgnoresAC = try values.decode(Bool.self, forKey: .batteryFloorIgnoresAC)
    }
    overrideLowPower =
      try values.decodeIfPresent(Bool.self, forKey: .overrideLowPower) ?? overrideLowPower
    heatStop = try values.decodeIfPresent(Bool.self, forKey: .heatStop) ?? heatStop
    startAtLaunch = try values.decodeIfPresent(Bool.self, forKey: .startAtLaunch) ?? startAtLaunch
    startAfterWake =
      try values.decodeIfPresent(Bool.self, forKey: .startAfterWake) ?? startAfterWake
    stopOnSystemSleep =
      try values.decodeIfPresent(Bool.self, forKey: .stopOnSystemSleep) ?? stopOnSystemSleep
    stopOnUserSwitch =
      try values.decodeIfPresent(Bool.self, forKey: .stopOnUserSwitch) ?? stopOnUserSwitch
    stopOnScreenLock =
      try values.decodeIfPresent(Bool.self, forKey: .stopOnScreenLock) ?? stopOnScreenLock
    stopOnBattery = try values.decodeIfPresent(Bool.self, forKey: .stopOnBattery) ?? stopOnBattery
    resumeOnUserReturn =
      try values.decodeIfPresent(Bool.self, forKey: .resumeOnUserReturn) ?? resumeOnUserReturn
    triggersEnabled =
      try values.decodeIfPresent(Bool.self, forKey: .triggersEnabled) ?? triggersEnabled
    let minutes = try values.decodeIfPresent(Int.self, forKey: .agentWaitMinutes) ?? 0
    agentWaitMinutes = (0...1440).contains(minutes) ? minutes : 0
    feedback = try values.decodeIfPresent(FeedbackSettings.self, forKey: .feedback) ?? feedback
    driveAlive =
      try values.decodeIfPresent(DriveAliveSettings.self, forKey: .driveAlive) ?? driveAlive
    historyEnabled =
      try values.decodeIfPresent(Bool.self, forKey: .historyEnabled) ?? historyEnabled
    powerHistoryEnabled =
      try values.decodeIfPresent(Bool.self, forKey: .powerHistoryEnabled) ?? false
    historyRetentionDays =
      try values.decodeIfPresent(Int.self, forKey: .historyRetentionDays) ?? historyRetentionDays
    if ![7, 30, 90].contains(historyRetentionDays) { historyRetentionDays = 30 }
    dockMode = try values.decodeIfPresent(String.self, forKey: .dockMode) ?? dockMode
    urlAutomation = try values.decodeIfPresent(Bool.self, forKey: .urlAutomation) ?? urlAutomation
    onboardingComplete =
      try values.decodeIfPresent(Bool.self, forKey: .onboardingComplete) ?? onboardingComplete
    closedLidBatteryFloor =
      try values.decodeIfPresent(Int.self, forKey: .closedLidBatteryFloor) ?? closedLidBatteryFloor
    closedLidBatteryMinutes =
      try values.decodeIfPresent(Int.self, forKey: .closedLidBatteryMinutes)
      ?? closedLidBatteryMinutes
    closedLidACOnly =
      try values.decodeIfPresent(Bool.self, forKey: .closedLidACOnly) ?? closedLidACOnly
    closedLidBatteryWarningAccepted =
      try values.decodeIfPresent(Bool.self, forKey: .closedLidBatteryWarningAccepted)
      ?? closedLidBatteryWarningAccepted
    closedLidURLAutomation =
      try values.decodeIfPresent(Bool.self, forKey: .closedLidURLAutomation)
      ?? closedLidURLAutomation
    closedLidWarningSound =
      try values.decodeIfPresent(Bool.self, forKey: .closedLidWarningSound) ?? closedLidWarningSound
    closedLidScreenSaver =
      try values.decodeIfPresent(Bool.self, forKey: .closedLidScreenSaver) ?? closedLidScreenSaver
    shortcuts =
      try values.decodeIfPresent([ShortcutAction: AwakeShortcut].self, forKey: .shortcuts)
      ?? shortcuts
    presets = try values.decodeIfPresent([Int].self, forKey: .presets) ?? presets
    eventActions = EventAction.saved(in: values, forKey: .eventActions)
    defaultMinutes = min(10080, max(0, defaultMinutes))
    screenSaverIdleMinutes = ScreenSaverIdle.normalized(screenSaverIdleMinutes)
    batteryFloor = batteryFloor == 0 ? 0 : min(100, max(10, batteryFloor))
    closedLidBatteryFloor = min(100, max(10, closedLidBatteryFloor))
    closedLidBatteryMinutes = min(1440, max(1, closedLidBatteryMinutes))
    presets = Array(Set(presets.filter { (1...10080).contains($0) })).sorted().prefix(10).map { $0 }
    if presets.isEmpty { presets = AppSettings().presets }
  }
}

@MainActor @Observable public final class AppModel {
  public private(set) var engine: WakeEngine
  private var preferences: AppSettings
  public var settings: AppSettings {
    get { preferences }
    set {
      do { try applySettings(newValue) } catch {
        message = String(localized: "Couldn't save settings: \(error.localizedDescription)")
      }
      onChange?()
    }
  }
  private func applySettings(_ value: AppSettings) throws {
    guard (0...1440).contains(value.agentWaitMinutes) else {
      throw InputError(String(localized: "Choose 1 to 1,440 minutes, or Off."))
    }
    if let error = value.feedback.validationMessage { throw InputError(error) }
    if let error = value.driveAlive.validationMessage { throw InputError(error) }
    if let error = EventAction.validationMessage(for: value.eventActions) {
      throw InputError(error)
    }
    try writeSettings(value)
    let old = preferences
    preferences = value
    engine.batteryFloor = value.batteryFloor > 0 ? value.batteryFloor : nil
    engine.batteryFloorIgnoresAC = value.batteryFloorIgnoresAC
    engine.heatStop = value.heatStop
    configureThermalObserver()
    if old.closedLidBatteryFloor != value.closedLidBatteryFloor
      || old.closedLidBatteryMinutes != value.closedLidBatteryMinutes
      || old.closedLidACOnly != value.closedLidACOnly
      || old.overrideLowPower != value.overrideLowPower
    {
      resetClosedLidArming()
      engine.clearClosedLidRequests()
    }
    if old.historyEnabled != value.historyEnabled
      || old.historyRetentionDays != value.historyRetentionDays
    {
      historyNeedsCompaction = true
    }
    if old.triggersEnabled != value.triggersEnabled { reconcileTriggers(lastTriggerInputs) }
    if old.eventActions != value.eventActions {
      eventDispatcher.keep(value.eventActions)
      eventActionIssue = nil
    }
    refreshPower()
    configureLidScreenSaver()
  }
  func applySettingsProfile(_ profile: SettingsProfile) throws {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    try applySettings(profile.applying(to: settings))
    onChange?()
  }
  public private(set) var history = SessionHistory()
  public private(set) var historyIssue: String?
  @ObservationIgnored private var pendingSleep: Date?
  @ObservationIgnored private var historyAvailable = true
  @ObservationIgnored private var historyWasEnabled = true
  @ObservationIgnored private var historyNeedsCompaction = true
  @ObservationIgnored var lastHistoryCheckpoint = Date.distantPast
  @ObservationIgnored private let historyStore: HistoryStore
  public private(set) var triggerRules: [TriggerRule] = []
  /// Set when the trigger files won't load and an earlier backup would.
  public private(set) var triggerRecovery: TriggerStore.Recovery?
  public private(set) var triggerStatuses: [UUID: String] = [:]
  public private(set) var armedClosedLidTriggers: Set<UUID> = []
  public private(set) var armingClosedLidTrigger: UUID?
  @ObservationIgnored private var triggerLidRevision = UUID()
  /// Arming a preparation turned off, to give back if Dilated stays open. Whatever else turns
  /// arming off meanwhile takes it from here too.
  @ObservationIgnored private var withheldLidTriggers: Set<UUID> = []
  @ObservationIgnored private var withheldAgentsSwitch = false
  /// Turned on by hand: agent runs that report through hooks then hold closed lid. Never saved.
  public private(set) var closedLidFollowsAgents = false
  public private(set) var armingClosedLidForAgents = false
  /// Runs when a click on the agents closed-lid switch has done its work, for tests.
  @ObservationIgnored var onAgentClosedLidClickDone: (() -> Void)?
  @ObservationIgnored private var agentLidRevision = UUID()
  @ObservationIgnored private var settingsResets = 0
  /// Holds the agents switch gave closed lid to. Only these are its to change.
  @ObservationIgnored private var agentLidHoldIDs: Set<UUID> = []
  /// When the last agent run holding closed lid finished, while its lease waits for another turn.
  @ObservationIgnored private var agentLidGraceStart: TimeInterval? {
    didSet { keepTimerPrompt(agentLidGraceStart != nil) }
  }
  /// Keeps App Nap from delaying the end of that wait. It doesn't keep the Mac awake.
  @ObservationIgnored private(set) var agentLidGraceActivity: (any NSObjectProtocol)?
  static let agentLidGraceSeconds: TimeInterval = 60
  /// Set while the lease is kept only for a hold waiting its turn, so the tick looks again.
  @ObservationIgnored private var lidKeptForTurn = false
  /// A run gives up closed lid after waiting for input this long, since nobody can answer with the
  /// lid shut, or after this long with no word from its hooks, since not every interrupted turn is
  /// reported.
  static let agentLidQuietMinutes = 30
  /// Gives closed lid to what armed triggers and the agents switch cover, one hold at a time.
  @ObservationIgnored private(set) var automaticLidTask: Task<Void, Never>?
  @ObservationIgnored private var triggerEvaluator = TriggerEvaluator()
  @ObservationIgnored private var triggerMonitor: TriggerMonitor?
  @ObservationIgnored private var lastTriggerInputs = TriggerInputs()
  @ObservationIgnored private var hasBegun = false
  @ObservationIgnored public var onShortcutAssignment:
    (([ShortcutAction: AwakeShortcut]) -> String?)?
  public var shortcutRecording = false { didSet { onChange?() } }
  public var message: String? {
    didSet { messageOrigin = nil }
  }
  /// Set by the few messages that are later cleared or hidden. The text is localized, so it isn't compared.
  enum MessageOrigin { case settingsLoad, triggerLoad, invalidPresets, presetSave }
  @ObservationIgnored private(set) var messageOrigin: MessageOrigin?
  public private(set) var now = Date()
  @ObservationIgnored public var onChange: (() -> Void)?
  /// Gets what to run if the person chooses to start below the battery limit.
  @ObservationIgnored public var onBatteryOverrideNeeded:
    ((@escaping @MainActor @Sendable () -> Void) -> Void)?
  @ObservationIgnored var onAppRunBatteryOverrideNeeded: ((RunningApp) -> Void)?
  /// Async so the alert can run from a run loop callback instead of inside the calling task.
  @ObservationIgnored public var onClosedLidBatteryWarning: (@MainActor () async -> Bool)?
  @ObservationIgnored private var batteryWarningOpen = false
  /// Called once per failure when a live closed-lid session can't turn sleep back on.
  @ObservationIgnored public var onSleepRestoreFailed: ((String) -> Void)?
  /// True from the moment a live revert fails until sleep is confirmed normal.
  public private(set) var sleepRestoreAlertRaised = false
  @ObservationIgnored private var restoredAtSequence: UInt64 = 0
  public let closedLid: ClosedLidController
  public let helperMigration: HelperMigration
  @ObservationIgnored var loginRecovery: LoginRecovery?
  public let closedLidPermission: ClosedLidPermissionModel
  public let updater: AppUpdater
  @ObservationIgnored public let endpoint: SocketEndpoint
  /// The CI UI smoke run skips the launch-time helper migration and closed-lid permission probe.
  @ObservationIgnored let isolatedForUISmoke: Bool
  /// Off in the smoke run, except its fresh-Mac mode, whose service has only stand-ins to reach.
  @ObservationIgnored private let startsClosedLidService: Bool
  @ObservationIgnored private let store: StateStore
  @ObservationIgnored private let readPower: () -> PowerState
  @ObservationIgnored private let thermalCenter: NotificationCenter
  /// Registered only while the heat stop is on.
  @ObservationIgnored private(set) var thermalObserver: (any NSObjectProtocol)?
  @ObservationIgnored private var batteryTransition = BatteryTransitionDetector()
  @ObservationIgnored private let assertions: any AssertionControlling
  @ObservationIgnored private let leavingClock: () -> TimeInterval
  @ObservationIgnored private let requestSleep: () throws -> Void
  @ObservationIgnored private let requestLeaving: LeavingRequest
  @ObservationIgnored let eventRunner: any EventActionRunner
  @ObservationIgnored let eventDispatcher: EventActionDispatcher
  /// The last Shortcut or script that couldn't run, shown in Settings.
  var eventActionIssue: String?
  /// Set once `begin()` has drained the restored holds, so they don't fire actions.
  @ObservationIgnored private var eventsReady = false
  /// Replaces the real agent-settings cleanup when a package is prepared through `control`.
  @ObservationIgnored private let agentHooksRemover: (() -> Void)?
  @ObservationIgnored private var leavingTask: Task<Void, Never>?
  @ObservationIgnored private var agents = AgentActivity()
  var agentMenuTitles: [String] { agents.menuTitles(at: leavingClock()) }

  private func releaseWaitingAgents(now: Date) {
    for id in agents.due(at: leavingClock(), minutes: settings.agentWaitMinutes) {
      engine.stop(id: id, now: now)
    }
  }
  @ObservationIgnored var feedback: FeedbackController
  @ObservationIgnored var driveAlive = DriveAliveController()
  @ObservationIgnored var mouseJiggler = MouseJiggler()
  private(set) var mouseJigglerEnabled = false
  func setMouseJiggler(_ enabled: Bool) {
    guard enabled != mouseJigglerEnabled else { return }
    if enabled {
      guard !engine.holds.isEmpty, !stopped, !preparingToQuit, !updater.blocksNewWork else {
        return
      }
      guard mouseJiggler.enable() else {
        message =
          String(
            localized:
              "Allow Dilated in System Settings → Privacy & Security → Accessibility, then turn on Mouse jiggler again."
          )
        return
      }
    } else {
      mouseJiggler.disable()
    }
    mouseJigglerEnabled = enabled
  }
  @ObservationIgnored var screenSaver = ScreenSaverController()
  @ObservationIgnored var lidScreenSaver = LidCloseScreenSaver()
  @ObservationIgnored private var downloads: [UUID: DownloadMonitor] = [:]
  @ObservationIgnored private var appRuns: [UUID: AppRunWatch] = [:]
  @ObservationIgnored var runningApps = RunningAppSource.live
  @ObservationIgnored private(set) var timer: Timer?
  /// Seconds the current tick timer was scheduled for, or nil while none is scheduled.
  @ObservationIgnored private(set) var scheduledTickInterval: TimeInterval?
  /// True while the Settings window is open and can be seen, not minimized or covered. Its
  /// statistics and reasons list read `now` live, so it needs the per-second tick a quiet
  /// indefinite hold otherwise skips.
  @ObservationIgnored public var settingsWindowOpen = false {
    didSet {
      guard settingsWindowOpen != oldValue else { return }
      if settingsWindowOpen { now = Date() }
      rescheduleTick()
    }
  }
  @ObservationIgnored private var lastAssertionRefresh: TimeInterval?
  @ObservationIgnored private var stopped = false
  @ObservationIgnored private var preparingToQuit = false
  /// True while a package request waits for work that finishes by itself.
  @ObservationIgnored private(set) var packageRequestWaiting = false
  /// A user quit that failed says so in its own alert, so the live-revert one stays quiet.
  @ObservationIgnored private var quitInProgress = false
  @ObservationIgnored private var deferredEndReason: HoldEndReason?
  /// Events raised while a quit, update or package preparation was still undecided, in order.
  @ObservationIgnored private var heldBackEvents:
    [(event: EventAction.Event, label: String, reason: String)] = []
  @ObservationIgnored private var savedForUpdate = false
  @ObservationIgnored private var historyShutdownReason = HoldEndReason.quit
  @ObservationIgnored private var lidChange: Task<Void, any Error>?
  @ObservationIgnored private var pendingLidRequest:
    (operation: UUID, id: UUID, policy: ClosedLidPolicy, automated: Bool, forAgents: Bool)?
  private var settingsFile: URL { endpoint.stateDirectory.appendingPathComponent("settings.json") }
  public private(set) var customGlyphIssue: String?
  private(set) var customGlyphCleanupIssue: String?
  public private(set) var settingsRecoveryIssue: String?
  var glyphSelectionID: String {
    settings.useCustomGlyph
      ? "custom:" + (settings.customGlyph?.id.uuidString ?? "missing") + ":"
        + (settings.customIdleGlyph?.id.uuidString ?? "same") + ":" + settings.glyph.rawValue
      : "builtin:" + settings.glyph.rawValue
  }
  public var attention: String? {
    message ?? engine.attention
      ?? (settingsRecoveryIssue == nil
        ? nil
        : String(
          localized: "Couldn't read settings. Open Settings to recover before starting a hold."))
      ?? customGlyphIssue
  }

  /// Best effort: a malformed or concurrently edited file must not block uninstall.
  static func removeAgentIntegrations(home: URL, executable: URL) {
    for tool in AgentHookTool.allCases {
      guard let path = tool.settingsPath else { continue }
      try? AgentHookInstallation(
        settingsURL: home.appendingPathComponent(path), executable: executable, tool: tool
      ).remove()
    }
    // `remove` refuses a file that isn't Dilated's plugin, so another plugin of that name stays.
    try? OpenCodePluginInstallation(
      file: home.appendingPathComponent(".config/opencode/plugins/dilated.js"),
      executable: executable
    ).remove()
  }

  func menuGlyphImage(frame: String) -> NSImage? {
    guard settings.useCustomGlyph else {
      customGlyphIssue = nil
      return settings.glyph.image(frame: frame)
    }
    let idle = engine.holds.isEmpty
    let store = CustomGlyphStore(directory: endpoint.stateDirectory)
    do {
      guard
        let glyph = idle ? settings.customIdleGlyph ?? settings.customGlyph : settings.customGlyph
      else {
        throw InputError(String(localized: "Import an active PNG first."))
      }
      let image = try store.image(glyph)
      customGlyphIssue = nil
      return image
    } catch {
      if idle, settings.customIdleGlyph != nil, let active = settings.customGlyph,
        let image = try? store.image(active)
      {
        customGlyphIssue =
          String(
            localized: "Couldn't load the idle PNG. Using the active PNG until you import it again."
          )
        return image
      }
      customGlyphIssue =
        String(
          localized:
            "Couldn't load the custom icon. Using \(settings.glyph.label) until you import or select another icon."
        )
      return settings.glyph.image(frame: engine.holds.isEmpty ? "off" : settings.glyph.stillFrame)
    }
  }
  var closedLidOverview: String {
    let permission = closedLidPermission
    if let error = permission.liveRevertFailure ?? permission.lastError ?? closedLid.lastError {
      return error
    }
    if permission.busy || closedLid.busy { return String(localized: "Updating closed-lid mode…") }
    if closedLid.active { return String(localized: "Closed lid is on for this run of Dilated.") }
    return permission.summary
  }
  /// The last agent run has finished and closed lid stays on a while for another turn.
  var closedLidEndingSoon: Bool {
    engine.holds.isEmpty && agentLidGraceStart != nil && closedLid.hasLease
  }
  public var statusText: String {
    switch AwakeHeadline(holds: engine.holds) {
    case .asleep:
      closedLidEndingSoon
        ? String(localized: "Closed lid is still on, turning off shortly")
        : String(localized: "Sleeping normally")
    case .indefinite(untilStopped: true): String(localized: "Awake indefinitely")
    case .indefinite(untilStopped: false): String(localized: "Awake while it's needed")
    case .until(let end):
      String(localized: "Awake for \(Self.remaining(until: end, now: now)) more")
    }
  }
  public var nativeAssertionTypes: Set<String> { assertions.activeTypes }

  public init(
    endpoint: SocketEndpoint = .current, power: @escaping () -> PowerState = SystemPower.read,
    assertions: any AssertionControlling = NativeAssertions(),
    closedLid: ClosedLidController? = nil,
    helperMigration: HelperMigration? = nil,
    closedLidPermission: ClosedLidPermissionModel? = nil,
    updater: AppUpdater? = nil,
    leavingClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    requestSleep: @escaping () throws -> Void = { try NativePowerRunner.requestSystemSleep() },
    requestLeaving: LeavingRequest? = nil,
    eventRunner: (any EventActionRunner)? = nil,
    agentHooksRemover: (() -> Void)? = nil,
    isolatedForUISmoke: Bool = false,
    startsClosedLidService: Bool? = nil,
    thermalCenter: NotificationCenter = .default
  ) {
    self.isolatedForUISmoke = isolatedForUISmoke
    self.startsClosedLidService = startsClosedLidService ?? !isolatedForUISmoke
    self.endpoint = endpoint
    self.store = StateStore(directory: endpoint.stateDirectory)
    self.historyStore = HistoryStore(directory: endpoint.stateDirectory)
    self.readPower = power
    self.thermalCenter = thermalCenter
    let initialPower = power()
    self.batteryTransition = BatteryTransitionDetector(
      initial: initialPower.sourceUnavailable == true ? nil : initialPower.onBattery)
    self.assertions = assertions
    self.leavingClock = leavingClock
    self.requestSleep = requestSleep
    self.requestLeaving =
      requestLeaving ?? { try NativeLeavingActions().perform($0, failed: $1) }
    let runner = eventRunner ?? LiveEventActionRunner()
    self.eventRunner = runner
    self.eventDispatcher = EventActionDispatcher(runner: runner)
    self.agentHooksRemover = agentHooksRemover
    let notifications = NativeFeedbackService()
    self.feedback = FeedbackController(
      service: notifications,
      sounds: NativeFeedbackSounds(directory: endpoint.stateDirectory))
    self.closedLid =
      closedLid ?? ClosedLidController.configured(stateDirectory: endpoint.stateDirectory)
    self.helperMigration =
      helperMigration ?? HelperMigration(stateDirectory: endpoint.stateDirectory)
    let lid = self.closedLid
    self.closedLidPermission =
      closedLidPermission
      ?? ClosedLidPermissionModel(
        permission: ClosedLidPermission(
          seams: .live(
            lockFile: ClosedLidMarkerStore(directory: endpoint.stateDirectory).lockFile)),
        recovery: { await lid.localTransport?.recovery() ?? .notChecked },
        acknowledgeRestore: { await lid.localTransport?.acknowledgeRestore() ?? false })
    self.updater = updater ?? AppUpdater()
    var loadMessage: String?
    var recoveryIssue: String?
    var loadOrigin: MessageOrigin?
    var savedHoldsUnreadable = false
    var loadedSettings = AppSettings()
    let file = endpoint.stateDirectory.appendingPathComponent("settings.json")
    if FileManager.default.fileExists(atPath: file.path) {
      do {
        loadedSettings = try JSONDecoder().decode(AppSettings.self, from: Data(contentsOf: file))
        if let error = ShortcutBindings.validationError(loadedSettings.shortcuts) {
          loadedSettings.shortcuts = [:]
          loadMessage = String(localized: "Saved shortcuts were disabled: \(error)")
        }
      } catch {
        recoveryIssue = error.localizedDescription
        loadMessage = String(localized: "Couldn't read settings: \(error.localizedDescription)")
        loadOrigin = .settingsLoad
      }
    }
    do {
      triggerRules = try TriggerStore(directory: endpoint.stateDirectory).load().map { rule in
        var rule = rule
        if rule.focusControlled { rule.enabled = false }
        return rule
      }
    } catch {
      loadMessage = String(localized: "Couldn't load triggers: \(error.localizedDescription)")
      loadOrigin = .triggerLoad
      triggerRecovery = TriggerStore(directory: endpoint.stateDirectory).recovery()
    }
    preferences = loadedSettings
    historyWasEnabled = loadedSettings.historyEnabled
    do { history = try historyStore.load(retentionDays: loadedSettings.historyRetentionDays) } catch
    {
      historyIssue =
        String(
          localized:
            "Couldn't load history: \(error.localizedDescription) Clear history to start again.")
      historyAvailable = false
    }
    let snapshot: EngineSnapshot
    if recoveryIssue != nil {
      snapshot = EngineSnapshot(automationPaused: true)
    } else {
      do { snapshot = try store.load() } catch {
        snapshot = EngineSnapshot(automationPaused: true)
        loadMessage = String(
          localized:
            "Couldn't read saved holds. Automation is paused: \(error.localizedDescription)")
        loadOrigin = nil
        savedHoldsUnreadable = true
      }
    }
    engine = WakeEngine(
      snapshot: snapshot, power: initialPower,
      batteryFloor: loadedSettings.batteryFloor > 0 ? loadedSettings.batteryFloor : nil,
      batteryFloorIgnoresAC: loadedSettings.batteryFloorIgnoresAC,
      heatStop: loadedSettings.heatStop)
    settingsRecoveryIssue = recoveryIssue
    message = loadMessage
    messageOrigin = loadOrigin
    Self.log.info(
      "launch restore: holds=\(snapshot.holds.count, privacy: .public) paused=\(snapshot.automationPaused, privacy: .public) settingsUnreadable=\(recoveryIssue != nil, privacy: .public) savedHoldsUnreadable=\(savedHoldsUnreadable, privacy: .public)"
    )
    eventDispatcher.report = { [weak self] issue in
      self?.eventActionIssue = issue
      self?.onChange?()
    }
    notifications.onAction = { [weak self] notice, action in
      self?.handleExpiryAction(notice, action: action)
    }
    self.helperMigration.onFinish = { [weak self] in
      guard let self, !self.stopped, !self.preparingToQuit else { return }
      self.queueAutomaticClosedLid()
    }
    self.closedLid.onChange = { [weak self] in
      self?.syncLiveRevertFailure()
      self?.configureLidScreenSaver()
      self?.onChange?()
    }
    self.closedLid.onEnded = { [weak self] reason in
      guard let self, !self.stopped else { return }
      Self.log.info("closed-lid ended: \(reason, privacy: .public)")
      self.resetClosedLidArming()
      self.engine.clearClosedLidRequests()
      self.message = reason
      self.commit()
      self.fireEvent(.closedLidStopped, reason: reason)
      self.feedback.closedLidEnded(reason, playSound: !self.settings.closedLidWarningSound)
      if self.settings.closedLidWarningSound { NSSound.beep() }
      self.configureLidScreenSaver()
    }
    self.updater.onChange = { [weak self] in self?.onChange?() }
    self.updater.onUnblock = { [weak self] in self?.refreshTriggers() }
    self.updater.activity = { [weak self] in self?.updateActivity ?? .starting }
    configureThermalObserver()
  }

  private func configureThermalObserver() {
    guard settings.heatStop, !stopped else {
      if let thermalObserver { thermalCenter.removeObserver(thermalObserver) }
      thermalObserver = nil
      return
    }
    guard thermalObserver == nil else { return }
    thermalObserver = thermalCenter.addObserver(
      forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in
      MainActor.assumeIsolated { self?.refreshPower() }
    }
  }

  public func begin() {
    hasBegun = true
    // The smoke run's closed-lid service has nothing to revert, so it doesn't start a tick loop.
    if startsClosedLidService { closedLid.startService() }
    let handoff = PackageHandoffStore(directory: endpoint.stateDirectory)
    let helperWasApproved = handoff.peek()?.helperWasApproved == true
    do { try handoff.clear() } catch {
      message = String(
        localized: "Couldn't clear package preparation: \(error.localizedDescription)")
    }
    // A saved failure or pending restore shows on every launch until it's resolved.
    if let record = helperMigration.record, record.needsAttention {
      message = record.displayText
    }
    commit()
    eventsReady = true
    // not localized: saved, matched hold label
    if settings.startAtLaunch { automaticStart(label: "At launch") }
    Task { [weak self] in
      guard let self, !self.isolatedForUISmoke else { return }
      await self.helperMigration.run()
      if let record = self.helperMigration.record, record.needsAttention {
        self.message = record.displayText
      }
      await self.closedLidPermission.refresh()
      if helperWasApproved { self.noteHelperApprovalNoLongerApplies() }
      self.onChange?()
    }
    updater.start()
    refreshTriggers()
  }
  var updateActivity: UpdateActivity {
    if closedLidPermission.busy || helperMigration.running { return .helperChange }
    if engine.desiredState.closedLid || closedLid.hasLease || closedLid.pendingEnable
      || closedLid.busy
    {
      return .closedLid
    }
    if closedLid.restorationPending { return .recovering }
    return .idle
  }
  public func startDefault() {
    start(duration: settings.defaultMinutes > 0 ? Double(settings.defaultMinutes * 60) : nil)
  }
  public func start(duration: TimeInterval? = nil, batteryOverride: Bool = false) {
    guard allowNewWork() else { return }
    let failure = mutate {
      _ = try $0.start(
        source: .manual, label: Hold.timerLabel(timed: duration != nil), duration: duration,
        displayAwake: !settings.allowDisplaySleep, lowPowerOverride: settings.overrideLowPower,
        batteryOverride: batteryOverride)
    }
    if failure == .lowBattery && !batteryOverride {
      onBatteryOverrideNeeded? { [weak self] in
        self?.start(duration: duration, batteryOverride: true)
      }
    }
  }
  /// A duration pill picks one length, so it changes the timer a pill or the menu started, closed
  /// lid before newest, and stops any others. The hold doesn't end, so nothing starts or stops with
  /// it. With no timer running it starts one. That, or a pick ending later than all of them, is
  /// checked like `start`.
  public func replaceTimer(duration: TimeInterval? = nil, batteryOverride: Bool = false) {
    guard allowNewWork() else { return }
    let failure = mutate {
      let now = Date()
      $0.tick(now: now)
      let timers = $0.holds.filter(\.isTimer)
      let kept = timers.max {
        ($0.closedLid == true ? 1 : 0, $0.createdAt) < ($1.closedLid == true ? 1 : 0, $1.createdAt)
      }
      guard let kept else {
        _ = try $0.start(
          source: .manual, label: Hold.timerLabel(timed: duration != nil), duration: duration,
          displayAwake: !settings.allowDisplaySleep, lowPowerOverride: settings.overrideLowPower,
          batteryOverride: batteryOverride, now: now)
        return
      }
      try $0.setDuration(
        id: kept.id, to: duration, replacing: Set(timers.map(\.id)),
        lowPowerOverride: settings.overrideLowPower, batteryOverride: batteryOverride, now: now)
    }
    if failure == .lowBattery && !batteryOverride {
      onBatteryOverrideNeeded? { [weak self] in
        self?.replaceTimer(duration: duration, batteryOverride: true)
      }
    }
  }
  /// A tap on the Control Center control or the desktop widget is a person starting by hand, so the
  /// hold is manual: it may start while automation is paused and doesn't resume it. Unlike `start`,
  /// failures go to the caller instead of offering the battery override.
  func startTapHold(label: String) throws {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    applyPower(readPower())
    let hold: Hold
    do {
      hold = try engine.start(
        source: .manual, label: label, duration: 900,
        displayAwake: !settings.allowDisplaySleep, lowPowerOverride: settings.overrideLowPower)
    } catch {
      commit()
      throw error
    }
    message = nil
    guard !commit() else { return }
    // The caller is told the start failed, so don't leave the hold running.
    let failure = message
    engine.stop(id: hold.id)
    commit()
    throw InputError(failure ?? String(localized: "Dilated couldn't finish the command."))
  }
  /// Holds the Mac awake until `app` quits. The hold is manual and indefinite, so it isn't restored
  /// after a relaunch. Choosing an app that already has a hold returns that hold.
  @discardableResult func startAppRun(_ app: RunningApp, batteryOverride: Bool = false) -> UUID? {
    guard allowNewWork() else { return nil }
    if let existing = appRunHoldID(pid: app.pid) { return existing }
    var started: Hold?
    let failure = mutate {
      started = try $0.start(
        source: .manual, label: "While \(app.name) runs",  // not localized: saved hold label
        displayAwake: !settings.allowDisplaySleep, lowPowerOverride: settings.overrideLowPower,
        batteryOverride: batteryOverride)
    }
    if failure == .lowBattery && !batteryOverride { onAppRunBatteryOverrideNeeded?(app) }
    guard let hold = started else { return nil }
    let watch = AppRunWatch(pid: app.pid, source: runningApps) { [weak self] in
      guard let self, self.appRuns.removeValue(forKey: hold.id) != nil else { return }
      self.engine.stop(id: hold.id, reason: .conditionEnded)
      self.commit()
    }
    // Registered before it starts so an app that already quit ends the hold from inside start().
    appRuns[hold.id] = watch
    watch.start()
    return hold.id
  }
  func appRunHoldID(pid: pid_t) -> UUID? {
    appRuns.first { $0.value.pid == pid }?.key
  }
  @discardableResult func startDownload(
    _ target: DownloadTarget, quietSeconds: TimeInterval,
    makeMonitor: (DownloadTarget, TimeInterval, @escaping @MainActor (String?) -> Void)
      -> DownloadMonitor = { target, seconds, finished in
        DownloadMonitor(target: target, quietSeconds: seconds, finished: finished)
      }
  ) throws -> UUID {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    let hold: Hold
    do {
      applyPower(readPower())
      hold = try engine.start(
        // not localized: saved hold label
        source: .manual, label: "Download: \(target.url.lastPathComponent)",
        displayAwake: !settings.allowDisplaySleep, lowPowerOverride: settings.overrideLowPower)
    } catch {
      message = error.localizedDescription
      commit()
      throw error
    }
    let monitor = makeMonitor(target, quietSeconds) { [weak self] issue in
      guard let self, self.downloads[hold.id] != nil else { return }
      self.downloads.removeValue(forKey: hold.id)?.stop()
      self.engine.stop(id: hold.id, reason: .conditionEnded)
      if let issue { self.message = issue }
      self.commit()
    }
    downloads[hold.id] = monitor
    message = nil
    do {
      guard commit() else {
        throw InputError(message ?? String(localized: "Couldn't keep the Mac awake."))
      }
      try monitor.start()
      return hold.id
    } catch {
      downloads.removeValue(forKey: hold.id)?.stop()
      engine.stop(id: hold.id, reason: .conditionEnded)
      commit()
      throw error
    }
  }
  public func automaticStart(label: String) {
    guard allowNewWork() else { return }
    mutate {
      _ = try $0.startOrRefresh(
        source: .cli, label: label,
        duration: settings.defaultMinutes > 0 ? Double(settings.defaultMinutes * 60) : nil,
        displayAwake: !settings.allowDisplaySleep, lowPowerOverride: settings.overrideLowPower,
        automatic: true)
    }
  }
  public func stopAll() {
    mutate { $0.stopAll() }
  }
  public func handleSystemTransition(_ transition: SystemTransition) {
    switch transition {
    case .sleep, .screenLock, .userSwitch: setMouseJiggler(false)
    case .batteryPower, .userReturn: break
    }
    switch transition {
    case .sleep:
      // A change still being gathered is evaluated before the Mac sleeps.
      triggerMonitor?.flushPendingChange()
      capturePowerHistory(.sleep)
      engine.cancelLeaving()
      guard settings.stopOnSystemSleep else {
        commit(saveState: false)
        return
      }
      mutate { $0.stopAll(reason: .sleep) }
    case .screenLock:
      guard settings.stopOnScreenLock else { return }
      stopForEndCondition(.screenLocked)
    case .batteryPower:
      guard settings.stopOnBattery else { return }
      stopForEndCondition(.onBattery)
    case .userSwitch:
      guard settings.stopOnUserSwitch else { return }
      mutate {
        $0.suspendForUserSwitch(
          capture: settings.resumeOnUserReturn, excluding: Set(downloads.keys).union(appRuns.keys))
      }
    case .userReturn:
      guard settings.stopOnUserSwitch, settings.resumeOnUserReturn, allowNewWork() else {
        mutate { $0.discardUserReturnRestoration() }
        return
      }
      var restored: UserReturnRestoration?
      let returned = leaseDate()
      mutate { restored = $0.resumeAfterUserReturn(now: returned) }
      if restored?.wasPaused == false {
        triggerEvaluator = TriggerEvaluator()
        refreshTriggers()
      }
    }
  }
  private func stopForEndCondition(_ reason: HoldEndReason) {
    guard !stopped else { return }
    if preparingToQuit {
      // The first transition would have ended the holds if preparation hadn't started.
      deferredEndReason = deferredEndReason ?? reason
      return
    }
    mutate { $0.stopAll(reason: reason) }
  }
  /// `sleepRestored` is true only when closed lid can safely come back if Dilated stays open. A
  /// quit leaves it false, so a failed one stays disarmed.
  private func finishShutdownPreparation(failureMessage: String?, sleepRestored: Bool = false) {
    preparingToQuit = false
    let events = heldBackEvents
    heldBackEvents = []
    // Still running, so these weren't part of a quit. The updater can still be holding new work
    // back after its preparation fails, so this goes past `fireEvent`.
    if !stopped {
      for held in events {
        eventDispatcher.dispatch(
          held.event, actions: settings.eventActions, label: held.label, reason: held.reason)
      }
    }
    let reason = deferredEndReason
    deferredEndReason = nil
    var replayFailure: String?
    if !stopped, let reason {
      engine.stopAll(reason: reason)
      if !commit() { replayFailure = message }
    }
    // After the stop above, which takes the withheld arming with it.
    giveBackClosedLidArming(sleepRestored: sleepRestored)
    if let failureMessage {
      message =
        if let replayFailure, replayFailure != failureMessage {
          "\(failureMessage) \(replayFailure)"
        } else {
          failureMessage
        }
      onChange?()
    }
    // A pause or schedule boundary that passed meanwhile was ignored. The stop above goes first.
    refreshTriggers()
    queueAutomaticClosedLid()
  }
  public func stop(id: UUID) { mutate { $0.stop(id: id) } }
  public func resumeAutomation() {
    let allowed = allowNewWork()
    let wasPaused = engine.automationPaused
    Self.log.info(
      "resumeAutomation allowNewWork=\(allowed, privacy: .public) pausedBefore=\(wasPaused, privacy: .public)"
    )
    guard allowed else { return }
    mutate { $0.resumeAutomation() }
    Self.log.info(
      "resumeAutomation pausedAfter=\(self.engine.automationPaused, privacy: .public)")
    if wasPaused { triggerEvaluator = TriggerEvaluator() }
    refreshTriggers()
  }
  func handleExpiryAction(_ notice: UUID, action: ExpiryAction, now: Date = Date()) {
    guard !stopped, let id = feedback.expiryTarget(notice, now: now) else { return }
    guard action == .end || allowNewWork() else {
      feedback.retryExpiry(id)
      return
    }
    let held = engine.holds.first { $0.id == id }
    let limited = applyPower(readPower()).contains(id)
    do {
      switch action {
      case .quarterHour: try engine.extend(id: id, by: 900, now: now)
      case .hour: try engine.extend(id: id, by: 3600, now: now)
      case .end: engine.stop(id: id)
      }
      message = nil
      commit(reportSaveFailure: true)
    } catch {
      // A limit that just ended the timer says more than "that hold has ended".
      let limit = limited ? held.flatMap(engine.limit(stopping:)) : nil
      message = (limit ?? error).localizedDescription
      feedback.retryExpiry(id)
      commit()
    }
  }

  public func extend(id: UUID, seconds: TimeInterval) {
    guard allowNewWork() else { return }
    let held = engine.holds.first { $0.id == id }
    mutate { try Self.extend(id: id, held: held, by: seconds, in: &$0) }
  }
  /// Extends a hold. If a limit ended it since `held` was read, the error names that limit.
  private static func extend(
    id: UUID, held: Hold?, by seconds: TimeInterval, in engine: inout WakeEngine
  ) throws {
    do { try engine.extend(id: id, by: seconds) } catch WakeError.holdNotFound {
      throw held.flatMap(engine.limit(stopping:)) ?? WakeError.holdNotFound
    }
  }
  func extendAutomationHold(id: UUID, seconds: TimeInterval) throws {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    guard !engine.automationPaused else { throw WakeError.automationPaused }
    guard let hold = engine.holds.first(where: { $0.id == id }) else {
      throw WakeError.holdNotFound
    }
    guard hold.source != .runner, hold.source != .lease else {
      throw InputError(String(localized: "Command and agent holds renew through their own tools."))
    }
    applyPower(readPower())
    engine.tick(now: Date())
    var candidate = engine
    do { try Self.extend(id: id, held: hold, by: seconds, in: &candidate) } catch {
      commit()
      throw error
    }
    try applyAutomationCandidate(candidate)
  }
  public func setDisplayAwake(id: UUID, enabled: Bool) {
    mutate { $0.setDisplayAwake(id: id, enabled: enabled) }
  }
  public var closedLidPolicy: ClosedLidPolicy {
    ClosedLidPolicy(
      batteryFloor: settings.closedLidBatteryFloor,
      maximumBatteryClosedSeconds: Double(settings.closedLidBatteryMinutes * 60),
      acOnly: settings.closedLidACOnly, overrideLowPower: settings.overrideLowPower)
  }
  public func setClosedLid(
    id: UUID, enabled: Bool, allowPrompt: Bool = true, requireAutomation: Bool = false
  ) async throws {
    try await changeClosedLid(
      id: id, enabled: enabled, allowPrompt: allowPrompt, requireAutomation: requireAutomation,
      forAgents: false, queued: false)
  }
  private func changeClosedLid(
    id: UUID, enabled: Bool, allowPrompt: Bool, requireAutomation: Bool, forAgents: Bool,
    queued: Bool
  ) async throws {
    let migrationRunning = helperMigration.running
    guard !stopped, !preparingToQuit, !updater.blocksNewWork, !closedLidPermission.busy,
      !migrationRunning
    else {
      Self.log.info("closed-lid request vetoed: finishing an update, quit or permission change")
      throw HelperClientError.rejected(
        String(localized: "Dilated is finishing a closed-lid permission change."))
    }
    guard engine.holds.contains(where: { $0.id == id }) else { throw WakeError.holdNotFound }
    if enabled && requireAutomation && engine.automationPaused {
      Self.log.info("closed-lid request vetoed: automation is paused")
      throw WakeError.automationPaused
    }
    if !enabled {
      Self.log.info("closed-lid disabled for hold \(id.uuidString, privacy: .public)")
      if let ruleID = triggerRuleID(for: id) { resetTriggerLidArming(ids: [ruleID]) }
      // Any run's hold, or the switch would turn closed lid straight back on for it.
      if closedLidFollowsAgents && agents.activeIDs.contains(id) { endClosedLidForAgents() }
      // Someone asked for it off, so don't sit out the wait for another agent turn.
      agentLidGraceStart = nil
      if pendingLidRequest?.id == id { pendingLidRequest = nil }
      engine.setClosedLid(id: id, enabled: false)
      let committed = commit()
      try await synchronizeClosedLid()
      if !committed {
        throw InputError(message ?? String(localized: "Couldn't save closed-lid state."))
      }
      return
    }
    // A waiting package request may be turning closed lid off, and would take a new enable with it.
    guard pendingLidRequest == nil, !closedLid.busy, !packageRequestWaiting else {
      Self.log.info("closed-lid request vetoed: another change is in progress")
      throw HelperClientError.rejected(
        String(localized: "Closed lid is already changing. Wait for it to finish."))
    }
    do {
      if try await confirmClosedLidBatteryWarning(allowPrompt: allowPrompt) {
        // The alert was up while other work ran.
        guard !stopped, !preparingToQuit, !updater.blocksNewWork, !closedLidPermission.busy,
          pendingLidRequest == nil, !closedLid.busy, !packageRequestWaiting,
          !(requireAutomation && engine.automationPaused)
        else { throw CancellationError() }
        guard engine.holds.contains(where: { $0.id == id }) else { throw WakeError.holdNotFound }
      }
    } catch {
      Self.log.info("closed-lid request vetoed: battery warning check failed")
      throw error
    }
    let operation = UUID()
    let policy = closedLidPolicy
    pendingLidRequest = (operation, id, policy, requireAutomation, forAgents)
    defer {
      if pendingLidRequest?.operation == operation { pendingLidRequest = nil }
      queueAutomaticClosedLid()
    }
    do {
      if closedLid.hasLease {
        try await closedLid.heartbeat()
      } else {
        try await closedLid.enable(policy: policy)
      }
      applyPower(readPower())
      guard !Task.isCancelled, pendingLidRequest?.operation == operation, validPendingLidRequest
      else {
        throw CancellationError()
      }
      engine.setClosedLid(id: id, enabled: true)
      // Before the commit, so anything it turns off takes this hold with it.
      // One asked for by hand, or by a trigger, isn't the agents switch's to take back.
      if forAgents { agentLidHoldIDs.insert(id) } else { agentLidHoldIDs.remove(id) }
      // Nobody asked for a queued one just now, so what's showing isn't about it.
      if !queued { message = nil }
      if !commit() {
        let issue = message ?? String(localized: "Couldn't save closed-lid state.")
        engine.setClosedLid(id: id, enabled: false)
        agentLidHoldIDs.remove(id)
        throw InputError(issue)
      }
      if let warning = loginRecovery?.registerIfNeeded() {
        message = warning
        onChange?()
      }
      Self.log.info("closed-lid enabled for hold \(id.uuidString, privacy: .public)")
      // Enabling clears `message`, so say again that the lid isn't being watched.
      if lidScreenSaver.registrationFailed {
        message = LidCloseScreenSaver.watchFailure
        onChange?()
      }
    } catch {
      Self.log.error(
        "closed-lid enable failed: \(String(describing: type(of: error)), privacy: .public)")
      if pendingLidRequest?.operation == operation { pendingLidRequest = nil }
      commit()
      try await synchronizeClosedLid()
      throw error
    }
  }
  /// Returns true when the warning was shown, so the caller has been suspended.
  /// `forLater` is for closed lid that comes on by itself afterwards, maybe on battery, when nobody
  /// can be asked.
  private func confirmClosedLidBatteryWarning(allowPrompt: Bool, forLater: Bool = false)
    async throws -> Bool
  {
    // Limited to the adapter, it never runs on battery, and the service says so when asked.
    let mayUseBattery = !settings.closedLidACOnly && (forLater || readPower().onBattery)
    guard mayUseBattery && !settings.closedLidBatteryWarningAccepted else { return false }
    guard !batteryWarningOpen else {
      throw HelperClientError.rejected(
        String(localized: "Closed lid is already changing. Wait for it to finish."))
    }
    var accepted = false
    if allowPrompt, let ask = onClosedLidBatteryWarning {
      batteryWarningOpen = true
      accepted = await ask()
      batteryWarningOpen = false
    }
    guard accepted else {
      throw HelperClientError.rejected(
        String(localized: "Enable closed lid from the menu once to review the battery warning."))
    }
    var value = settings
    value.closedLidBatteryWarningAccepted = true
    try applySettings(value)
    return true
  }
  public func synchronizeClosedLid() async throws {
    queueClosedLidReset()
    try await lidChange?.value
    // A lease that's still wanted reads as sleep still to restore.
    if !closedLidStillWanted, closedLid.restorationPending { try await closedLid.disable() }
  }
  /// A hold has closed lid or is getting it, one is waiting its turn for it, or the last agent run
  /// has only just finished. Turning it off between them would sleep a shut Mac.
  private var closedLidStillWanted: Bool {
    if engine.desiredState.closedLid || validPendingLidRequest { return true }
    if closedLid.hasLease && holdingForNextAgentTurn() { return true }
    let waiting =
      (closedLid.hasLease || closedLid.pendingEnable)
      && !(triggerLidCandidates.isEmpty && agentLidCandidates.isEmpty)
    if waiting { lidKeptForTurn = true }
    return waiting
  }
  private func queueClosedLidReset() {
    guard !closedLidStillWanted, lidChange == nil, closedLid.hasLease || closedLid.pendingEnable
    else { return }
    lidChange = Task { [weak self] in
      guard let self else { return }
      defer {
        self.lidChange = nil
        self.queueAutomaticClosedLid()
      }
      // Something may have asked for it since this was queued.
      guard !self.closedLidStillWanted else { return }
      do { try await self.closedLid.disable() } catch {
        self.resetClosedLidArming()
        if !self.stopped {
          self.message = error.localizedDescription
          self.onChange?()
        }
        throw error
      }
    }
  }
  private var validPendingLidRequest: Bool {
    guard let request = pendingLidRequest else { return false }
    let triggerAllowed =
      !request.automated
      || triggerRuleID(for: request.id).map {
        armedClosedLidTriggers.contains($0)
      } ?? true
    let agentAllowed = !request.forAgents || agentLidRuns.contains(request.id)
    return triggerAllowed && agentAllowed && !stopped && !preparingToQuit && !updater.blocksNewWork
      && request.policy == closedLidPolicy
      && (!request.automated || !engine.automationPaused)
      && engine.holds.contains {
        $0.id == request.id && ($0.expiry.map { $0 > Date() } ?? true)
      }
  }
  public func sleepNow() async {
    resetClosedLidArming()
    engine.stopAll(reason: .sleep)
    commit(resetClosedLid: false)
    do {
      try await lidChange?.value
      try await closedLid.sleepNow()
    } catch { message = error.localizedDescription }
    onChange?()
  }
  public func leaveWhenIdle(_ action: LeavingAction = .sleep) throws {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    engine.leaveWhenIdle(action)
    guard commit(saveState: false) else {
      cancelLeaving()
      throw InputError(message ?? action.armFailure)
    }
  }
  public func cancelLeaving() {
    engine.cancelLeaving()
    commit(saveState: false)
  }
  private func queueLeavingAction() {
    guard leavingTask == nil else { return }
    leavingTask = Task { [weak self] in
      guard let self else { return }
      defer { leavingTask = nil }
      var action = engine.leavingAction ?? .sleep
      do {
        try await synchronizeClosedLid()
        try Task.checkCancellation()
        guard !stopped, !preparingToQuit, !updater.blocksNewWork,
          settingsRecoveryIssue == nil, !closedLid.busy, !closedLid.pendingEnable
        else {
          cancelLeaving()
          return
        }
        guard let taken = engine.takeLeavingRequest(uptime: leavingClock()) else { return }
        action = taken
        if taken == .sleep {
          try requestSleep()
        } else {
          try requestLeaving(taken) { [weak self] in
            guard let self, !self.stopped else { return }
            self.message = "\(taken.failure)."
            self.onChange?()
          }
        }
      } catch {
        guard !Task.isCancelled, !stopped else { return }
        engine.cancelLeaving()
        message = "\(action.failure): \(error.localizedDescription)"
      }
      commit(saveState: false)
    }
  }
  public func refreshClosedLidPermission() {
    guard !closedLidPermission.busy else { return }
    Task { [weak self] in
      guard let self else { return }
      await self.closedLidPermission.refresh()
      self.onChange?()
    }
  }
  var isStopped: Bool { stopped }
  private var closedLidMarkerExists: Bool {
    ClosedLidMarkerStore(directory: endpoint.stateDirectory).exists
  }
  /// True when a quit has to see a closed-lid operation or restore through first. The marker is
  /// read from disk, so this holds before the service has reported anything.
  var quitNeedsRestore: Bool {
    closedLid.hasLease || closedLid.pendingEnable || closedLid.busy || lidChange != nil
      || closedLid.restorationPending || closedLidMarkerExists
  }
  /// The quit that needs no restore, finished before returning.
  func quitNow() {
    preparingToQuit = true
    defer { finishShutdownPreparation(failureMessage: nil) }
    discardWorkForQuit()
    shutdown()
  }
  private func discardWorkForQuit() {
    engine.cancelLeaving()
    resetClosedLidArming()
    engine.clearClosedLidRequests()
    commit()
  }
  /// Why the last `prepareToQuit` couldn't restore sleep.
  private(set) var quitFailure: String?
  /// Waits for a restore's deadline. A test replaces it to see the deadline that was set.
  @ObservationIgnored var sleepUntilRestoreDeadline:
    @MainActor (ContinuousClock.Instant) async throws -> Void = {
      try await Task.sleep(until: $0, clock: .continuous)
    }
  public func prepareToQuit(deadline: Duration = .seconds(5)) async -> Bool {
    guard !stopped else { return true }
    quitFailure = nil
    guard !preparingToQuit else { return false }
    preparingToQuit = true
    quitInProgress = true
    var failureMessage: String?
    defer {
      quitInProgress = false
      finishShutdownPreparation(failureMessage: failureMessage)
    }
    discardWorkForQuit()
    do {
      try await restoreForQuit(within: deadline)
      shutdown()
      return true
    } catch {
      quitFailure = error.localizedDescription
      if closedLid.restorationPending { sleepRestoreAlertRaised = true }
      failureMessage =
        String(
          localized:
            "Couldn't confirm closed lid is off. Dilated is staying open: \(error.localizedDescription)"
        )
      return false
    }
  }
  /// The restore, bounded by one deadline. A busy service is asked again until then. The work isn't
  /// cancelled when time runs out, so a revert that lands late still clears the marker.
  private func restoreForQuit(within limit: Duration) async throws {
    let end = ContinuousClock.now.advanced(by: limit)
    let (results, continuation) = AsyncStream<Result<Void, any Error>>.makeStream()
    Task {
      do {
        while true {
          do {
            try await synchronizeClosedLid()
            try await ensureClosedLidOff()
            break
          } catch HelperClientError.busy(let reason) where ContinuousClock.now < end {
            try await Task.sleep(for: .milliseconds(100))
            // Its state is mid-operation, and our request dropped the reply that would have ended it.
            try? await closedLid.refresh()
            guard ContinuousClock.now < end else { throw HelperClientError.busy(reason) }
          }
        }
        continuation.yield(.success(()))
      } catch { continuation.yield(.failure(error)) }
    }
    let timer = Task {
      do { try await sleepUntilRestoreDeadline(end) } catch { return }
      continuation.yield(.failure(HelperClientError.timedOut))
    }
    defer { timer.cancel() }
    for await result in results { return try result.get() }
    throw CancellationError()
  }
  public func prepareToUpdate(deadline: Duration = .seconds(5)) async -> Bool {
    guard !stopped else { return true }
    // Only the request that turned the switch off may give it back early.
    let turnsAgentsOff = closedLidOnlyForAgents
    if turnsAgentsOff {
      // Armed triggers stay armed: they're disarmed below once the update can go ahead.
      endClosedLidForAgents()
      // Before the commit, so whatever ends arming during the wait takes this too.
      withheldAgentsSwitch = true
      commit()
      // The checks below need the restore confirmed first.
      do { try await restoreForQuit(within: deadline) } catch {
        restoreAgentsSwitch()
        queueAutomaticClosedLid()
        message = Self.updatePreparationFailure(error)
        onChange?()
        return false
      }
    }
    guard beginUpdatePreparation() else {
      if turnsAgentsOff { restoreAgentsSwitch() }
      queueAutomaticClosedLid()
      return false
    }
    var failureMessage: String?
    var sleepRestored = false
    defer {
      finishShutdownPreparation(failureMessage: failureMessage, sleepRestored: sleepRestored)
    }
    do {
      try await restoreForQuit(within: deadline)
      sleepRestored = true
      try shutDownForUpdate()
      return true
    } catch {
      failureMessage = Self.updatePreparationFailure(error)
      return false
    }
  }
  /// `prepareToUpdate` without suspending, for a terminate that can't wait for a task. nil when
  /// sleep has to be restored first.
  func prepareToUpdateNow() -> Bool? {
    guard !stopped else { return true }
    guard updateActivity != .idle || !quitNeedsRestore else { return nil }
    guard !closedLidOnlyForAgents else { return nil }
    guard beginUpdatePreparation() else { return false }
    var failureMessage: String?
    // No restore runs here, so it's only safe to give arming back when none was needed.
    let sleepRestored = !quitNeedsRestore
    defer {
      finishShutdownPreparation(failureMessage: failureMessage, sleepRestored: sleepRestored)
    }
    do {
      try shutDownForUpdate()
      return true
    } catch {
      failureMessage = Self.updatePreparationFailure(error)
      return false
    }
  }
  private func beginUpdatePreparation() -> Bool {
    guard !preparingToQuit, updateActivity == .idle else {
      message = String(
        localized: "Turn off closed lid and finish permission changes before updating.")
      onChange?()
      return false
    }
    preparingToQuit = true
    engine.cancelLeaving()
    withholdClosedLidArming()
    return true
  }
  private func shutDownForUpdate() throws {
    let restored = WakeEngine(
      snapshot: engine.snapshot, power: readPower(), batteryFloor: engine.batteryFloor,
      batteryFloorIgnoresAC: engine.batteryFloorIgnoresAC, heatStop: engine.heatStop)
    try store.save(restored.snapshot)
    savedForUpdate = true
    historyShutdownReason = .update
    shutdown()
  }
  private static func updatePreparationFailure(_ error: any Error) -> String {
    String(
      localized:
        "Couldn't prepare the update. Dilated is staying open: \(error.localizedDescription)")
  }
  /// Sleep must not be left disabled across a quit, update or removal. Reverts through the sudo
  /// path whenever a session is active or ours hasn't read normal, including a marker the service
  /// hasn't reported on yet or is still working on, when its last reading can be out of date. A
  /// failed restore reads again afterwards, so normal is trusted then too. While a request is still
  /// out, such as Sleep now during an enable, the reading is from before it.
  private func ensureClosedLidOff() async throws {
    let settled = closedLid.state?.phase == .off || closedLid.state?.phase == .failed
    let readsNormal =
      settled && !closedLid.busy && closedLid.state?.readback.confirmedDisabled == true
    if closedLid.hasLease || closedLid.pendingEnable || closedLid.restorationPending
      || (closedLidMarkerExists && !readsNormal)
    {
      try await closedLid.disable()
    }
  }
  static let helperApprovalNotice =
    String(
      localized:
        "Closed-lid mode now uses a one-time administrator approval instead of a helper. Set it up on the Closed lid page."
    )

  /// Shown once, after an upgrade from a build whose helper the user had approved, when the sudo
  /// rule that replaces it isn't usable yet. The marker file keeps it from repeating.
  private func noteHelperApprovalNoLongerApplies() {
    switch closedLidPermission.state {
    case .ready, .allowedByOtherRule: return
    default: break
    }
    let marker = endpoint.stateDirectory.appendingPathComponent("helper-approval-notice-shown")
    guard !FileManager.default.fileExists(atPath: marker.path) else { return }
    let origin = messageOrigin
    message = [message, Self.helperApprovalNotice].compactMap { $0 }.joined(separator: " ")
    // A load message stays one with the notice after it.
    if origin == .settingsLoad || origin == .triggerLoad { messageOrigin = origin }
    try? FileManager.default.createDirectory(
      at: endpoint.stateDirectory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    _ = FileManager.default.createFile(atPath: marker.path, contents: nil)
    onChange?()
  }

  /// Why a package can't be prepared right now.
  private enum PackageBlocker {
    case quitting, updating, closedLid, permissionChange, launchCheck, restoringSleep

    /// The rest need a person to end them.
    var finishesByItself: Bool { self == .launchCheck || self == .restoringSleep }

    var message: String {
      switch self {
      case .quitting:
        String(localized: "Dilated is already preparing or quitting. If it stays open, try again.")
      case .updating:
        String(localized: "Dilated is installing an update. Try again after it reopens.")
      case .closedLid:
        String(localized: "Closed-lid mode is on or changing. Turn it off, then try again.")
      case .permissionChange:
        String(
          localized:
            "A closed-lid permission change is still open. Finish or cancel it, then try again.")
      case .launchCheck:
        String(localized: "Dilated is still finishing its launch check. Try again in a moment.")
      case .restoringSleep:
        String(
          localized:
            "Dilated is still turning normal sleep back on. Try again in a moment. If this keeps happening, check the Closed lid page."
        )
      }
    }
  }

  private var packageBlocker: PackageBlocker? {
    if stopped || preparingToQuit { return .quitting }
    // A staged install still waits for this process to exit, so a package installer can't join it.
    if updater.blocksNewWork || updater.installStaged { return .updating }
    if engine.desiredState.closedLid || closedLid.hasLease || closedLid.pendingEnable {
      return .closedLid
    }
    if closedLidPermission.busy { return .permissionChange }
    if helperMigration.running { return .launchCheck }
    // Busy without a session or a pending enable is a sleep restore or Sleep now.
    if closedLid.busy || closedLid.restorationPending { return .restoringSleep }
    return nil
  }

  private func refusePackage(_ blocker: PackageBlocker) -> Bool {
    message = blocker.message
    onChange?()
    return false
  }

  /// Waits up to `limit` for the launch check and a pending sleep restore, then refuses with the
  /// reason if anything still stands in the way. A request whose client has gone by then is dropped.
  public func prepareForPackage(
    _ intent: PackageIntent, app: URL = Bundle.main.bundleURL,
    removeLidPermission: Bool = false,
    removeLoginItem: (() throws -> Void)? = nil,
    removeCommandLine: (() throws -> Void)? = nil,
    removeAgentHooks: (() -> Void)? = nil,
    waitingUpTo limit: Duration = .seconds(20),
    restoringWithin restoreLimit: Duration = .seconds(10),
    clientHasLeft: () -> Bool = { false }
  ) async -> Bool {
    // A second request is refused while one waits, so two preparations never run.
    guard !packageRequestWaiting else { return refusePackage(.quitting) }
    packageRequestWaiting = true
    // Closed lid that's only on for agents is turned off here instead of refusing the request.
    let turnsAgentsOff = closedLidOnlyForAgents && !clientHasLeft()
    if turnsAgentsOff {
      // Armed triggers stay armed: they wait out the request, and going ahead disarms them below.
      endClosedLidForAgents()
      // Before the commit, so whatever ends arming during the wait takes this too.
      withheldAgentsSwitch = true
      commit()
      // A restore that isn't confirmed is refused below, with its reason.
      try? await restoreForQuit(within: restoreLimit)
    }
    let end = ContinuousClock.now.advanced(by: limit)
    while !clientHasLeft(), packageBlocker?.finishesByItself == true, ContinuousClock.now < end {
      do { try await Task.sleep(for: .milliseconds(100)) } catch { break }
    }
    packageRequestWaiting = false
    // A request that ends here gives back the agents switch turned off above. Then the closed lid
    // that waited is queued.
    // No await from these checks to `preparingToQuit = true`, so nothing changes in between.
    // Nobody is waiting for an answer from a client that has gone, so there's no message either.
    if clientHasLeft() {
      if turnsAgentsOff { restoreAgentsSwitch() }
      queueAutomaticClosedLid()
      return false
    }
    if let blocker = packageBlocker {
      if turnsAgentsOff { restoreAgentsSwitch() }
      queueAutomaticClosedLid()
      return refusePackage(blocker)
    }
    preparingToQuit = true
    engine.cancelLeaving()
    withholdClosedLidArming()
    var failureMessage: String?
    // Nil until the restore below has run.
    var sleepRestored: Bool?
    defer {
      finishShutdownPreparation(
        failureMessage: failureMessage, sleepRestored: sleepRestored ?? !quitNeedsRestore)
    }
    let handoff = PackageHandoffStore(directory: endpoint.stateDirectory)
    do {
      try handoff.clear()
      let helperWasApproved = helperMigration.helperWasApproved
      // package-check needs the old helper's job gone, so finish (or retry) the migration here
      // and say why if it can't be.
      await helperMigration.run()
      if await helperMigration.helperJobStillPresent() {
        throw InputError(
          helperMigration.record?.displayText
            ?? String(
              localized:
                "Dilated couldn't confirm its old background helper is gone. Turn off Dilated under Login Items & Extensions in System Settings, then try again."
            )
        )
      }
      // A busy service is asked again. The limit leaves the command line's 60 s room for the rest.
      sleepRestored = false
      try await restoreForQuit(within: restoreLimit)
      sleepRestored = true
      // The client can go during either wait. Nothing has been removed or saved yet.
      if clientHasLeft() { return false }
      if intent == .uninstall {
        if removeLidPermission {
          switch await closedLidPermission.remove() {
          case .done: forgetWithheldClosedLidArming()
          case .cancelled:
            throw InputError(
              String(
                localized:
                  "Removing the closed-lid permission was cancelled. Run prepare-uninstall again, or leave out --remove-lid-permission."
              )
            )
          case .failed:
            throw InputError(
              closedLidPermission.lastError
                ?? String(localized: "Couldn't remove the closed-lid permission."))
          }
        }
        if let removeLoginItem {
          try removeLoginItem()
        } else {
          let service = SystemLoginItemService()
          if service.status == .enabled || service.status == .requiresApproval {
            try service.unregister()
          }
        }
        try loginRecovery?.unregisterIfNeeded()
        // Hooks would otherwise keep pointing at a binary that's about to disappear.
        if let removeAgentHooks = removeAgentHooks ?? agentHooksRemover {
          removeAgentHooks()
        } else {
          Self.removeAgentIntegrations(
            home: FileManager.default.homeDirectoryForCurrentUser,
            executable: app.appendingPathComponent("Contents/MacOS/dilated"))
        }
        if let removeCommandLine {
          try removeCommandLine()
        } else {
          let cli = CommandLineInstallation(
            source: app.appendingPathComponent("Contents/MacOS/dilated"))
          if cli.isInstalled { _ = try cli.remove() }
        }
      }
      var prepared = WakeEngine(
        snapshot: engine.snapshot, power: readPower(), batteryFloor: engine.batteryFloor,
        batteryFloorIgnoresAC: engine.batteryFloorIgnoresAC, heatStop: engine.heatStop)
      if intent == .uninstall { prepared.quit() }
      try store.save(prepared.snapshot)
      try handoff.save(
        .init(
          intent: intent, appPath: app.resolvingSymlinksInPath().path, preparedAt: Date(),
          helperWasApproved: intent == .update && helperWasApproved))
      savedForUpdate = true
      historyShutdownReason = intent == .update ? .update : .packageRemoval
      shutdown()
      let removalMessage =
        removeLidPermission
        ? String(
          localized:
            "Prepared for removal. Closed-lid permission, login item and owned command line link are removed."
        )
        : closedLidPermission.canRemove
          ? String(
            localized:
              "Prepared for removal. Login item and owned command line link are removed. The closed-lid permission stays until you run prepare-uninstall --remove-lid-permission, dilated lid-permission remove, or the Remove button on the Closed lid page."
          )
          : String(
            localized:
              "Prepared for removal. Login item and owned command line link are removed. The closed-lid permission stays until you run prepare-uninstall --remove-lid-permission."
          )
      message =
        intent == .update
        ? String(
          localized: "Prepared for update. Unexpired timers will keep their original deadlines.")
        : removalMessage
      return true
    } catch {
      try? handoff.clear()
      failureMessage =
        String(
          localized:
            "Couldn't prepare the package. Dilated is staying open: \(error.localizedDescription)")
      return false
    }
  }
  public func toggle() { engine.holds.isEmpty ? startDefault() : stopAll() }
  public func refreshPower() {
    let power = readPower()
    applyPower(power)
    commit()
    refreshTriggers()
    // A failed read defaults onBattery to false; it isn't AC, so it mustn't become the baseline.
    if power.sourceUnavailable != true, batteryTransition.update(onBattery: power.onBattery) {
      handleSystemTransition(.batteryPower)
    }
  }
  public func tick() {
    guard !stopped else { return }
    now = Date()
    let previous = engine.holds
    engine.tick(now: now)
    releaseWaitingAgents(now: now)
    dropClosedLidFromStalledAgents()
    for monitor in Array(downloads.values) { monitor.tick() }
    feedback.tick(uptime: ProcessInfo.processInfo.systemUptime, now: now)
    if engine.holds != previous {
      commit()
    } else if lastAssertionRefresh.map({ leavingClock() - $0 >= Self.maintenanceInterval }) ?? true
    {
      configureScreenSaver(applied: synchronizeAssertions())
      recordHistory()
    }
    if mouseJigglerEnabled {
      if stopped || preparingToQuit || engine.holds.isEmpty
        || ScreenSaverController.engineIsRunning()
      {
        setMouseJiggler(false)
      } else if !mouseJiggler.tick() {
        setMouseJiggler(false)
        message = String(
          localized: "Mouse jiggler stopped. Check Dilated’s Accessibility permission.")
      }
    }
    if agentLidGraceStart != nil, !holdingForNextAgentTurn() { queueClosedLidReset() }
    // A waiting hold can drop out without any hold changing, as a run that goes quiet does, and a
    // failed save can leave it unqueued.
    if lidKeptForTurn {
      lidKeptForTurn = false
      queueClosedLidReset()
      queueAutomaticClosedLid()
    }
    // Sleep is still off while closed lid waits for another agent turn, so leaving waits too.
    if engine.leavingSleepReady(uptime: leavingClock()), !holdingForNextAgentTurn() {
      queueLeavingAction()
    }
    onChange?()
    rescheduleTick()
  }
  /// How often assertions are renewed and the active history is checkpointed.
  static let maintenanceInterval: TimeInterval = 20
  /// Seconds until the next `tick()` has work to do. One second whenever anything needs per-second
  /// work, otherwise the time to the next maintenance deadline or feedback reminder, so a quiet
  /// indefinite hold wakes every 20 s instead of every second.
  ///
  /// Per-second work is a timed hold (expiry, agent lease or runner renewal, countdown), a download
  /// watch (quiet deadline and stall check), a pending leaving action (5 s grace), the Settings window
  /// (live statistics and remaining times), and a failed assertion sync (retried every tick).
  func nextTickInterval() -> TimeInterval {
    if engine.holds.contains(where: { $0.expiry != nil }) || !downloads.isEmpty
      || engine.leavingPending || settingsWindowOpen || agentLidGraceStart != nil
    {
      return 1
    }
    guard let last = lastAssertionRefresh else { return 1 }
    var wait = last + Self.maintenanceInterval - leavingClock()
    if let reminder = feedback.nextReminderUptime {
      wait = min(wait, reminder - ProcessInfo.processInfo.systemUptime)
    }
    return min(Self.maintenanceInterval, max(1, wait))
  }
  /// Schedules the next tick for `nextTickInterval()`. A timer that will fire sooner is kept, since an
  /// early tick only recomputes; one that would fire too late is replaced.
  private func rescheduleTick() {
    guard !stopped,
      !engine.holds.isEmpty || engine.leavingPending || agentLidGraceStart != nil
    else {
      timer?.invalidate()
      timer = nil
      scheduledTickInterval = nil
      return
    }
    let interval = nextTickInterval()
    if let timer, timer.isValid {
      if interval <= 1 {
        if timer.timeInterval == 1 { return }
      } else if timer.timeInterval == 0, timer.fireDate > Date(),
        timer.fireDate <= Date().addingTimeInterval(interval + 0.5)
      {
        return
      }
    }
    timer?.invalidate()
    let next = Timer(timeInterval: interval <= 1 ? 1 : interval, repeats: interval <= 1) {
      [weak self] fired in
      let firedID = ObjectIdentifier(fired)
      let oneShot = fired.timeInterval == 0
      MainActor.assumeIsolated {
        // A one-shot timer is still valid while its own callback runs, and Foundation invalidates it
        // when the callback returns. Drop it first so the reschedule in `tick()` always makes a successor.
        if let self, oneShot, self.timer.map(ObjectIdentifier.init) == firedID { self.timer = nil }
        self?.tick()
      }
    }
    next.tolerance = interval <= 1 ? 0.1 : min(2, interval / 10)
    RunLoop.main.add(next, forMode: .common)
    timer = next
    scheduledTickInterval = interval
  }
  /// The date a control request and a user's return are judged by. A test moves it to let leases
  /// run without waiting.
  @ObservationIgnored var leaseDate: @MainActor () -> Date = { Date() }
  public func control(
    _ request: ControlRequest, origin: ControlOrigin = .commandLine
  ) async -> ControlResponse {
    // A preparation can still be cancelled, so work already held may renew and finish by ID.
    let heldWork = [.renew, .release].contains(request.action) && request.id != nil
    guard !stopped, !preparingToQuit || heldWork else {
      return ControlResponse(
        ok: false, message: String(localized: "Dilated is quitting."), code: "unavailable")
    }
    // A hook that has given up never gets the ID, so nothing could end a hold made for it.
    if [.lease, .runner].contains(request.action), LocalSocketServer.clientHasLeft() {
      return ControlResponse(ok: false, code: "unavailable")
    }
    if updater.blocksNewWork,
      ![.status, .stopAll, .release, .cancelLeaving].contains(request.action)
    {
      return ControlResponse(
        ok: false, message: String(localized: "Dilated is installing an update."),
        code: "unavailable")
    }
    if settingsRecoveryIssue != nil,
      ![
        .status, .stopAll, .release, .cancelLeaving, .helperStatus, .helperRemove, .prepareUpdate,
        .prepareUninstall, .lidPermissionStatus, .lidPermissionRemove,
      ]
      .contains(request.action)
    {
      return ControlResponse(
        ok: false, snapshot: engine.snapshot, message: attention, code: "settingsRecovery")
    }
    if request.action == .prepareUpdate || request.action == .prepareUninstall {
      guard !isolatedForUISmoke else {
        return ControlResponse(
          ok: false, message: String(localized: "Package preparation is off in the UI smoke run."),
          code: "unavailable")
      }
      let ready = await prepareForPackage(
        request.action == .prepareUpdate ? .update : .uninstall,
        removeLidPermission: request.action == .prepareUninstall && request.removeLidPermission,
        clientHasLeft: LocalSocketServer.clientHasLeft)
      return ControlResponse(
        ok: ready, message: message, code: ready ? nil : "packageFailure",
        appPID: ready ? ProcessInfo.processInfo.processIdentifier : nil)
    }
    if [.helperStatus, .helperSetup, .helperRemove].contains(request.action) {
      return await controlHelper(request.action)
    }
    if [.lidPermissionStatus, .lidPermissionInstall, .lidPermissionRemove].contains(request.action)
    {
      return await controlLidPermission(request.action)
    }
    guard !request.closedLid || [.start, .lease, .runner, .toggle].contains(request.action) else {
      return ControlResponse(
        ok: false,
        message: String(
          localized: "Renewals can't enable closed lid. Start a new hold or use the menu."),
        code: "invalidRequest")
    }
    applyPower(readPower())
    if request.action == .renew { releaseWaitingAgents(now: Date()) }
    // Read before the request takes a finished run's hold away, and before the finish counts as word
    // from the run. One gone quiet or left waiting too long has given closed lid up already.
    let gaveUp = agentLidHoldIDs.intersection(stalledAgentRuns)
    let hadClosedLid = engine.holds.contains {
      $0.id == request.id && $0.closedLid == true && !gaveUp.contains($0.id)
    }
    var effective = request
    effective.closedLid = false
    effective.lowPowerOverride = request.lowPowerOverride || settings.overrideLowPower
    var response = ControlRouter.handle(
      effective, engine: &engine, now: leaseDate(), origin: origin)
    var transitionID: UUID?
    var transition: AgentActivity.Run?
    // The renewal of a set-aside hold is refused, but what the hook reported still happened.
    if response.setAside == true, let id = request.id, let phase = request.agentPhase {
      _ = agents.transition(id: id, phase: phase, holds: engine.holds, uptime: leavingClock())
    }
    if response.ok, let phase = request.agentPhase {
      switch (request.action, phase) {
      case (.lease, .working), (.renew, .working), (.renew, .waiting):
        transitionID = response.id
      case (.release, .finished):
        transitionID = request.id
      default: break
      }
      if let id = transitionID {
        transition = agents.transition(
          id: id, phase: phase, holds: engine.holds, uptime: leavingClock())
        transitionID = transition?.id
        // Before the commit, which would otherwise turn closed lid off.
        if transition?.phase == .finished && hadClosedLid { waitForNextAgentTurn() }
      }
    }
    if !commit(agentTransition: transitionID) {
      if request.action == .leaving { cancelLeaving() }
      if [.start, .lease, .runner, .toggle].contains(request.action), let id = response.id {
        // The caller is told the start failed, so don't leave the hold running.
        engine.stop(id: id)
        response.id = nil
        commit()
        response.snapshot = engine.snapshot
      }
      response.ok = false
      response.message = message
      response.code = "systemFailure"
    }
    if response.ok, request.closedLid, let id = response.id {
      do { try await setClosedLid(id: id, enabled: true, allowPrompt: false) } catch {
        engine.stop(id: id, reason: .helperFailure)
        commit()
        try? await synchronizeClosedLid()
        response.ok = false
        response.id = nil
        response.message = error.localizedDescription
        response.code = "helperFailure"
      }
    }
    // A preparation restores sleep itself.
    if response.ok, !preparingToQuit, [.stopAll, .release, .toggle].contains(request.action) {
      do { try await synchronizeClosedLid() } catch {
        response.ok = false
        response.message = error.localizedDescription
        response.code = "helperFailure"
      }
    }
    response.snapshot = engine.snapshot
    response.leavingPending = engine.leavingPending
    response.helper = closedLid.state
    if request.action == .status { response.appPID = ProcessInfo.processInfo.processIdentifier }
    if response.ok, let transition {
      feedback.agentChanged(transition)
      if transition.phase == .finished {
        fireEvent(.agentFinished, label: transition.label)
      }
    }
    if response.ok, request.action == .status, settingsRecoveryIssue != nil {
      response.message = attention
    }
    return response
  }
  private func controlLidPermission(_ action: ControlAction, deprecationNote: String? = nil) async
    -> ControlResponse
  {
    func reply(ok: Bool, message: String, code: String? = nil) -> ControlResponse {
      ControlResponse(
        ok: ok, snapshot: engine.snapshot,
        message: [message, deprecationNote].compactMap { $0 }.joined(separator: " "), code: code,
        helper: closedLid.state, lidPermission: closedLidPermission.state?.word)
    }
    guard !closedLidPermission.busy || action == .lidPermissionStatus else {
      return reply(
        ok: false, message: String(localized: "Closed-lid permission setup is still running."),
        code: "unavailable")
    }
    switch action {
    case .lidPermissionInstall:
      let result = await setUpClosedLidPermission()
      switch result {
      case .cancelled:
        return reply(
          ok: true, message: String(localized: "Cancelled. Nothing changed."), code: "cancelled")
      case .failed:
        return reply(
          ok: false,
          message: closedLidPermission.lastError ?? message ?? closedLidPermission.summary,
          code: "permissionFailure")
      case .done:
        return reply(ok: true, message: closedLidPermission.summary)
      }
    case .lidPermissionRemove:
      let result = await removeClosedLidPermission()
      switch result {
      case .cancelled:
        return reply(
          ok: true, message: message ?? String(localized: "Cancelled. Nothing changed."),
          code: "cancelled")
      case .failed:
        return reply(
          ok: false,
          message: closedLidPermission.lastError ?? message ?? closedLidPermission.summary,
          code: "permissionFailure")
      case .done:
        return reply(
          ok: true,
          message: String(localized: "Closed lid is off and the permission has been removed."))
      }
    default:
      await closedLidPermission.refresh()
      return reply(ok: true, message: closedLidPermission.summary)
    }
  }
  public func setUpClosedLidPermission() async -> ClosedLidPermissionModel.Result {
    closedLidPermission.clearError()
    guard allowNewWork() else { return .failed }
    let result = await closedLidPermission.install()
    message = closedLidPermission.lastError
    onChange?()
    return result
  }
  public func removeClosedLidPermission() async -> ClosedLidPermissionModel.Result {
    closedLidPermission.clearError()
    guard allowNewWork(allowSettingsRecovery: true) else { return .failed }
    let wasInUse =
      closedLidArmedForAnything || pendingLidRequest != nil || engine.desiredState.closedLid
      || closedLid.hasLease
    resetClosedLidArming()
    // An enable still in flight must fail its post-enable check and re-synchronize, not re-arm.
    pendingLidRequest = nil
    engine.clearClosedLidRequests()
    commit()
    do { try await synchronizeClosedLid() } catch {
      message = error.localizedDescription
      onChange?()
      return .failed
    }
    let result = await closedLidPermission.remove()
    message = closedLidPermission.lastError
    // Closed lid went off before the admin prompt, and cancelling that doesn't turn it back on.
    if result == .cancelled, wasInUse {
      message = String(localized: "Closed lid is off, but its permission wasn't removed.")
    }
    onChange?()
    return result
  }
  public func restoreNormalSleep() async {
    let restored = await closedLidPermission.restoreNormalSleep() == .done
    if restored { helperMigration.sleepRestored() }
    // The service may still hold a failed state from before the restore until its next tick, so
    // ignore anything it built earlier than this.
    if restored { restoredAtSequence = closedLid.state?.sequence ?? 0 }
    message = closedLidPermission.lastError
    syncLiveRevertFailure()
    onChange?()
  }

  /// A live session's revert that macOS hasn't confirmed: the service is retrying, and the user
  /// gets Restore normal sleep and an alert. Sleep another app disabled isn't ours to restore.
  private func syncLiveRevertFailure() {
    let failure: String? = {
      guard let state = closedLid.state, state.phase == .failed, state.ownsSleep,
        !state.foreignSleepDisabled, !state.readback.confirmedDisabled,
        state.sequence > restoredAtSequence
      else { return nil }
      return state.message ?? String(localized: "macOS hasn't confirmed normal sleep.")
    }()
    closedLidPermission.setLiveRevertFailure(failure)
    guard let failure else {
      sleepRestoreAlertRaised = false
      return
    }
    guard !sleepRestoreAlertRaised else { return }
    sleepRestoreAlertRaised = true
    guard !quitInProgress else { return }
    // Outside the controller's callback so a modal alert can't re-enter its snapshot drain.
    Task { @MainActor [weak self] in self?.onSleepRestoreFailed?(failure) }
  }
  /// `dilated helper ...` is kept one release as an alias of `lid-permission`.
  private func controlHelper(_ action: ControlAction) async -> ControlResponse {
    let mapped: ControlAction =
      switch action {
      case .helperSetup: .lidPermissionInstall
      case .helperRemove: .lidPermissionRemove
      default: .lidPermissionStatus
      }
    return await controlLidPermission(
      mapped,
      deprecationNote: String(
        localized: "dilated helper is deprecated. Use dilated lid-permission."))
  }
  public func openURL(_ url: URL) async {
    guard settings.urlAutomation else {
      message = String(
        localized: "Allow automation links is off. Turn it on in Settings → Advanced.")
      onChange?()
      return
    }
    do {
      let request = try URLInput.parse(url)
      guard !request.closedLid || settings.closedLidURLAutomation else {
        throw HelperClientError.rejected(
          String(localized: "Allow closed-lid automation links on the Closed lid page first."))
      }
      let response = await control(request, origin: .url)
      if !response.ok { message = response.message }
    } catch { message = error.localizedDescription }
    onChange?()
  }
  public func shutdown() {
    guard !stopped else { return }
    stopped = true
    configureThermalObserver()
    leavingTask?.cancel()
    leavingTask = nil
    resetClosedLidArming()
    automaticLidTask?.cancel()
    triggerMonitor?.stop()
    triggerMonitor = nil
    timer?.invalidate()
    timer = nil
    scheduledTickInterval = nil
    closedLid.invalidate()
    configureLidScreenSaver()
    feedback.stop()
    driveAlive.stop()
    eventDispatcher.stop()
    setMouseJiggler(false)
    screenSaver.stop()
    for monitor in downloads.values { monitor.stop() }
    downloads.removeAll()
    for watch in appRuns.values { watch.stop() }
    appRuns.removeAll()
    engine.quit(reason: historyShutdownReason)
    now = Date()
    recordHistory()
    if !savedForUpdate {
      do { try store.save(engine.snapshot) } catch {
        message = String(localized: "Couldn't clear saved holds: \(error.localizedDescription)")
      }
    }
    assertions.releaseAll()
  }
  private static let log = Logger(subsystem: "com.codeswhat.dilated", category: "AppModel")
  private func allowNewWork(allowSettingsRecovery: Bool = false) -> Bool {
    guard !stopped, !preparingToQuit, !updater.blocksNewWork else {
      Self.log.info(
        "allowNewWork refused: stopped=\(self.stopped, privacy: .public) preparingToQuit=\(self.preparingToQuit, privacy: .public) updaterBlocks=\(self.updater.blocksNewWork, privacy: .public)"
      )
      message = String(localized: "Dilated is finishing an update or quitting.")
      onChange?()
      return false
    }
    if settingsRecoveryIssue != nil && !allowSettingsRecovery {
      Self.log.info("allowNewWork refused: settings recovery issue")
      message = String(
        localized: "Couldn't read settings. Open Settings to recover before starting a hold.")
      onChange?()
      return false
    }
    return true
  }
  @discardableResult private func mutate(_ change: (inout WakeEngine) throws -> Void) -> WakeError?
  {
    do {
      applyPower(readPower())
      try change(&engine)
      message = nil
      commit()
      return nil
    } catch {
      message = error.localizedDescription
      commit()
      onChange?()
      return error as? WakeError
    }
  }
  /// `recordAfterApplying` holds the history and feedback update back until the assertions are in
  /// place, and returns `false` without touching either when they aren't. A caller that can roll the
  /// engine back uses it so a rejected replacement never reaches history.
  @discardableResult private func commit(
    resetClosedLid: Bool = true, saveState: Bool = true, recordAfterApplying: Bool = false,
    agentTransition: UUID? = nil, reportSaveFailure: Bool = false
  ) -> Bool {
    // `shutdown()` saved what comes back and dropped the assertions. A late callback would save the
    // emptied engine over it.
    guard !stopped else { return false }
    now = Date()
    if engine.automationPaused {
      if closedLidArmedForAnything { resetClosedLidArming() }
    } else if !settings.triggersEnabled {
      if !armedClosedLidTriggers.isEmpty || armingClosedLidTrigger != nil
        || !withheldLidTriggers.isEmpty
      {
        resetTriggerLidArming()
      }
    }
    // With no hold left to stop while waiting for another turn, the limits are checked here.
    if agentLidGraceStart != nil,
      engine.limitStops(lowPowerOverride: settings.overrideLowPower)
    {
      resetClosedLidArming()
    }
    // Closed lid that's wanted again ends the wait, so it can't outlast that hold.
    if engine.desiredState.closedLid { agentLidGraceStart = nil }
    let activeIDs = Set(engine.holds.map(\.id))
    agents.retain(activeIDs, setAside: Set(engine.userReturnRestoration?.holds.map(\.id) ?? []))
    agentLidHoldIDs.formIntersection(activeIDs)
    for id in Array(downloads.keys) where !activeIDs.contains(id) {
      downloads.removeValue(forKey: id)?.stop()
    }
    for id in Array(appRuns.keys) where !activeIDs.contains(id) {
      appRuns.removeValue(forKey: id)?.stop()
    }
    if engine.automationPaused {
      triggerMonitor?.stop()
      triggerMonitor = nil
    }
    var saved = true
    if saveState {
      do { try store.save(engine.snapshot) } catch {
        message = String(localized: "Couldn't save awake state: \(error.localizedDescription)")
        saved = false
      }
    }
    if !recordAfterApplying { recordHistory(agentTransition: agentTransition) }
    let applied = synchronizeAssertions()
    if recordAfterApplying {
      guard applied else { return false }
      recordHistory()
    }
    driveAlive.configure(
      settings.driveAlive, awake: applied && !engine.holds.isEmpty, paused: engine.automationPaused)
    configureScreenSaver(applied: applied)
    if resetClosedLid { queueClosedLidReset() }
    rescheduleTick()
    updateTriggerLidStatuses()
    if saved && applied { queueAutomaticClosedLid() }
    onChange?()
    if !saved && reportSaveFailure { feedback.reportUnsavedAction() }
    return saved && applied
  }
  /// A display hold only counts once its assertions are in place, so a failed synchronize disarms the
  /// saver check and the next successful one, from `commit()` or the periodic refresh, arms it again.
  private func configureScreenSaver(applied: Bool) {
    screenSaver.configure(
      enabled: settings.screenSaverAfterIdle, minutes: settings.screenSaverIdleMinutes,
      displayHeld: applied && engine.desiredState.displayAwake)
  }
  func resetScreenSaverForWake() { screenSaver.resetForWake() }
  func systemDidWake() {
    screenSaver.systemDidWake()
    lidScreenSaver.resync()
  }
  /// Watches the lid only while the setting is on and closed-lid is armed. Starting the saver
  /// leaves holds, closed-lid and its limits alone.
  private func configureLidScreenSaver() {
    lidScreenSaver.onFailure = { [weak self] text in
      guard let self, !self.stopped else { return }
      self.message = text
      self.onChange?()
    }
    lidScreenSaver.configure(
      active: settings.closedLidScreenSaver && closedLid.active && !stopped)
  }
  @discardableResult private func synchronizeAssertions() -> Bool {
    guard !stopped else { return false }
    if engine.holds.isEmpty { setMouseJiggler(false) }
    do {
      try assertions.synchronize(holds: engine.holds, now: Date())
      lastAssertionRefresh = leavingClock()
      return true
    } catch {
      setMouseJiggler(false)
      message = error.localizedDescription
      return false
    }
  }
  func capturePowerHistory(
    _ kind: PowerHistoryRecord.Kind, at date: Date = Date(),
    causes: () -> PowerHistoryCauses = PowerHistoryCauses.current
  ) {
    guard !stopped, historyAvailable, history.powerIssue == nil, settings.historyEnabled,
      settings.powerHistoryEnabled
    else {
      pendingSleep = nil
      return
    }
    var cause: String?
    switch kind {
    case .sleep:
      // Last Sleep Reason still refers to the previous cycle until the Mac wakes.
      pendingSleep = date
    case .wake:
      let values = causes()
      if let pendingSleep, let reason = values.sleep {
        history.setSleepCause(at: pendingSleep, cause: reason)
      }
      pendingSleep = nil
      cause = values.wake
    }
    let live = engine.holds.filter { ($0.expiry ?? .distantFuture) > date }
    history.recordPowerEvent(
      .init(
        kind: kind, at: date, cause: cause,
        assertionTypes: assertions.activeTypes, holdLabels: live.map(\.label)))
    historyNeedsCompaction = true
  }

  /// Runs the actions for an event. Quitting, updating and removal stay quiet. Internal so a test
  /// can raise an agent finish inside a preparation.
  func fireEvent(_ event: EventAction.Event, label: String = "", reason: String = "") {
    guard eventsReady, !stopped else { return }
    if preparingToQuit {
      // Ends and finishes wait to hear whether the preparation fails.
      if event != .holdStarted { heldBackEvents.append((event, label, reason)) }
    } else if !updater.blocksNewWork {
      eventDispatcher.dispatch(event, actions: settings.eventActions, label: label, reason: reason)
    }
  }

  private func recordHistory(agentTransition: UUID? = nil) {
    let events = engine.takeHistoryEvents()
    guard settingsRecoveryIssue == nil else { return }
    for event in events {
      switch event.kind {
      case .started: fireEvent(.holdStarted, label: event.hold.label)
      case .ended:
        fireEvent(.holdEnded, label: event.hold.label, reason: event.endReason?.rawValue ?? "")
      case .extended, .retimed: break
      }
    }
    for event in events {
      guard let reason = event.endReason, reason != .stopped, reason != .expired else { continue }
      Self.log.info(
        "hold ended by \(reason.rawValue, privacy: .public): source=\(event.hold.source.rawValue, privacy: .public)"
      )
    }
    let guardReasons: [HoldEndReason] = [.lowBattery, .lowPowerMode, .tooHot]
    if events.contains(where: { $0.endReason.map(guardReasons.contains) == true }),
      closedLidArmedForAnything
    {
      resetClosedLidArming()
      for hold in engine.holds where hold.source == .trigger {
        engine.setClosedLid(id: hold.id, enabled: false)
      }
    }
    feedback.update(
      settings: settings.feedback, events: events, holds: engine.holds,
      uptime: ProcessInfo.processInfo.systemUptime, baseline: !hasBegun,
      agentTransition: agentTransition)
    guard historyAvailable else { return }
    if !settings.historyEnabled || !settings.powerHistoryEnabled { pendingSleep = nil }
    let changedRecording = historyWasEnabled != settings.historyEnabled
    if settings.historyEnabled {
      if changedRecording {
        history.receive(engine.holds.map { .init(hold: $0, at: now) }, now: now)
      }
      history.receive(events, now: now)
    } else if changedRecording {
      history.finishActive(at: now, reason: .recordingDisabled)
    }
    historyWasEnabled = settings.historyEnabled
    let completed = events.contains { $0.endReason != nil }
    historyNeedsCompaction = historyNeedsCompaction || changedRecording || completed
    guard
      historyNeedsCompaction || changedRecording || !events.isEmpty
        || (!history.active.isEmpty && now.timeIntervalSince(lastHistoryCheckpoint) >= 20)
    else { return }
    do {
      history = try historyStore.save(
        history, now: now, retentionDays: settings.historyRetentionDays,
        includingRecords: historyNeedsCompaction || changedRecording || completed)
      historyNeedsCompaction = false
      lastHistoryCheckpoint = now
      historyIssue = nil
    } catch {
      historyIssue = String(localized: "Couldn't save history: \(error.localizedDescription)")
    }
  }
  func clearDamagedPowerHistory() throws {
    try historyStore.clearPowerHistory(&history)
    pendingSleep = nil
    onChange?()
  }
  public func clearHistory() {
    now = Date()
    pendingSleep = nil
    history.clear(at: now)
    historyAvailable = true
    if settings.historyEnabled {
      history.receive(engine.holds.map { .init(hold: $0, at: now) }, now: now)
    }
    historyNeedsCompaction = true
    recordHistory()
    onChange?()
  }
  public func exportHistory() throws -> Data {
    guard historyAvailable else {
      throw HistoryError(historyIssue ?? String(localized: "History is unavailable."))
    }
    return try historyStore.export(history, now: Date())
  }
  private func writeSettings(_ value: AppSettings, recovering: Bool = false) throws {
    guard settingsRecoveryIssue == nil || recovering else {
      throw InputError(
        String(localized: "Recover unreadable settings in Settings before making changes."))
    }
    try PrivateFile.write(try JSONEncoder().encode(value), to: settingsFile)
  }
  /// Saves a private copy of the settings bytes in the state directory's `recovery` folder.
  private func backUpSettings(_ original: Data) throws -> URL {
    let directory = endpoint.stateDirectory.appendingPathComponent("recovery", isDirectory: true)
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
    let backup = directory.appendingPathComponent("settings-\(UUID().uuidString).json")
    try PrivateFile.write(original, to: backup)
    return backup
  }
  /// What the menu treats as closed-lid being in effect: a live lease, or the Mac still reading sleep as disabled.
  private var closedLidInEffect: Bool {
    closedLid.active || closedLid.state?.readback.effectiveDisabled == true
  }
  /// True while closed-lid mode is on or coming on, so a full reset would turn it off.
  var resetEndsClosedLid: Bool {
    engine.desiredState.closedLid || agentLidGraceStart != nil || pendingLidRequest != nil
      || closedLid.pendingEnable || closedLid.restorationPending
  }
  /// What the reset confirmation says about closed lid. Empty when a reset doesn't change it.
  var resetClosedLidNote: String {
    if resetEndsClosedLid {
      return engine.holds.isEmpty
        ? String(
          localized:
            "Closed-lid mode is on. Resetting turns it off, so closing the lid will sleep the Mac. "
        )
        : String(
          localized:
            "Closed-lid mode is on. Resetting turns it off, so closing the lid will sleep the Mac. The session keeps running. "
        )
    }
    return closedLidArmedForAnything
      ? String(localized: "Resetting also turns off closed lid for agents and triggers. ") : ""
  }
  /// Backs up the current settings, then writes defaults. Running holds, triggers and history are
  /// left alone, and the trigger switch and onboarding flag keep their values so a reset can't
  /// start a hold by itself or bring the welcome card back. Closed-lid is the one exception: the
  /// defaults change its limits, so it's ended first through the same path as its own toggle and
  /// the hold itself keeps running.
  @discardableResult func resetAllSettings() async throws -> URL {
    var backup: URL?
    let closedLidWasInEffect = closedLidInEffect
    do {
      guard settingsRecoveryIssue == nil else {
        throw InputError(String(localized: "Recover unreadable settings first."))
      }
      guard allowNewWork() else {
        throw InputError(message ?? String(localized: "Dilated is unavailable."))
      }
      let current =
        FileManager.default.fileExists(atPath: settingsFile.path)
        ? try Data(contentsOf: settingsFile) : try JSONEncoder().encode(preferences)
      backup = try backUpSettings(current)
      settingsResets += 1
      // What's set to turn closed lid on by itself isn't a saved setting, but it goes off too: the
      // reset clears the battery warning it was turned on with. So does closed lid that's still
      // coming on, which mustn't arrive after the reset. A sleep restore that an earlier try left
      // unconfirmed is tried again.
      if closedLidArmedForAnything || pendingLidRequest != nil || closedLid.restorationPending {
        resetClosedLidArming()
        pendingLidRequest = nil
        commit()
        try await synchronizeClosedLid()
      }
      for id in engine.holds.filter({ $0.closedLid == true }).map(\.id) {
        try await setClosedLid(id: id, enabled: false)
      }
      var defaults = AppSettings()
      defaults.triggersEnabled = preferences.triggersEnabled
      defaults.onboardingComplete = preferences.onboardingComplete
      try applySettings(defaults)
      Self.log.info("settings reset to defaults")
      onChange?()
      return backup!
    } catch {
      if let backup { try? FileManager.default.removeItem(at: backup) }
      // Only an affirmative readback of normal sleep counts as off; a missing or unavailable one doesn't.
      let closedLidOff =
        closedLidWasInEffect && closedLid.state?.readback.effectiveDisabled == false
      let reason = error.localizedDescription
      throw InputError(
        closedLidOff
          ? String(
            localized: "Settings were not reset, but closed-lid mode was turned off. \(reason)")
          : String(localized: "Settings were not reset. \(reason)"))
    }
  }
  @discardableResult func resetUnreadableSettings() throws -> URL {
    guard settingsRecoveryIssue != nil else {
      throw InputError(String(localized: "Settings don't need recovery."))
    }
    guard allowNewWork(allowSettingsRecovery: true) else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    let backup = try backUpSettings(try Data(contentsOf: settingsFile))
    try store.save(engine.snapshot)
    let defaults = AppSettings()
    try writeSettings(defaults, recovering: true)
    preferences = defaults
    engine.batteryFloor = nil
    engine.batteryFloorIgnoresAC = defaults.batteryFloorIgnoresAC
    engine.heatStop = defaults.heatStop
    configureThermalObserver()
    settingsRecoveryIssue = nil
    message = nil
    commit()
    return backup
  }
  func startScript(_ options: ScriptStartOptions) async throws -> UUID {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    applyPower(readPower())
    var candidate = engine
    let previous = candidate.holds.filter { $0.source == .appleScript }.map(\.id)
    let duration =
      options.usesDefaultDuration
      ? (settings.defaultMinutes > 0 ? Double(settings.defaultMinutes * 60) : nil)
      : options.duration
    let hold: Hold
    do {
      hold = try candidate.start(
        source: .appleScript, label: "AppleScript",  // not localized: saved hold label
        duration: duration,
        displayAwake: !(options.displaySleepAllowed ?? settings.allowDisplaySleep),
        lowPowerOverride: settings.overrideLowPower)
      for id in previous { candidate.stop(id: id, reason: .reconfigured) }
    } catch {
      commit()
      throw error
    }
    try applyAutomationCandidate(candidate)
    try await synchronizeClosedLid()
    return hold.id
  }
  private func applyAutomationCandidate(_ candidate: WakeEngine) throws {
    // The assertions are the step most likely to fail, so check them before the store, the engine or
    // history see the replacement. A failed create releases everything, so put the current holds'
    // assertions back.
    do {
      try assertions.synchronize(holds: candidate.holds, now: Date())
    } catch {
      // applyPower ran on the live engine earlier and may have ended holds, so commit them too.
      commit()
      let failure = error.localizedDescription
      message = failure
      onChange?()
      throw InputError(failure)
    }
    do {
      try store.save(candidate.snapshot)
    } catch {
      commit()
      throw error
    }
    let original = engine
    engine = candidate
    guard commit(saveState: false, recordAfterApplying: true) else {
      let failure = message ?? String(localized: "Couldn't apply awake state.")
      engine = original
      try? store.save(engine.snapshot)
      commit()
      message = failure
      onChange?()
      throw InputError(failure)
    }
  }
  func scriptClosedLidTarget() throws -> UUID {
    let holds = engine.holds.filter { $0.expiry.map { $0 > Date() } ?? true }
    let own = holds.filter { $0.source == .appleScript }
    if own.count == 1 { return own[0].id }
    if own.isEmpty && holds.count == 1 { return holds[0].id }
    throw InputError(
      String(
        localized:
          "Closed lid needs an AppleScript hold or exactly one active hold. Supply a hold ID in Shortcuts when several holds are active."
      )
    )
  }
  private func requireClosedLidSetup() async throws {
    await closedLidPermission.refresh()
    guard closedLidPermission.state?.isUsable == true else {
      throw InputError(String(localized: "Set up closed-lid permission in Dilated first."))
    }
  }
  func setAutomationClosedLid(id: UUID, enabled: Bool) async throws {
    applyPower(readPower())
    commit()
    if enabled {
      if engine.automationPaused { throw WakeError.automationPaused }
      let resets = settingsResets
      try await requireClosedLidSetup()
      // A reset meanwhile turns closed lid off and puts its limits back.
      guard resets == settingsResets else {
        throw InputError(
          String(localized: "Settings were reset, so closed lid stayed off. Try again."))
      }
    }
    try await setClosedLid(id: id, enabled: enabled, allowPrompt: false, requireAutomation: true)
  }
  static func presetsText(_ presets: [Int]) -> String {
    presets.map(String.init).joined(separator: ", ")
  }
  static let presetsError = String(localized: "Use up to 10 durations between 1 and 10080 minutes.")
  func clearPresetsError() {
    if messageOrigin == .invalidPresets { message = nil }
  }
  static func presetValues(_ text: String) -> [Int]? {
    let parts = text.split(separator: ",", omittingEmptySubsequences: false)
    let values = parts.compactMap { Int($0.trimmingCharacters(in: .whitespaces)) }
    guard !values.isEmpty, values.count == parts.count, values.count <= 10,
      values.allSatisfy({ (1...10080).contains($0) })
    else { return nil }
    return Array(Set(values)).sorted()
  }
  @discardableResult func applyPresets(text: String) -> Bool {
    guard let values = Self.presetValues(text) else {
      message = Self.presetsError
      messageOrigin = .invalidPresets
      return false
    }
    var value = settings
    value.presets = values
    if value.defaultMinutes != 0 && !value.presets.contains(value.defaultMinutes) {
      value.defaultMinutes = 0
    }
    do { try applySettings(value) } catch {
      message = String(localized: "Couldn't save settings: \(error.localizedDescription)")
      messageOrigin = .presetSave
      onChange?()
      return false
    }
    if messageOrigin == .presetSave { message = nil }
    clearPresetsError()
    onChange?()
    return true
  }
  func setTriggersEnabled(_ enabled: Bool) throws {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    var value = settings
    value.triggersEnabled = enabled
    try applySettings(value)
    reconcileTriggers(lastTriggerInputs)
    refreshTriggers()
    guard commit() else {
      throw InputError(message ?? String(localized: "Couldn't apply trigger state."))
    }
  }
  func setScriptDisplayAwake(_ enabled: Bool) throws {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    applyPower(readPower())
    if engine.holds.isEmpty {
      var value = settings
      value.allowDisplaySleep = !enabled
      try applySettings(value)
    } else {
      for id in engine.holds.map(\.id) { engine.setDisplayAwake(id: id, enabled: enabled) }
    }
    guard commit() else {
      throw InputError(message ?? String(localized: "Couldn't apply display sleep state."))
    }
  }
  func importCustomGlyph(from file: URL, variant: CustomGlyphVariant = .active) async throws {
    let read = Task.detached(priority: .utility) { try CustomGlyphStore.readInput(file) }
    let data = try await withTaskCancellationHandler {
      try await read.value
    } onCancel: {
      read.cancel()
    }
    try Task.checkCancellation()
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    let store = CustomGlyphStore(directory: endpoint.stateDirectory)
    if variant == .idle {
      guard let active = settings.customGlyph, (try? store.image(active)) != nil else {
        throw InputError(String(localized: "Import a valid active PNG before adding an idle PNG."))
      }
    }
    let imported = try store.save(data, name: file.lastPathComponent)
    let old = variant == .active ? settings.customGlyph : settings.customIdleGlyph
    var value = settings
    if variant == .active { value.customGlyph = imported } else { value.customIdleGlyph = imported }
    value.useCustomGlyph = true
    do { try applySettings(value) } catch {
      try? store.remove(imported)
      throw error
    }
    customGlyphIssue = nil
    customGlyphCleanupIssue = nil
    do { try removeUnusedCustomGlyphs([old]) } catch {
      message =
        String(
          localized:
            "The new icon is saved, but its previous file couldn't be removed: \(error.localizedDescription)"
        )
    }
    onChange?()
  }
  private func removeUnusedCustomGlyphs(_ previous: [CustomGlyph?]) throws {
    let retained = Set([settings.customGlyph, settings.customIdleGlyph].compactMap { $0?.id })
    var removed: Set<UUID> = []
    let store = CustomGlyphStore(directory: endpoint.stateDirectory)
    for glyph in previous.compactMap({ $0 })
    where !retained.contains(glyph.id) && removed.insert(glyph.id).inserted {
      try store.remove(glyph)
    }
  }
  func removeCustomIdleGlyph() throws {
    let old = settings.customIdleGlyph
    var value = settings
    value.customIdleGlyph = nil
    try applySettings(value)
    customGlyphIssue = nil
    try removeUnusedCustomGlyphs([old])
    onChange?()
  }
  func removeCustomGlyph() throws {
    let old = [settings.customGlyph, settings.customIdleGlyph]
    var value = settings
    value.customGlyph = nil
    value.customIdleGlyph = nil
    value.useCustomGlyph = false
    try applySettings(value)
    customGlyphIssue = nil
    defer { onChange?() }
    do {
      try removeUnusedCustomGlyphs(old)
      customGlyphCleanupIssue = nil
    } catch {
      customGlyphCleanupIssue =
        String(
          localized:
            "Switched to built-in icons, but a PNG file couldn't be removed: \(error.localizedDescription)"
        )
      throw error
    }
  }
  func enableFeedbackNotifications() async -> Bool {
    guard allowNewWork(), await feedback.requestPermission(), allowNewWork() else { return false }
    var value = settings
    value.feedback.notifications = true
    do {
      try applySettings(value)
      onChange?()
      return true
    } catch {
      message = String(
        localized: "Couldn't save notification settings: \(error.localizedDescription)")
      onChange?()
      return false
    }
  }
  func importFeedbackSound(from file: URL, for cue: FeedbackCue) async throws {
    let read = Task.detached(priority: .utility) { try FeedbackSoundStore.readInput(file) }
    let data = try await withTaskCancellationHandler {
      try await read.value
    } onCancel: {
      read.cancel()
    }
    try Task.checkCancellation()
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    let store = FeedbackSoundStore(directory: endpoint.stateDirectory)
    let sound = try store.save(data, name: file.lastPathComponent)
    do { try setFeedbackSound(sound, for: cue) } catch {
      if let id = sound.customID { try? store.remove(id) }
      throw error
    }
  }
  func setFeedbackSound(_ sound: FeedbackSound, for cue: FeedbackCue) throws {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    let old = settings.feedback[keyPath: cue.choice]
    var value = settings
    value.feedback[keyPath: cue.choice] = sound
    try applySettings(value)
    if let id = old.customID,
      ![value.feedback.startChoice, value.feedback.endChoice, value.feedback.extendChoice].contains(
        where: { $0.customID == id })
    {
      do { try FeedbackSoundStore(directory: endpoint.stateDirectory).remove(id) } catch {
        message =
          String(
            localized:
              "The new sound is saved, but the previous imported file couldn't be removed: \(error.localizedDescription)"
          )
      }
    }
    onChange?()
  }
  public func assignShortcut(_ shortcut: AwakeShortcut?, to action: ShortcutAction) throws {
    var configuration = settings.shortcuts
    configuration[action] = shortcut
    if let error = ShortcutBindings.validationError(configuration) {
      throw InputError(error)
    }
    var candidate = settings
    candidate.shortcuts = configuration
    try writeSettings(candidate)
    if let issue = onShortcutAssignment?(configuration) {
      do { try writeSettings(settings) } catch {
        throw InputError(
          String(
            localized: "\(issue) Couldn't restore saved shortcuts: \(error.localizedDescription)"))
      }
      throw InputError(issue)
    }
    settings = candidate
  }
  public func toggleDisplaySleep() {
    guard !engine.holds.isEmpty else {
      message = String(localized: "Start an awake hold first.")
      onChange?()
      return
    }
    let enabled = !engine.desiredState.displayAwake
    mutate { engine in
      for id in engine.holds.map(\.id) { engine.setDisplayAwake(id: id, enabled: enabled) }
    }
  }
  public func armClosedLidTrigger(id: UUID) async throws {
    try requireFreeToArmClosedLid(
      busy: String(
        localized:
          "Finish the current closed-lid permission change before turning it on for a trigger."))
    guard settings.triggersEnabled,
      let rule = triggerRules.first(where: { $0.id == id }), rule.enabled, rule.closedLid,
      rule.pausedUntil.map({ $0 > Date() }) != true
    else {
      throw InputError(String(localized: "Enable this trigger and its closed-lid option first."))
    }
    armingClosedLidTrigger = id
    let revision = triggerLidRevision
    defer {
      armingClosedLidTrigger = nil
      onChange?()
    }
    try await prepareToArmClosedLid(
      notReady: String(
        localized:
          "Closed lid isn't ready. Check the Closed lid page before turning it on for a trigger.")
    ) { try requireCurrentTriggerArm(id: id, rule: rule, revision: revision) }
    armedClosedLidTriggers.insert(id)
    message = nil
    updateTriggerLidStatuses()
    queueAutomaticClosedLid()
    onChange?()
    await automaticLidTask?.value
    guard armedClosedLidTriggers.contains(id) else {
      throw InputError(
        message
          ?? String(
            localized: "Closed lid turned off. Turn it on for this trigger again to continue."))
    }
  }
  /// Turns the agents switch on. It may be on with no agent running.
  public func armClosedLidForAgents() async throws {
    guard !closedLidFollowsAgents else { return }
    try requireFreeToArmClosedLid(
      busy: String(
        localized:
          "Finish the current closed-lid permission change before turning it on for agents."))
    armingClosedLidForAgents = true
    let revision = agentLidRevision
    defer {
      armingClosedLidForAgents = false
      onChange?()
    }
    try await prepareToArmClosedLid(
      notReady: String(
        localized:
          "Closed lid isn't ready. Check the Closed lid page before turning it on for agents.")
    ) {
      guard !Task.isCancelled, revision == agentLidRevision, !stopped, !preparingToQuit,
        !updater.blocksNewWork, !engine.automationPaused
      else { throw CancellationError() }
    }
    closedLidFollowsAgents = true
    message = nil
    queueAutomaticClosedLid()
    onChange?()
    await automaticLidTask?.value
    guard closedLidFollowsAgents else {
      throw InputError(
        message
          ?? String(localized: "Closed lid turned off. Turn it on for agents again to continue."))
    }
  }
  public func disarmClosedLidForAgents() async throws {
    endClosedLidForAgents()
    let committed = commit()
    try await synchronizeClosedLid()
    if !committed {
      throw InputError(message ?? String(localized: "Couldn't save closed-lid state."))
    }
  }
  private func requireFreeToArmClosedLid(busy: String) throws {
    guard allowNewWork(), armingClosedLidTrigger == nil, !armingClosedLidForAgents,
      !closedLidPermission.busy, !closedLid.busy, pendingLidRequest == nil
    else { throw InputError(busy) }
    guard !engine.automationPaused else { throw WakeError.automationPaused }
  }
  /// The permission, the battery warning and a service that's ready, before closed lid is turned on
  /// for something that will use it later. `stillWanted` runs after each wait.
  private func prepareToArmClosedLid(notReady: String, stillWanted: () throws -> Void) async throws
  {
    try await requireClosedLidSetup()
    try stillWanted()
    _ = try await confirmClosedLidBatteryWarning(allowPrompt: true, forLater: true)
    try stillWanted()
    try await closedLid.refresh()
    try stillWanted()
    guard closedLid.state?.ready == true else { throw InputError(notReady) }
    guard commit() else {
      throw InputError(message ?? String(localized: "Couldn't save awake state."))
    }
  }
  private func requireCurrentTriggerArm(id: UUID, rule: TriggerRule, revision: UUID) throws {
    guard !Task.isCancelled, revision == triggerLidRevision, !stopped, !preparingToQuit,
      !updater.blocksNewWork, !engine.automationPaused, settings.triggersEnabled,
      triggerRules.first(where: { $0.id == id }) == rule
    else { throw CancellationError() }
  }
  public func disarmClosedLidTrigger(id: UUID) async throws {
    resetTriggerLidArming(ids: [id])
    if let holdID = triggerEvaluator.activeHoldIDs[id] {
      engine.setClosedLid(id: holdID, enabled: false)
    }
    let committed = commit()
    try await synchronizeClosedLid()
    if !committed {
      throw InputError(message ?? String(localized: "Couldn't save closed-lid state."))
    }
  }
  private func resetTriggerLidArming(ids: Set<UUID>? = nil) {
    if let ids {
      // Before the early return: an edit or disarm also counts while the arming is withheld.
      withheldLidTriggers.subtract(ids)
      if ids.isDisjoint(with: armedClosedLidTriggers)
        && armingClosedLidTrigger.map({ !ids.contains($0) }) != false
      {
        return
      }
      armedClosedLidTriggers.subtract(ids)
    } else {
      withheldLidTriggers.removeAll()
      armedClosedLidTriggers.removeAll()
    }
    triggerLidRevision = UUID()
  }
  /// Turns off everything that was set to turn closed lid on by itself: triggers and agents.
  private func resetClosedLidArming() {
    resetTriggerLidArming()
    endClosedLidForAgents()
  }
  private var closedLidArmedForAnything: Bool {
    !armedClosedLidTriggers.isEmpty || armingClosedLidTrigger != nil || closedLidFollowsAgents
      || armingClosedLidForAgents || !withheldLidTriggers.isEmpty || withheldAgentsSwitch
  }
  /// `resetClosedLidArming` for a preparation that may yet leave Dilated open.
  private func withholdClosedLidArming() {
    let triggers = armedClosedLidTriggers
    // Read before the reset, which clears it. Set if the request already turned the switch off.
    let agents = closedLidFollowsAgents || withheldAgentsSwitch
    resetClosedLidArming()
    withheldLidTriggers = triggers
    withheldAgentsSwitch = agents
  }
  private func forgetWithheldClosedLidArming() {
    withheldLidTriggers.removeAll()
    withheldAgentsSwitch = false
  }
  /// Turns back on what a preparation that isn't going ahead turned off, unless a Stop or a
  /// service failure has had a say since, or sleep isn't confirmed normal.
  private func giveBackClosedLidArming(sleepRestored: Bool) {
    let triggers = withheldLidTriggers
    let agents = withheldAgentsSwitch
    forgetWithheldClosedLidArming()
    guard sleepRestored, !stopped, !engine.automationPaused, closedLid.state?.phase != .failed,
      !triggers.isEmpty || agents
    else { return }
    armedClosedLidTriggers.formUnion(triggers)
    if agents { closedLidFollowsAgents = true }
    updateTriggerLidStatuses()
    onChange?()
  }
  /// Turns the agents switch off and takes closed lid off only the holds it gave it to.
  private func endClosedLidForAgents() {
    closedLidFollowsAgents = false
    withheldAgentsSwitch = false
    agentLidRevision = UUID()
    agentLidGraceStart = nil
    for id in agentLidHoldIDs { engine.setClosedLid(id: id, enabled: false) }
    agentLidHoldIDs.removeAll()
  }
  /// Gives back the agents switch a request turned off before it prepared anything, unless a Stop,
  /// the user or a service failure has had a say since. A preparation now under way gives it back
  /// itself.
  private func restoreAgentsSwitch() {
    guard !preparingToQuit else { return }
    let withheld = withheldAgentsSwitch
    withheldAgentsSwitch = false
    guard withheld, !stopped, !engine.automationPaused, closedLid.state?.phase != .failed else {
      return
    }
    closedLidFollowsAgents = true
    onChange?()
  }
  /// Agent runs that have waited for input, or gone without word from their hooks, too long.
  private var stalledAgentRuns: Set<UUID> {
    let uptime = leavingClock()
    return Set(agents.due(at: uptime, minutes: Self.agentLidQuietMinutes))
      .union(agents.quiet(at: uptime, minutes: Self.agentLidQuietMinutes))
  }
  /// Agent runs that may hold closed lid now.
  private var agentLidRuns: Set<UUID> {
    guard closedLidFollowsAgents else { return [] }
    return agents.activeIDs.subtracting(stalledAgentRuns)
  }
  private func dropClosedLidFromStalledAgents() {
    for id in stalledAgentRuns where agentLidHoldIDs.remove(id) != nil {
      engine.setClosedLid(id: id, enabled: false)
    }
  }
  /// Keeps the lease a while when the last run holding closed lid finishes, so a queued turn can
  /// begin before the Mac sleeps. Who turned that run's closed lid on doesn't matter.
  private func waitForNextAgentTurn() {
    guard closedLidFollowsAgents, !engine.desiredState.closedLid, closedLid.hasLease else { return }
    agentLidGraceStart = leavingClock()
  }
  private func keepTimerPrompt(_ needed: Bool) {
    if needed, agentLidGraceActivity == nil {
      agentLidGraceActivity = ProcessInfo.processInfo.beginActivity(
        options: .userInitiatedAllowingIdleSystemSleep,
        reason: "Turning closed lid off after the last agent run")
    } else if !needed, let activity = agentLidGraceActivity {
      ProcessInfo.processInfo.endActivity(activity)
      agentLidGraceActivity = nil
    }
  }
  /// Whether closed lid is still waiting for another agent turn. A wait that has run out, or that
  /// the clock went back on, is dropped for good.
  private func holdingForNextAgentTurn() -> Bool {
    guard let start = agentLidGraceStart else { return false }
    let elapsed = leavingClock() - start
    if elapsed >= 0 && elapsed < Self.agentLidGraceSeconds { return true }
    agentLidGraceStart = nil
    return false
  }
  /// Closed lid is on, or coming on, for the agents switch alone, with no trigger waiting for it. A
  /// preparation ends that instead of refusing, since nobody turned it on for a particular hold.
  private var closedLidOnlyForAgents: Bool {
    closedLidFollowsAgents && (closedLid.hasLease || closedLid.pendingEnable)
      && pendingLidRequest?.forAgents != false
      && triggerLidCandidates.isEmpty
      && engine.holds.allSatisfy { $0.closedLid != true || agentLidHoldIDs.contains($0.id) }
  }
  private func triggerRuleID(for holdID: UUID) -> UUID? {
    triggerEvaluator.activeHoldIDs.first { $0.value == holdID }?.key
  }
  private var triggerLidCandidates: [UUID] {
    guard !stopped, !preparingToQuit, !updater.blocksNewWork, !engine.automationPaused,
      settings.triggersEnabled
    else { return [] }
    let active = triggerEvaluator.activeHoldIDs
    let pending = Set(engine.holds.filter { $0.closedLid != true }.map(\.id))
    return triggerRules.filter { $0.closedLid && armedClosedLidTriggers.contains($0.id) }
      .compactMap { rule in
        guard let id = active[rule.id], pending.contains(id) else { return nil }
        return id
      }
  }
  private var agentLidCandidates: [UUID] {
    guard !stopped, !preparingToQuit, !updater.blocksNewWork, !engine.automationPaused else {
      return []
    }
    let runs = agentLidRuns
    return engine.holds.filter {
      $0.closedLid != true && runs.contains($0.id) && ($0.expiry.map { $0 > Date() } ?? true)
    }.map(\.id)
  }
  private func queueAutomaticClosedLid() {
    guard automaticLidTask == nil, lidChange == nil, !closedLid.busy, !closedLidPermission.busy,
      !helperMigration.running, pendingLidRequest == nil, !packageRequestWaiting
    else { return }
    let candidates = triggerLidCandidates + agentLidCandidates
    guard !candidates.isEmpty else { return }
    automaticLidTask = Task { [weak self] in
      guard let self else { return }
      defer {
        self.automaticLidTask = nil
        self.updateTriggerLidStatuses()
        self.onChange?()
        self.queueAutomaticClosedLid()
      }
      for id in candidates {
        guard !Task.isCancelled, self.lidChange == nil, !self.closedLid.busy,
          !self.closedLidPermission.busy, !self.helperMigration.running,
          self.pendingLidRequest == nil, !self.packageRequestWaiting
        else { return }
        let forAgents = self.agentLidCandidates.contains(id)
        guard forAgents || self.triggerLidCandidates.contains(id) else { continue }
        do {
          try await self.changeClosedLid(
            id: id, enabled: true, allowPrompt: false, requireAutomation: true,
            forAgents: forAgents, queued: true)
        } catch {
          let stillWanted = forAgents ? self.agentLidCandidates : self.triggerLidCandidates
          if !stillWanted.contains(id) { continue }
          // Something else ended the request. That's not a failure, so it's queued again.
          if error is CancellationError { return }
          if forAgents {
            // Only what the switch turned on goes off. A hold turned on by hand or an armed
            // trigger keeps its own, and a service that failed has already ended everything.
            self.endClosedLidForAgents()
          } else {
            self.resetClosedLidArming()
            self.engine.clearClosedLidRequests()
          }
          self.message =
            forAgents
            ? String(
              localized: "Closed lid turned off for agents: \(error.localizedDescription)")
            : String(
              localized: "Closed lid turned off for triggers: \(error.localizedDescription)")
          self.commit()
          return
        }
      }
    }
  }
  private func updateTriggerLidStatuses() {
    let active = triggerEvaluator.activeHoldIDs
    let holds = Dictionary(uniqueKeysWithValues: engine.holds.map { ($0.id, $0) })
    for rule in triggerRules where rule.closedLid {
      guard let id = active[rule.id], let hold = holds[id]
      else { continue }
      let base = triggerEvaluator.statuses[rule.id] ?? String(localized: "Keeping awake")
      let lid =
        hold.closedLid == true
        ? String(localized: "closed lid on")
        : armedClosedLidTriggers.contains(rule.id)
          ? String(localized: "closed lid waiting")
          : String(localized: "turn on closed lid to use it")
      triggerStatuses[rule.id] = "\(base); \(lid)"
    }
  }
  /// Whether this trigger is one of the things keeping the Mac awake now.
  func isTriggerHolding(_ id: UUID) -> Bool {
    guard let hold = triggerEvaluator.activeHoldIDs[id] else { return false }
    return engine.holds.contains { $0.id == hold }
  }
  public func saveTrigger(_ rule: TriggerRule) throws {
    if let error = rule.validationMessage { throw TriggerConfigurationError(error) }
    var rules = triggerRules
    if let index = rules.firstIndex(where: { $0.id == rule.id }) {
      rules[index] = rule
    } else {
      rules.append(rule)
    }
    guard rules.count <= 100 else {
      throw TriggerConfigurationError(String(localized: "Keep up to 100 triggers."))
    }
    try writeTriggers(rules)
    refreshTriggers()
  }
  /// Applies one field edit to the stored rule, looked up by id at call time, so a change that
  /// landed after the caller rendered (a Focus switch, a pause) isn't overwritten by a stale copy.
  /// Does nothing when the rule was removed.
  public func updateTrigger(id: UUID, _ update: (inout TriggerRule) -> Void) throws {
    guard var rule = triggerRules.first(where: { $0.id == id }) else { return }
    update(&rule)
    try saveTrigger(rule)
  }
  /// Saves a rule from the editor sheet. The editor works on a copy taken when it opened and has no
  /// control for `enabled`, so Focus (or a row toggle) may have changed `enabled` and
  /// `focusControlled` since. Those two come from the stored rule; everything else is the editor's.
  public func saveEditedTrigger(_ rule: TriggerRule) throws {
    var merged = rule
    if let stored = triggerRules.first(where: { $0.id == rule.id }) {
      merged.enabled = stored.enabled
      merged.focusControlled = stored.focusControlled
      merged.pausedUntil = stored.pausedUntil
    }
    try saveTrigger(merged)
  }
  public func resumeTrigger(id: UUID) {
    guard var rule = triggerRules.first(where: { $0.id == id }) else { return }
    rule.enabled = true
    rule.pausedUntil = nil
    do {
      try saveTrigger(rule)
      triggerEvaluator.resume(id: id, engine: &engine)
      refreshTriggers()
    } catch { message = error.localizedDescription }
  }
  /// Pauses every enabled trigger until `date`, in one write.
  public func pauseAllTriggers(until date: Date) {
    var rules = triggerRules
    for index in rules.indices where rules[index].enabled { rules[index].pausedUntil = date }
    guard rules != triggerRules else { return }
    do {
      try writeTriggers(rules)
      refreshTriggers()
    } catch { message = error.localizedDescription }
  }
  /// Resumes the triggers that are currently paused. Triggers that are off stay off.
  public func resumePausedTriggers(now: Date = Date()) {
    for rule in triggerRules where rule.enabled && (rule.pausedUntil.map { $0 > now } ?? false) {
      resumeTrigger(id: rule.id)
    }
  }
  public func removeTrigger(id: UUID) {
    do {
      try writeTriggers(triggerRules.filter { $0.id != id })
      reconcileTriggers(lastTriggerInputs)
      refreshTriggers()
    } catch { message = error.localizedDescription }
  }
  func applyFocusRule(id: UUID?) throws {
    guard allowNewWork() else {
      throw InputError(message ?? String(localized: "Dilated is unavailable."))
    }
    var rules = triggerRules
    for index in rules.indices where rules[index].focusControlled {
      rules[index].enabled = false
      rules[index].focusControlled = false
    }
    let disabled = rules
    let selected = id.flatMap { id in rules.firstIndex { $0.id == id } }
    if let selected {
      rules[selected].enabled = true
      rules[selected].focusControlled = true
    }
    do {
      try writeTriggers(rules)
    } catch {
      triggerRules = disabled
      reconcileTriggers(lastTriggerInputs)
      refreshTriggers()
      throw error
    }
    reconcileTriggers(lastTriggerInputs)
    refreshTriggers()
    if id != nil, selected == nil {
      throw InputError(String(localized: "The Dilated Focus rule no longer exists."))
    }
  }
  func restoreTriggerBackup(confirmed: Bool) throws {
    guard triggerRecovery != nil else {
      throw InputError(String(localized: "Triggers don't need recovery."))
    }
    let restored = try TriggerStore(directory: endpoint.stateDirectory)
      .restoreLastGood(confirmed: confirmed)
    triggerRules = restored.map { rule in
      var rule = rule
      if rule.focusControlled { rule.enabled = false }
      return rule
    }
    triggerRecovery = nil
    if messageOrigin == .triggerLoad { message = nil }
    reconcileTriggers(lastTriggerInputs)
    refreshTriggers()
  }
  private func writeTriggers(_ rules: [TriggerRule]) throws {
    try TriggerStore(directory: endpoint.stateDirectory).save(rules)
    let updated = Dictionary(uniqueKeysWithValues: rules.map { ($0.id, $0) })
    let changed = Set(triggerRules.filter { updated[$0.id] != $0 }.map(\.id))
    resetTriggerLidArming(ids: changed)
    let active = triggerEvaluator.activeHoldIDs
    for id in changed.compactMap({ active[$0] }) {
      engine.setClosedLid(id: id, enabled: false)
    }
    triggerRules = rules
  }
  /// Routes every power update through here so a trigger hold the engine drops for power safety
  /// restarts its rule instead of reading as a user stop.
  @discardableResult private func applyPower(_ power: PowerState) -> Set<UUID> {
    let removed = engine.updatePower(power)
    guard !removed.isEmpty else { return [] }
    for (ruleID, holdID) in triggerEvaluator.activeHoldIDs where removed.contains(holdID) {
      triggerEvaluator.resume(id: ruleID, engine: &engine)
    }
    return removed
  }
  func reconcileTriggers(_ input: TriggerInputs) {
    guard !stopped, !preparingToQuit, !updater.blocksNewWork, settingsRecoveryIssue == nil else {
      return
    }
    var input = input
    input.power = readPower()
    lastTriggerInputs = input
    let before = engine.holds
    applyPower(input.power)
    let rules = triggerRules.map { rule in
      var rule = rule
      rule.enabled = rule.enabled && settings.triggersEnabled
      return rule
    }
    triggerEvaluator.reconcile(rules: rules, inputs: input, engine: &engine)
    triggerStatuses = triggerEvaluator.statuses
    if before != engine.holds {
      logTriggerHoldChanges(from: before, to: engine.holds)
      commit()
    }
    updateTriggerLidStatuses()
  }
  private func logTriggerHoldChanges(from before: [Hold], to after: [Hold]) {
    let old = Set(before.filter { $0.source == .trigger }.map(\.id))
    let new = Set(after.filter { $0.source == .trigger }.map(\.id))
    for id in new.subtracting(old) {
      Self.log.info("trigger hold started \(id.uuidString, privacy: .public)")
    }
    for id in old.subtracting(new) {
      Self.log.info("trigger hold stopped \(id.uuidString, privacy: .public)")
    }
  }
  private func refreshTriggers() {
    guard hasBegun, !stopped, !preparingToQuit, !updater.blocksNewWork else { return }
    let rules = triggerRules.filter(\.enabled)
    guard !rules.isEmpty, settings.triggersEnabled, !engine.automationPaused else {
      triggerMonitor?.stop()
      triggerMonitor = nil
      // Readings from a stopped monitor mustn't decide anything once rules run again.
      lastTriggerInputs = TriggerInputs()
      reconcileTriggers(lastTriggerInputs)
      return
    }
    if triggerMonitor == nil {
      triggerMonitor = TriggerMonitor(readPower: readPower) { [weak self] in self?.refreshTriggers()
      }
    }
    guard let triggerMonitor else { return }
    triggerMonitor.configure(rules: rules)
    reconcileTriggers(triggerMonitor.read())
    let current = Date()
    let boundary = Self.triggerBoundary(for: rules, after: current)
    let deadline = triggerEvaluator.nextEvaluation(now: current)
    triggerMonitor.schedule(at: [boundary, deadline].compactMap { $0 }.min())
  }
  /// The next time a schedule condition or a pause changes what a rule can match.
  static func triggerBoundary(
    for rules: [TriggerRule], after current: Date, calendar: Calendar = .current
  ) -> Date? {
    rules.flatMap { rule -> [Date] in
      var dates = rule.criteria.compactMap { criterion -> Date? in
        if case .schedule(let schedule) = criterion.base {
          return schedule.nextBoundary(after: current, calendar: calendar)
        }
        return nil
      }
      if let pause = rule.pausedUntil, pause > current { dates.append(pause) }
      return dates
    }.min()
  }
  public static func remaining(until date: Date, now: Date = Date()) -> String {
    let seconds = max(0, Int(ceil(date.timeIntervalSince(now))))
    return seconds >= 3600
      ? String(localized: "\(String(seconds / 3600))h \(String((seconds % 3600) / 60))m")
      : seconds >= 60
        ? String(localized: "\(String((seconds + 59) / 60))m")
        : String(localized: "\(String(seconds))s")
  }
}

struct TriggerConfigurationError: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}
