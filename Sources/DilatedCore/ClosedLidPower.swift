import Darwin
import Foundation
import IOKit.ps
import IOKit.pwr_mgt

public struct ClosedLidReadback: Codable, Equatable, Sendable {
  public var effectiveDisabled: Bool?
  public var storedDisabled: Bool?
  public var confirmedEnabled: Bool { effectiveDisabled == true && storedDisabled == true }
  public var confirmedDisabled: Bool { effectiveDisabled == false && storedDisabled == false }

  public init(effectiveDisabled: Bool? = nil, storedDisabled: Bool? = nil) {
    self.effectiveDisabled = effectiveDisabled
    self.storedDisabled = storedDisabled
  }
}
public enum PowerCommand: Equatable, Sendable {
  case setSleepDisabled(Bool)
  case sleep
}
public protocol PowerCommandRunning: Sendable {
  func run(_ command: PowerCommand) async throws
}
public protocol ClosedLidPowerControlling: Sendable {
  func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback
  func readback() async -> ClosedLidReadback
  func sleep() async throws
  /// True when sleep is disabled by something this process didn't start, so the last
  /// `setSleepDisabled(false)` left it alone. Drivers with no ownership record never say so.
  func foreignSleepDisabled() async -> Bool
  /// True when sleep is Dilated's to restore: it has a session, or a marker of one. Drivers with no
  /// ownership record can't tell, so they say yes.
  func ownsSleep() async -> Bool
}
extension ClosedLidPowerControlling {
  public func foreignSleepDisabled() async -> Bool { false }
  public func ownsSleep() async -> Bool { true }
}
public enum ClosedLidPowerError: Error, Sendable, LocalizedError {
  case requiresRoot, commandTimedOut, permissionUnavailable
  case commandFailed(Int32)
  case readbackMismatch,
    invalidDeadline, childDidNotExit
  case sleepFailed(Int32)

  public var errorDescription: String? {
    switch self {
    case .requiresRoot: String(localized: "Closed-lid permission is required for this operation.")
    case .permissionUnavailable:
      String(localized: "Closed-lid permission isn't available. Set it up again to continue.")
    case .commandTimedOut: String(localized: "The power-setting operation timed out.")
    case .commandFailed(let status):
      String(localized: "The power-setting operation failed (\(String(status))).")
    case .readbackMismatch: String(localized: "macOS didn't confirm the requested power setting.")
    case .invalidDeadline: String(localized: "The power operation has an invalid deadline.")
    case .childDidNotExit:
      String(localized: "The power-setting process didn't exit after termination.")
    case .sleepFailed(let status):
      String(localized: "macOS couldn't start sleep (\(String(status))).")
    }
  }
}

public actor SerialPowerDriver: ClosedLidPowerControlling {
  private let runner: any PowerCommandRunning
  private let read: @Sendable () async -> ClosedLidReadback
  private let now: @Sendable () -> ContinuousClock.Instant
  private let pause: @Sendable (Duration) async throws -> Void
  private var tail: Task<ClosedLidReadback, any Error>?

  public init(
    runner: any PowerCommandRunning = NativePowerRunner(),
    readback: @escaping @Sendable () async -> ClosedLidReadback = {
      NativeClosedLidPower.readback()
    }
  ) {
    self.runner = runner
    self.read = readback
    self.now = { ContinuousClock.now }
    self.pause = { try await Task.sleep(for: $0) }
  }
  /// Lets tests move the readback deadline without real waits.
  init(
    runner: any PowerCommandRunning, readback: @escaping @Sendable () async -> ClosedLidReadback,
    now: @escaping @Sendable () -> ContinuousClock.Instant,
    pause: @escaping @Sendable (Duration) async throws -> Void
  ) {
    self.runner = runner
    self.read = readback
    self.now = now
    self.pause = pause
  }
  public func setSleepDisabled(_ disabled: Bool) async throws -> ClosedLidReadback {
    try await enqueue(.setSleepDisabled(disabled)).value
  }
  public func sleep() async throws { _ = try await enqueue(.sleep).value }
  public func readback() async -> ClosedLidReadback { await read() }

  func enqueue(_ command: PowerCommand) -> Task<ClosedLidReadback, any Error> {
    let previous = tail
    let runner = self.runner
    let read = self.read
    let now = self.now
    let pause = self.pause
    let operation = Task<ClosedLidReadback, any Error> {
      _ = await previous?.result
      try await runner.run(command)
      let deadline = now().advanced(by: .seconds(1))
      while true {
        // Taken before the read, so a late resume still gets one read that started past the deadline.
        let lastRead = now() >= deadline
        let state = await read()
        let expected: Bool
        switch command {
        case .setSleepDisabled(let disabled):
          expected = disabled ? state.confirmedEnabled : state.confirmedDisabled
        case .sleep: expected = state.confirmedDisabled
        }
        if expected { return state }
        if lastRead { throw ClosedLidPowerError.readbackMismatch }
        try await pause(.milliseconds(50))
      }
    }
    tail = operation
    return operation
  }
}

