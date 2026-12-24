import AppKit
import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

private final class Calls: @unchecked Sendable {
  private let lock = NSLock()
  private var names: [String] = []
  func add(_ name: String) { lock.withLock { names.append(name) } }
  var all: [String] { lock.withLock { names } }
}

@MainActor private final class Fixture {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let assertions = EventAssertions()
  var clock: TimeInterval = 1000
  var requested: [String] = []
  var refusal: String?
  var saverFailure: (@MainActor () -> Void)?
  var model: AppModel!

  init() {
    _ = NSApplication.shared
    model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: assertions, closedLid: inertClosedLid(),
      closedLidPermission: readyPermissionModel(),
      leavingClock: { [unowned self] in clock },
      requestSleep: { [unowned self] in
        requested.append("sleep")
        if let refusal { throw InputError(refusal) }
      },
      requestLeaving: { [unowned self] action, failed in
        requested.append(action.rawValue)
        saverFailure = failed
        if let refusal { throw InputError(refusal) }
      }, eventRunner: FakeEventRunner())
  }
  func finishGrace() async throws {
    model.tick()
    clock += 5
    model.tick()
    try await eventually { !requested.isEmpty }
  }
  func close() {
    model.shutdown()
    model = nil
    try? FileManager.default.removeItem(at: directory)
  }
}

