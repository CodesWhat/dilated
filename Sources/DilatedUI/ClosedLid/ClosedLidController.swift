import DilatedCore
import Foundation
import Observation

@MainActor @Observable public final class ClosedLidController {
  public private(set) var state: HelperState?
  public private(set) var lastError: String?
  public private(set) var pendingEnable = false
  public private(set) var busy = false
  @ObservationIgnored public var onEnded: ((String) -> Void)?
  @ObservationIgnored public var onChange: (() -> Void)?
  @ObservationIgnored private let transport: any HelperTransporting
  @ObservationIgnored private let expectedBuild: () throws -> String
  @ObservationIgnored private var leaseID: UUID?
  @ObservationIgnored private var leaseGeneration: UUID?
  @ObservationIgnored private var monitoring: Task<Void, Never>?
  @ObservationIgnored private var operation = UUID()
  @ObservationIgnored private var operationFailure: (any Error)?
  @ObservationIgnored private var appliedSequence: UInt64 = 0
  var localTransport: LocalClosedLidTransport? { transport as? LocalClosedLidTransport }
  public var active: Bool { leaseID != nil && state?.enabled == true }
  public var hasLease: Bool { leaseID != nil }
  /// Sleep isn't confirmed normal and it's ours to restore. Sleep another app disabled, or a reading
  /// with no session or marker of ours behind it, doesn't count.
  public var restorationPending: Bool {
    state.map { $0.ownsSleep && !$0.readback.confirmedDisabled && !$0.foreignSleepDisabled } == true
  }

  /// Starts the in-process service at launch so a dead session's sleep-disable is reverted
  /// without waiting for the first closed-lid request.
  public func startService() { localTransport?.startTicking() }

  public init(
    transport: any HelperTransporting,
    expectedBuild: @escaping () throws -> String = { LocalClosedLidTransport.buildIdentity }
  ) {
    self.transport = transport
    self.expectedBuild = expectedBuild
    transport.onDisconnect = { [weak self] in self?.lostConnection() }
    (transport as? LocalClosedLidTransport)?.onSnapshot = { [weak self] value in
      self?.observeSnapshot(value) ?? false
    }
  }

  public func refresh() async throws {
    do {
      _ = try await send(.init(action: .status))
      lastError = nil
    } catch {
      if error is CancellationError { throw error }
      failed(error)
      throw error
    }
  }

  public func enable(policy: ClosedLidPolicy) async throws {
    guard !busy, leaseID == nil else {
      throw HelperClientError.rejected(
        String(localized: "Closed-lid is already active or changing."))
    }
    busy = true
    pendingEnable = true
    let current = UUID()
    operation = current
    operationFailure = nil
    defer {
      if operation == current {
        busy = false
        pendingEnable = false
        onChange?()
      }
    }
    do {
      let before = try await send(.init(action: .status))
      guard before.ready, before.phase == .off else {
        throw HelperClientError.rejected(
          before.message ?? String(localized: "The helper isn't ready to enable."))
      }
      let enabled = try await send(.init(action: .enable, policy: policy))
      guard enabled.enabled, let id = enabled.leaseID else { throw HelperClientError.invalidReply }
      leaseID = id
      leaseGeneration = enabled.generation
      lastError = nil
      startMonitoring()
    } catch {
      guard operation == current else {
        guard let operationFailure else { throw CancellationError() }
        throw error is CancellationError ? operationFailure : error
      }
      failed(error)
      throw error
    }
  }

  public func disable() async throws { try await end(sleep: false) }
  public func sleepNow() async throws { try await end(sleep: true) }

  public func heartbeat() async throws {
    guard let leaseID else {
      throw HelperClientError.rejected(String(localized: "Enable closed-lid again to continue."))
    }
    do {
      _ = try await send(.init(action: .heartbeat, leaseID: leaseID))
    } catch {
      if error is CancellationError { throw error }
      failed(error)
      throw error
    }
  }

  public func invalidate() {
    operation = UUID()
    operationFailure = nil
    busy = false
    pendingEnable = false
    monitoring?.cancel()
    monitoring = nil
    leaseID = nil
    leaseGeneration = nil
    transport.invalidate()
  }

