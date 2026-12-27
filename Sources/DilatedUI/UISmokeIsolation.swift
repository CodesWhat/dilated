import DilatedControl
import DilatedCore
import Foundation
import ServiceManagement

/// The CI UI smoke run's isolation switch. `DILATED_UI_SMOKE=1` counts only together with
/// `DILATED_STATE_DIR`, so a stray variable can't switch off the real app's system checks.
///
/// When it's on, the app is composed from the types below. They have no path to sudo, pmset,
/// osascript, launchd or the update framework, so a later call site can't leak into the real system.
enum UISmokeIsolation {
  static let key = "DILATED_UI_SMOKE"
  /// Also `1`: a Mac where `pmset disablesleep` has never run and no closed-lid permission exists,
  /// with the closed-lid service running. Counts only inside a smoke run.
  static let freshMacKey = "DILATED_UI_SMOKE_FRESH_MAC"

  /// Also `1`: the window opens at its usual size, not the smallest, for the README pictures.
  /// Counts only inside a smoke run.
  static let fullSizeKey = "DILATED_UI_SMOKE_FULL_SIZE"

  /// A percentage, such as `15`: the Mac reads as on battery at that level, so the battery alerts can
  /// be reached. Counts only inside a smoke run.
  static let batteryKey = "DILATED_UI_SMOKE_BATTERY"

  /// Also `1`: sleep reads as disabled and can't be turned back on, so a closed-lid session marker in
  /// the state directory raises the restore and quit alerts. Counts only inside a smoke run.
  static let stuckSleepKey = "DILATED_UI_SMOKE_STUCK_SLEEP"

  static func isActive(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    guard environment[key] == "1", let directory = environment["DILATED_STATE_DIR"],
      !directory.isEmpty
    else { return false }
    return true
  }

  static func isFreshMac(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    isActive(environment: environment) && environment[freshMacKey] == "1"
  }

  static func isFullSize(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    isActive(environment: environment) && environment[fullSizeKey] == "1"
  }

