import DilatedCore
import Foundation
import Testing

@testable import DilatedControl

struct ReleaseSignalTests {
  private func runner(_ engine: inout WakeEngine) throws -> UUID {
    let started = ControlRouter.handle(
      ControlRequest(action: .runner, label: "build", duration: 30), engine: &engine)
    return try #require(started.id)
  }

  @Test func renewingAReleasedHoldIsMarkedReleased() throws {
    var engine = WakeEngine()
    let id = try runner(&engine)
    _ = ControlRouter.handle(ControlRequest(action: .release, id: id), engine: &engine)
    let renewed = ControlRouter.handle(
      ControlRequest(action: .renew, id: id, duration: 30), engine: &engine)
    #expect(!renewed.ok)
    #expect(renewed.code == WakeError.holdNotFound.rawValue)
    #expect(renewed.released == true)
  }

  @Test func renewingAnExpiredOrUnknownHoldIsNotMarkedReleased() throws {
    var engine = WakeEngine()
    let id = try runner(&engine)
    let later = Date().addingTimeInterval(600)
    let expired = ControlRouter.handle(
      ControlRequest(action: .renew, id: id, duration: 30), engine: &engine, now: later)
    #expect(!expired.ok)
    #expect(expired.released == nil)
    let unknown = ControlRouter.handle(
      ControlRequest(action: .renew, id: UUID(), duration: 30), engine: &engine)
    #expect(unknown.released == nil)
  }

  @Test func anOlderAppResponseWithoutTheFieldDecodesAsNotReleased() throws {
    let json = #"{"ok":false,"code":"holdNotFound"}"#
    let response = try JSONDecoder().decode(ControlResponse.self, from: Data(json.utf8))
    #expect(response.released == nil)
  }

  private func renew(_ id: UUID, _ engine: inout WakeEngine) -> ControlResponse {
    ControlRouter.handle(
      ControlRequest(action: .renew, id: id, duration: 30), engine: &engine)
  }

  @Test func onlyAHoldSetAsideForTheUsersReturnIsMarkedSetAside() throws {
    var engine = WakeEngine()
    let id = try runner(&engine)
    #expect(renew(id, &engine).setAside == nil)
    engine.suspendForUserSwitch(capture: true)
    let refused = renew(id, &engine)
    #expect(!refused.ok && refused.code == WakeError.automationPaused.rawValue)
    #expect(refused.setAside == true)
    #expect(refused.released == nil && refused.stopped == nil)
    #expect(renew(UUID(), &engine).setAside == nil)
    _ = ControlRouter.handle(ControlRequest(action: .release, id: id), engine: &engine)
    #expect(renew(id, &engine).setAside == nil)
  }

  @Test func aRenewKeepsASetAsideLeaseAliveAndIsStillRefused() throws {
    var engine = WakeEngine()
    let id = try runner(&engine)
    engine.suspendForUserSwitch(capture: true)
    let kept = try #require(engine.userReturnRestoration?.holds.first?.expiry)
    let now = kept.addingTimeInterval(-5)
    let refused = ControlRouter.handle(
      ControlRequest(action: .renew, id: id, duration: 30), engine: &engine, now: now)
    #expect(!refused.ok && refused.code == WakeError.automationPaused.rawValue)
    #expect(refused.message == WakeError.automationPaused.localizedDescription)
    #expect(refused.setAside == true)
    #expect(refused.released == nil && refused.stopped == nil)
    #expect(refused.snapshot?.holds.isEmpty == true)
    #expect(engine.userReturnRestoration?.holds.first?.expiry == now.addingTimeInterval(30))
  }

  @Test func aUserSwitchThatKeepsNothingMarksNothingSetAside() throws {
    var engine = WakeEngine()
    let id = try runner(&engine)
    engine.suspendForUserSwitch(capture: false)
    #expect(renew(id, &engine).setAside == nil)
  }

  @Test func setAsideIsOptionalOnTheWire() throws {
    let old = #"{"ok":false,"code":"automationPaused"}"#
    #expect(
      try JSONDecoder().decode(ControlResponse.self, from: Data(old.utf8)).setAside == nil)
    var response = ControlResponse(ok: false, code: WakeError.automationPaused.rawValue)
    var data = try JSONEncoder().encode(response)
    #expect(!String(decoding: data, as: UTF8.self).contains("setAside"))
    response.setAside = true
    data = try JSONEncoder().encode(response)
    #expect(try JSONDecoder().decode(ControlResponse.self, from: data).setAside == true)
  }
}