  private func end(sleep: Bool) async throws {
    let current = UUID()
    operation = current
    operationFailure = nil
    let id = leaseID
    leaseID = nil
    leaseGeneration = nil
    pendingEnable = false
    monitoring?.cancel()
    monitoring = nil
    busy = true
    defer {
      if operation == current {
        busy = false
        onChange?()
      }
    }
    do {
      let result = try await send(
        .init(action: sleep ? .sleep : .disable, leaseID: id), checkBuild: false)
      // With no lease of ours, sleep another app disabled is acknowledged, not a failed restore.
      let leftForeign =
        !sleep && id == nil && result.foreignSleepDisabled && result.leaseID == nil
        && result.phase == .off
      // Nothing of ours is left to restore, whatever the reading says. Sleeping still needs a
      // confirmed one.
      let nothingOwned =
        !sleep && !result.ownsSleep && result.leaseID == nil && result.phase == .off
      guard
        leftForeign || nothingOwned
          || (result.readback.confirmedDisabled && result.leaseID == nil && result.phase == .off)
      else {
        throw HelperClientError.rejected(
          result.message ?? String(localized: "macOS hasn't confirmed closed-lid is off."))
      }
      lastError = nil
    } catch {
      guard operation == current else {
        guard let operationFailure else { throw CancellationError() }
        throw error is CancellationError ? operationFailure : error
      }
      failed(error)
      throw error
    }
  }

  private func send(_ request: HelperRequest, checkBuild: Bool = true) async throws -> HelperState {
    let current = operation
    let reply = try await transport.send(request)
    guard operation == current else { throw CancellationError() }
    guard let value = reply.state, value.protocolVersion == HelperIdentity.protocolVersion else {
      throw HelperClientError.invalidReply
    }
    if observe(value) { localTransport?.acknowledge(value) }
    guard reply.ok else {
      let text =
        reply.message ?? value.message ?? String(localized: "The helper refused the request.")
      throw reply.code == "busy" ? HelperClientError.busy(text) : HelperClientError.rejected(text)
    }
    if checkBuild, try value.buildIdentity != expectedBuild() {
      throw HelperClientError.helperUpdate
    }
    return value
  }

  /// A state the service pushed while recovering. Applied only when nothing here is in flight, so
  /// a late push can't end a lease or overwrite an answer the controller is waiting on.
  private func observeSnapshot(_ value: HelperState) -> Bool {
    guard leaseID == nil, !busy, value.protocolVersion == HelperIdentity.protocolVersion,
      value.sequence > appliedSequence
    else { return false }
    state = value
    appliedSequence = value.sequence
    onChange?()
    return true
  }

  /// Returns whether the state was applied.
  private func observe(_ value: HelperState) -> Bool {
    // A reply the service built before a state already applied is dropped whole: it neither rolls
    // the state back nor reconciles the lease, so a stale no-lease answer can't end a newer one.
    // Sequence zero is the compatibility case and is always processed.
    if value.sequence != 0 {
      guard value.sequence >= appliedSequence else { return false }
      state = value
      appliedSequence = value.sequence
    } else {
      state = value
    }
    if let leaseID, value.leaseID != leaseID || value.generation != leaseGeneration {
      self.leaseID = nil
      leaseGeneration = nil
      monitoring?.cancel()
      monitoring = nil
      onEnded?(
        value.stopReason?.localizedDescription
          ?? String(localized: "Closed-lid ended. Enable it again to continue."))
    }
    onChange?()
    return true
  }

  private func failed(_ error: any Error) {
    lastError = error.localizedDescription
    let hadLease = leaseID != nil
    invalidate()
    operationFailure = error
    if hadLease { onEnded?(error.localizedDescription) }
    onChange?()
  }

  private func lostConnection() { failed(HelperClientError.disconnected) }

  private func startMonitoring() {
    monitoring?.cancel()
    monitoring = Task { [weak self] in
      var checks = 0
      while !Task.isCancelled {
        do { try await Task.sleep(for: .seconds(5)) } catch { break }
        guard let self, self.leaseID != nil else { break }
        do {
          checks += 1
          if checks % 4 == 0 { try await self.heartbeat() } else { try await self.refresh() }
        } catch { break }
      }
    }
  }
}