  static func isStuckSleep(
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Bool {
    isActive(environment: environment) && environment[stuckSleepKey] == "1"
  }

  /// The smoke run's power reading: the battery level `batteryKey` names, or else `system`.
  static func power(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    system: @escaping () -> PowerState = SystemPower.read
  ) -> () -> PowerState {
    guard isActive(environment: environment),
      let percent = environment[batteryKey].flatMap(Int.init), (0...100).contains(percent)
    else { return system }
    return { PowerState(onBattery: true, batteryPercent: percent) }
  }

  /// Builds the model for a smoke run. `onSystemCall` hears every call that reaches an isolated
  /// stand-in, which lets a test prove how little of it a launch touches.
  @MainActor static func makeModel(
    endpoint: SocketEndpoint = .current,
    power: @escaping () -> PowerState = UISmokeIsolation.power(),
    assertions: any AssertionControlling = NativeAssertions(),
    onSystemCall: @escaping @Sendable (String) -> Void = { _ in },
    closedLidEnvironment: (@Sendable () -> ClosedLidEnvironment)? = nil,
    leavingClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    freshMac: Bool = isFreshMac(),
    stuckSleep: Bool = isStuckSleep()
  ) -> AppModel {
    let lidPower: any ClosedLidPowerControlling =
      stuckSleep
      ? stuckSleepPower(onCall: onSystemCall)
      : freshMac
        ? freshMacPower(stateDirectory: endpoint.stateDirectory, onCall: onSystemCall)
        : IsolatedClosedLidPower(onCall: onSystemCall)
    let permission = ClosedLidPermissionModel(
      permission: ClosedLidPermission(
        seams: .init(
          stat: { _ in
            onSystemCall("permission.stat")
            return nil
          },
          readFile: { _ in
            onSystemCall("permission.read")
            return nil
          },
          probe: {
            onSystemCall("permission.probe")
            return false
          },
          isAdmin: { true }),
        runner: IsolatedAdminRunner(onCall: onSystemCall)))
    let migration = HelperMigration(
      service: IsolatedHelperRegistration(), stateDirectory: endpoint.stateDirectory,
      jobState: { .absent },
      readPower: { ClosedLidReadback(effectiveDisabled: false, storedDisabled: false) },
      revertSleep: { true })
    return AppModel(
      endpoint: endpoint, power: power, assertions: assertions,
      closedLid: ClosedLidController.configured(
        stateDirectory: endpoint.stateDirectory, power: lidPower,
        launchWatchdog: { _ in onSystemCall("watchdog.launch") },
        environment: closedLidEnvironment),
      helperMigration: migration, closedLidPermission: permission,
      updater: AppUpdater(driver: nil, activity: { .starting }),
      leavingClock: leavingClock,
      requestSleep: { onSystemCall("power.sleepRequest") },
      requestLeaving: { action, _ in onSystemCall("leaving.\(action.rawValue)") },
      eventRunner: IsolatedEventActionRunner(onCall: onSystemCall),
      isolatedForUISmoke: true, startsClosedLidService: freshMac || stuckSleep)
  }

  /// The real driver over a reading that always says sleep is disabled, with the refusing runner.
  private static func stuckSleepPower(
    onCall: @escaping @Sendable (String) -> Void
  ) -> any ClosedLidPowerControlling {
    SerialPowerDriver(
      runner: IsolatedPowerRunner(onCall: onCall),
      readback: { ClosedLidReadback(effectiveDisabled: true, storedDisabled: true) })
  }

  /// The real driver and stored-value reading over a preferences domain nobody has written, with a
  /// runner that refuses like a missing sudo rule. Nothing here reaches pmset or sudo.
  private static func freshMacPower(
    stateDirectory: URL, onCall: @escaping @Sendable (String) -> Void
  ) -> any ClosedLidPowerControlling {
    let domain = stateDirectory.appendingPathComponent("fresh-mac-power").path
    return SerialPowerDriver(
      runner: IsolatedPowerRunner(onCall: onCall),
      readback: {
        ClosedLidReadback(
          effectiveDisabled: false,
          storedDisabled: NativeClosedLidPower.storedSleepDisabled(
            domain: domain as CFString, user: kCFPreferencesCurrentUser,
            host: kCFPreferencesAnyHost))
      })
  }
}

/// Reports sleep as normal and refuses to change it. Nothing here spawns a process.
struct IsolatedClosedLidPower: ClosedLidPowerControlling {
  let onCall: @Sendable (String) -> Void
  private static let normal = ClosedLidReadback(effectiveDisabled: false, storedDisabled: false)

  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    onCall("power.set")
    if disabled { throw ClosedLidPowerError.permissionUnavailable }
    return Self.normal
  }
  func readback() async -> ClosedLidReadback {
    onCall("power.readback")
    return Self.normal
  }
  func sleep() async throws {
    onCall("power.sleep")
    throw ClosedLidPowerError.permissionUnavailable
  }
}

struct IsolatedAdminRunner: PrivilegedScriptRunning {
  let onCall: @Sendable (String) -> Void
  func run(script: String) async -> PrivilegedScriptOutcome {
    onCall("admin.run")
    return .failed(String(localized: "Closed-lid setup is off in the UI smoke run."))
  }
}

/// Refuses to run `pmset`, like the other stand-ins.
struct IsolatedPowerRunner: PowerCommandRunning {
  let onCall: @Sendable (String) -> Void
  func run(_ command: PowerCommand) async throws {
    onCall("restore.run")
    throw ClosedLidPowerError.permissionUnavailable
  }
}

/// Runs no Shortcut or script and never touches the scripts folder.
struct IsolatedEventActionRunner: EventActionRunner {
  let onCall: @Sendable (String) -> Void
  func scripts() -> [String] { [] }
  func openScriptsFolder() throws { onCall("events.folder") }
  func run(_ action: EventAction, arguments: [String]) async throws { onCall("events.run") }
}

@MainActor final class IsolatedHelperRegistration: HelperUnregistering {
  var status: SMAppService.Status { .notRegistered }
  func unregister() async throws {}
}
