import Foundation

public enum HelperIdentity {
  public static let appID = "com.codeswhat.dilated"
  public static let serviceID = "com.codeswhat.dilated.helper"
  public static let plistName = serviceID + ".plist"
  public static let protocolVersion = 1
}

public enum HelperAction: String, Codable, Sendable {
  case status, enable, heartbeat, disable, sleep
}
public enum HelperPhase: String, Codable, Sendable {
  case starting, off, enabling, on, disabling, sleeping, failed
}
public struct HelperRequest: Codable, Sendable {
  public var action: HelperAction
  public var leaseID: UUID?
  public var policy: ClosedLidPolicy?
  public var protocolVersion: Int

  public init(
    action: HelperAction, leaseID: UUID? = nil, policy: ClosedLidPolicy? = nil,
    protocolVersion: Int = HelperIdentity.protocolVersion
  ) {
    self.action = action
    self.leaseID = leaseID
    self.policy = policy
    self.protocolVersion = protocolVersion
  }
}
public struct HelperState: Codable, Equatable, Sendable {
  public var protocolVersion: Int
  public var buildIdentity: String
  public var generation: UUID
  public var ready: Bool
  public var phase: HelperPhase
  public var enabled: Bool
  public var leaseID: UUID?
  public var leaseRemainingSeconds: TimeInterval?
  public var readback: ClosedLidReadback
  public var environment: ClosedLidEnvironment
  public var stopReason: ClosedLidStopReason?
  public var message: String?
  /// Sleep is disabled by something other than Dilated, which left it alone. Not an unresolved
  /// restoration of ours.
  public var foreignSleepDisabled = false
  /// False when there's no session or marker of ours, so a reading that isn't normal isn't
  /// Dilated's to restore. Optional so a state written without it still decodes.
  public var sleepOwned: Bool?
  public var ownsSleep: Bool { sleepOwned ?? true }
  /// Rises with every state the service builds, so a receiver can drop one older than what it
  /// already applied, whichever path (reply or push) it came by.
  public var sequence: UInt64 = 0
}
public struct HelperReply: Codable, Sendable {
  public var ok: Bool
  public var code: String?
  public var message: String?
  public var state: HelperState?

  public init(ok: Bool, code: String? = nil, message: String? = nil, state: HelperState? = nil) {
    self.ok = ok
    self.code = code
    self.message = message
    self.state = state
  }
}
