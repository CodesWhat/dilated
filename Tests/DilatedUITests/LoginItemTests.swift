import AppKit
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

  @MainActor private final class RecoveryService: LoginItemService {
    var status = SMAppService.Status.notRegistered
    var registrations = 0
    var removals = 0
    func register() throws {
      registrations += 1
      status = .enabled
    }
    func unregister() throws {
      removals += 1
      status = .notRegistered
    }
    func openSystemSettings() { Issue.record("Unexpected request to open System Settings") }
  }
#endif