@MainActor private func choose(_ title: String, in menu: NSMenu) throws {
  let item = try #require(menu.items.first { $0.title == title })
  _ = NSApp.sendAction(try #require(item.action), to: item.target, from: item)
}

@MainActor struct LeavingActionTests {
  @Test(arguments: LeavingAction.offered)
  func theMenuArmsNamesCancelsAndRunsEachActionOnce(action: LeavingAction) async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let model = try #require(fixture.model)
    let menu = AwakeMenu.make(model: model, openSettings: {})
    let submenu = try #require(menu.items.first { $0.title == "When holds finish" }?.submenu)
    #expect(submenu.items.map(\.title) == LeavingAction.offered.map(\.title))
    try choose(action.title, in: submenu)
    #expect(model.engine.leavingAction == action)
    let armed = AwakeMenu.make(model: model, openSettings: {})
    #expect(armed.items.contains { $0.title == action.armedTitle && !$0.isEnabled })
    #expect(!armed.items.contains { $0.title == "When holds finish" })
    try choose(action.cancelTitle, in: armed)
    #expect(model.engine.leavingAction == nil && fixture.requested.isEmpty)
    try model.leaveWhenIdle(action)
    try await fixture.finishGrace()
    fixture.clock += 100
    model.tick()
    #expect(fixture.requested == [action.rawValue])
    #expect(model.engine.leavingAction == nil && model.message == nil)
  }

  @Test(arguments: LeavingAction.offered)
  func aRefusalNamesTheActionWithoutRetrying(action: LeavingAction) async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    fixture.refusal = "No."
    try fixture.model.leaveWhenIdle(action)
    try await fixture.finishGrace()
    #expect(fixture.model.message == "\(action.failure): No.")
    #expect(!fixture.model.engine.leavingPending)
    fixture.clock += 100
    fixture.model.tick()
    #expect(fixture.requested.count == 1)
  }

  @Test func aScreenSaverThatFailsLaterStillSaysSo() async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    var changes = 0
    try fixture.model.leaveWhenIdle(.screenSaver)
    try await fixture.finishGrace()
    fixture.model.onChange = { changes += 1 }
    let failed = try #require(fixture.saverFailure)
    failed()
    #expect(fixture.model.message == "Couldn't start the screen saver when idle.")
    #expect(changes == 1)
    fixture.model.shutdown()
    fixture.model.message = nil
    failed()
    #expect(fixture.model.message == nil)
  }

  @Test func armingReportsWhyItCouldNot() {
    let fixture = Fixture()
    defer { fixture.close() }
    fixture.assertions.failingCall = fixture.assertions.calls + 1
    #expect(throws: InputError.self) { try fixture.model.leaveWhenIdle(.displayOff) }
    #expect(!fixture.model.engine.leavingPending)
  }

  @Test func theControlSocketArmsTheRequestedActionAndReportsIt() async throws {
    let fixture = Fixture()
    defer { fixture.close() }
    let command = try #require(
      CLIInput.parse(["leaving", "--action", "display-off"]).request)
    let response = await fixture.model.control(command)
    #expect(response.ok && response.leavingAction == .displayOff)
    let status = await fixture.model.control(.init(action: .status))
    #expect(status.leavingAction == .displayOff && status.leavingPending == true)
    let cancelled = await fixture.model.control(.init(action: .cancelLeaving))
    #expect(cancelled.leavingAction == .displayOff && cancelled.leavingPending == false)
  }

  @Test func theNativeActionsRunOnlyWhatWasAsked() throws {
    var calls: [String] = []
    var running = false
    var native = NativeLeavingActions()
    native.saverRunning = { running }
    native.startSaver = { failed in
      calls.append("saver")
      failed()
    }
    native.displayOff = { calls.append("display") }
    #if !MAS_CHANNEL
      native.lockScreen = { calls.append("lock") }
    #endif
    var failures = 0
    for action in LeavingAction.offered { try native.perform(action) { failures += 1 } }
    running = true
    try native.perform(.screenSaver) { failures += 1 }
    #if MAS_CHANNEL
      try native.perform(.lock) { failures += 1 }
      #expect(calls == ["display", "saver"])
    #else
      #expect(calls == ["lock", "display", "saver"])
    #endif
    #expect(failures == 1)
  }

  @Test func turningOffTheDisplayReportsAMissingOrRefusingWrangler() throws {
    var released: [io_service_t] = []
    var sets = 0
    var request = DisplayIdleRequest()
    request.release = { released.append($0) }
    request.set = { _ in
      sets += 1
      return KERN_SUCCESS
    }
    request.find = { 0 }
    #expect(throws: InputError.self) { try request.send() }
    #expect(sets == 0 && released.isEmpty)
    request.find = { 7 }
    try request.send()
    #expect(sets == 1 && released == [7])
    request.set = { _ in KERN_FAILURE }
    #expect(throws: InputError.self) { try request.send() }
    #expect(released == [7, 7])
  }

  #if !MAS_CHANNEL
    @Test func lockingReportsAMissingCallOrARefusal() throws {
      try ScreenLockCall.lock({ 0 })
      let refused = #expect(throws: InputError.self) { try ScreenLockCall.lock({ 5 }) }
      #expect(refused?.text == "macOS refused to lock the screen (5).")
      #expect(throws: InputError.self) { try ScreenLockCall.lock(nil) }
    }

    @Test func theLockCallIsLookedUpWithoutBeingMade() {
      #expect(ScreenLockCall.resolve(framework: "/nowhere/login") == nil)
      #expect(ScreenLockCall.resolve(symbol: "SACNoSuchCall") == nil)
      #expect(ScreenLockCall.resolve() != nil)
    }
  #endif

  @Test func theSmokeRunStubsEveryActionAndEvent() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let calls = Calls()
    var clock: TimeInterval = 1000
    let model = UISmokeIsolation.makeModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: EventAssertions(), onSystemCall: { calls.add($0) },
      leavingClock: { clock })
    defer { model.shutdown() }
    for action in LeavingAction.offered {
      let before = calls.all.count
      try model.leaveWhenIdle(action)
      model.tick()
      clock += 5
      model.tick()
      try await eventually { calls.all.count > before }
    }
    #expect(
      calls.all
        == LeavingAction.offered.map {
          $0 == .sleep ? "power.sleepRequest" : "leaving.\($0.rawValue)"
        })
    #expect(model.eventScripts().isEmpty)
    model.openEventScriptsFolder()
    model.runEventAction(EventAction(event: .holdStarted, kind: .script, name: "x"))
    try await eventually { calls.all.contains("events.run") }
    #expect(calls.all.contains("events.folder"))
  }
}