public struct NativePowerRunner: PowerCommandRunning {
  public init() {}
  public func run(_ command: PowerCommand) async throws {
    guard geteuid() == 0 else { throw ClosedLidPowerError.requiresRoot }
    switch command {
    case .setSleepDisabled(let disabled):
      let result = try await BoundedProcess.run(
        executable: URL(fileURLWithPath: "/usr/bin/pmset"),
        arguments: ["-a", "disablesleep", disabled ? "1" : "0"], timeout: 3)
      if result.timedOut { throw ClosedLidPowerError.commandTimedOut }
      guard result.status == 0 else { throw ClosedLidPowerError.commandFailed(result.status) }
    case .sleep:
      try Self.requestSystemSleep()
    }
  }

  public static func requestSystemSleep() throws {
    let connection = IOPMFindPowerManagement(mach_port_t(MACH_PORT_NULL))
    guard connection != 0 else { throw ClosedLidPowerError.sleepFailed(kIOReturnNotFound) }
    defer { IOServiceClose(connection) }
    let status = IOPMSleepSystem(connection)
    guard status == kIOReturnSuccess else { throw ClosedLidPowerError.sleepFailed(status) }
  }
}

/// Runs `pmset` through a narrow sudoers rule instead of a root helper. Readback stays on the
/// non-root IORegistry and preferences path in `NativeClosedLidPower`.
public struct SudoPowerRunner: PowerCommandRunning {
  static let sudoPath = "/usr/bin/sudo"
  static let pmsetPath = "/usr/bin/pmset"
  private let sudo: URL

  public init() { sudo = URL(fileURLWithPath: Self.sudoPath) }
  init(sudo: URL) { self.sudo = sudo }

  static func arguments(disabled: Bool) -> [String] {
    ["-n", pmsetPath, "-a", "disablesleep", disabled ? "1" : "0"]
  }

  static func lacksPermission(status: Int32, detail: String) -> Bool {
    guard status == 1 else { return false }
    return ["a password is required", "not allowed", "may not run sudo"].contains {
      detail.contains($0)
    }
  }

  public func run(_ command: PowerCommand) async throws {
    switch command {
    case .setSleepDisabled(let disabled):
      let errors = Pipe()
      defer {
        try? errors.fileHandleForReading.close()
        try? errors.fileHandleForWriting.close()
      }
      let result = try await BoundedProcess.run(
        executable: sudo, arguments: Self.arguments(disabled: disabled), timeout: 3,
        standardError: errors.fileHandleForWriting, environment: [:])
      try errors.fileHandleForWriting.close()
      if result.timedOut { throw ClosedLidPowerError.commandTimedOut }
      guard result.status == 0 else {
        let detail = String(
          decoding: try errors.fileHandleForReading.read(upToCount: 8192) ?? Data(),
          as: UTF8.self)
        throw Self.lacksPermission(status: result.status, detail: detail)
          ? ClosedLidPowerError.permissionUnavailable
          : ClosedLidPowerError.commandFailed(result.status)
      }
    case .sleep:
      try NativePowerRunner.requestSystemSleep()
    }
  }
}

