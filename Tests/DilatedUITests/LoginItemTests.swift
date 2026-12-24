import AppKit
import DilatedCore
import ServiceManagement
import Testing

@testable import DilatedUI

@MainActor struct LoginItemTests {
  @Test func registrationFailureIsVisibleAndApprovalOpensSettings() {
    let service = LoginServiceFixture()
    let login = LoginItem(service: service)
    login.toggle()
    #expect(login.lastError?.contains("Registration denied") == true)
    service.state = .requiresApproval
    login.toggle()
    #expect(service.openedSettings)
    #expect(login.menuState == .mixed)
  }
}

@MainActor private final class LoginServiceFixture: LoginItemService {
  var state = SMAppService.Status.notRegistered
  var status: SMAppService.Status { state }
  var openedSettings = false
  func register() throws {
    throw NSError(
      domain: "Test", code: 1, userInfo: [NSLocalizedDescriptionKey: "Registration denied"])
  }
  func unregister() throws { state = .notRegistered }
  func openSystemSettings() { openedSettings = true }
}

#if !MAS_CHANNEL
  @MainActor struct LoginRecoveryTests {
    @Test func onlyNormalLaunchesGetLoginRecovery() {
      #expect(ApplicationDelegate.makeLoginRecovery(isolated: false, environment: [:]) != nil)
      #expect(ApplicationDelegate.makeLoginRecovery(isolated: true, environment: [:]) == nil)
      #expect(
        ApplicationDelegate.makeLoginRecovery(
          isolated: false, environment: [DilatedStateDirectory.environmentKey: "/tmp/test"]) == nil)
    }

    @Test func agentNotFoundYetIsRegistered() {
      let service = RecoveryService()
      service.status = .notFound
      #expect(LoginRecovery(service: service).registerIfNeeded() == nil)
      #expect(service.registrations == 1)
    }

    @Test func agentStillMissingAfterRegisteringExplainsHowToRecover() throws {
      let service = RecoveryService()
      service.status = .notFound
      service.statusAfterRegistering = .notFound
      let recovery = LoginRecovery(service: service)
      #expect(recovery.registerIfNeeded()?.contains("Open Dilated after a restart") == true)
      try recovery.unregisterIfNeeded()
      #expect(service.registrations == 1)
      #expect(service.removals == 0)
    }

    @Test func registrationIsIndependentAndRespectsApproval() throws {
      let fake = RecoveryService()
      let recovery = LoginRecovery(service: fake)
      #expect(recovery.registerIfNeeded() == nil)
      #expect(recovery.registerIfNeeded() == nil)
      #expect(fake.registrations == 1)
      fake.status = .requiresApproval
      #expect(recovery.registerIfNeeded()?.contains("Login Items") == true)
      #expect(fake.registrations == 1)
      try recovery.unregisterIfNeeded()
      try recovery.unregisterIfNeeded()
      #expect(fake.removals == 1)
    }
    @Test func registrationFailureExplainsTheGap() {
      let fake = LoginServiceFixture()
      #expect(
        LoginRecovery(service: fake).registerIfNeeded()?.contains("Registration denied") == true)
      #expect(!fake.openedSettings)
    }
  }

  @MainActor final class RecoveryService: LoginItemService {
    var status = SMAppService.Status.notRegistered
    var registrations = 0
    var removals = 0
    var removalError: (any Error)?
    var statusAfterRegistering = SMAppService.Status.enabled
    func register() throws {
      registrations += 1
      status = statusAfterRegistering
    }
    func unregister() throws {
      removals += 1
      if let removalError { throw removalError }
      status = .notRegistered
    }
    func openSystemSettings() { Issue.record("Unexpected request to open System Settings") }
  }
#endif
