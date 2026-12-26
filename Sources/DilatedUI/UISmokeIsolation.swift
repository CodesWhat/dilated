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

  /// Builds the model for a smoke run. `onSystemCall` hears every call that reaches an isolated
  /// stand-in, which lets a test prove how little of it a launch touches.
  @MainActor static func makeModel(
    endpoint: SocketEndpoint = .current,
    power: @escaping () -> PowerState = SystemPower.read,
    assertions: any AssertionControlling = NativeAssertions(),
    onSystemCall: @escaping @Sendable (String) -> Void = { _ in },
    closedLidEnvironment: (@Sendable () -> ClosedLidEnvironment)? = nil,
    leavingClock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    freshMac: Bool = isFreshMac()
  ) -> AppModel {
    let lidPower: any ClosedLidPowerControlling =
      freshMac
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
        runner: IsolatedAdminRunner(onCall: onSystemCall)),
      scriptPermission: ClosedLidScriptPermission(launcher: IsolatedScriptLauncher()),
      masRestoreRunner: IsolatedPowerRunner(onCall: onSystemCall))
    #if MAS_CHANNEL
      let migration: HelperMigrationInjection? = nil
    #else
      let migration: HelperMigrationInjection? = HelperMigration(
        service: IsolatedHelperRegistration(), stateDirectory: endpoint.stateDirectory,
        jobState: { .absent },
        readPower: { ClosedLidReadback(effectiveDisabled: false, storedDisabled: false) },
        revertSleep: { true })
    #endif
    return AppModel(
      endpoint: endpoint, power: power, assertions: assertions,
      closedLid: ClosedLidController.configured(
        stateDirectory: endpoint.stateDirectory, power: lidPower,
        launchWatchdog: { _ in onSystemCall("watchdog.launch") },
        scriptBeat: { onSystemCall("script.beat") }, environment: closedLidEnvironment),
      helperMigration: migration, closedLidPermission: permission,
      updater: AppUpdater(driver: nil, activity: { .starting }),
      leavingClock: leavingClock,
      requestSleep: { onSystemCall("power.sleepRequest") },
      requestLeaving: { action, _ in onSystemCall("leaving.\(action.rawValue)") },
      eventRunner: IsolatedEventActionRunner(onCall: onSystemCall),
      isolatedForUISmoke: true, startsClosedLidService: freshMac)
  }

  /// The real driver and stored-value reading over a preferences domain nobody has written, with a
  /// runner that refuses like a missing sudo rule or script. Nothing here reaches pmset or sudo.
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

/// Stands in for the Mac App Store build's script runner, which restore-normal-sleep would
/// otherwise reach. Refuses, like the other stand-ins.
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

struct IsolatedScriptLauncher: UserScriptLaunching {
  func run(arguments: [String]) async -> UserScriptRun { .missing }
}

#if !MAS_CHANNEL
  @MainActor final class IsolatedHelperRegistration: HelperUnregistering {
    var status: SMAppService.Status { .notRegistered }
    func unregister() async throws {}
  }
#endif