public enum NativeClosedLidPower {
  public static func readback() -> ClosedLidReadback {
    ClosedLidReadback(
      effectiveDisabled: rootProperty("SleepDisabled"),
      storedDisabled: storedSleepDisabled(domain: "com.apple.PowerManagement" as CFString))
  }

  /// The stored setting. macOS has none until `pmset disablesleep` is first used, and that reads as
  /// false, as powerd treats it. nil means the preferences couldn't be read or hold another type.
  package static func storedSleepDisabled(
    domain: CFString, user: CFString = kCFPreferencesAnyUser,
    host: CFString = kCFPreferencesCurrentHost
  ) -> Bool? {
    let synchronized = CFPreferencesSynchronize(domain, user, host)
    if let value = CFPreferencesCopyValue("SystemPowerSettings" as CFString, domain, user, host) {
      guard let settings = value as? [String: Any] else { return nil }
      // A missing key is absent whatever synchronize said: the dictionary it would be in was read.
      guard let stored = settings["SleepDisabled"] else { return false }
      guard synchronized, let number = stored as? NSNumber,
        CFGetTypeID(number) == CFBooleanGetTypeID()
      else { return nil }
      return number.boolValue
    }
    if let keys = CFPreferencesCopyKeyList(domain, user, host) as? [String], !keys.isEmpty {
      return false
    }
    // CFPreferences returns the same nothing, and synchronize still succeeds, for a domain nobody
    // wrote and for one it can't read. Only the file behind it tells them apart.
    return holdsNoPowerSettings(preferencesFile(domain: domain as String)) ? false : nil
  }

  /// Where an any-user domain is stored. A domain given as a path is its own file.
  private static func preferencesFile(domain: String) -> String {
    (domain.hasPrefix("/") ? domain : "/Library/Preferences/" + domain) + ".plist"
  }

  /// True when the file doesn't exist, or reads as a dictionary with no power settings.
  private static func holdsNoPowerSettings(_ path: String) -> Bool {
    var info = stat()
    if stat(path, &info) != 0 { return errno == ENOENT }
    guard let data = FileManager.default.contents(atPath: path),
      let root = try? PropertyListSerialization.propertyList(from: data, format: nil)
        as? [String: Any]
    else { return false }
    return root["SystemPowerSettings"] == nil
  }

  public static func environment() -> ClosedLidEnvironment {
    var environment = ClosedLidEnvironment()
    if let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
      let source = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String?
    {
      switch source {
      case kIOPSACPowerValue: environment.powerSource = .ac
      case kIOPSBatteryPowerValue: environment.powerSource = .battery
      default: environment.powerSource = .unknown
      }
    }
    environment.batteryPercent = SystemPower.read().batteryPercent
    environment.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    environment.thermal = thermal(ProcessInfo.processInfo.thermalState)
    environment.lidClosed = lidClosed()
    return environment
  }

  static func thermal(_ state: ProcessInfo.ThermalState) -> ClosedLidThermal {
    switch state {
    case .nominal: .nominal
    case .fair: .fair
    case .serious: .serious
    case .critical: .critical
    @unknown default: .unknown
    }
  }

  public static func lidClosed() -> Bool? { rootProperty("AppleClamshellState") }

  private static func rootProperty(_ key: String) -> Bool? {
    let service = IOServiceGetMatchingService(
      kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard service != 0 else { return nil }
    defer { IOObjectRelease(service) }
    return IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
      .takeRetainedValue() as? Bool
  }
}
