import AppKit
import DilatedControl
import DilatedCore
import Foundation
import Testing

@testable import DilatedUI

/// Runs the command the way Cocoa does. Each test hands it a private service, never `.shared`.
@MainActor struct DilatedScriptCommandTests {
  @Test func startAndStopChangeTheModelAndReplyWithNothing() async throws {
    let rig = Rig()
    defer { rig.close() }

    #expect(try await rig.run(.start).value == nil)
    let hold = try #require(rig.model.engine.holds.first)
    #expect(rig.model.engine.holds.count == 1)
    #expect(hold.source == .appleScript)
    #expect(abs(try #require(hold.expiry).timeIntervalSince(hold.createdAt) - 900) < 0.01)

    #expect(try await rig.run(.stop).value == nil)
    #expect(rig.model.engine.holds.isEmpty)
    #expect(rig.model.engine.automationPaused)
  }

  @Test func holdQueriesReplyWithBooleansAndIntegers() async throws {
    let rig = Rig()
    defer { rig.close() }

    #expect(try await rig.boolean(.isActive) == false)
    #expect(try await rig.integer(.remaining) == -3)
    #expect(try await rig.boolean(.isTrigger) == false)

    _ = try await rig.run(.start, options: "{duration:2, interval:hours}")
    #expect(try await rig.boolean(.isActive) == true)
    // A busy Mac can take seconds to answer, so check against the model's clock around the query.
    let expiry = try #require(rig.model.engine.holds.first?.expiry)
    let most = expiry.timeIntervalSince(rig.model.now).rounded(.up)
    let remaining = Double(try await rig.integer(.remaining))
    let least = expiry.timeIntervalSince(rig.model.now).rounded(.up)
    #expect(remaining >= least && remaining <= most)
    #expect(try await rig.boolean(.isTrigger) == false)

    _ = try await rig.run(.start, options: "{duration:0, interval:0}")
    #expect(try await rig.integer(.remaining) == 0)
  }

  @Test func aTriggerHoldIsReportedAsOne() async throws {
    let rig = Rig()
    defer { rig.close() }
    try rig.model.saveTrigger(.init(name: "AC", criteria: [.power(onBattery: false)]))
    rig.model.reconcileTriggers(.init())

    #expect(try await rig.boolean(.isTrigger) == true)
    #expect(try await rig.integer(.remaining) == -1)
  }

  @Test func displaySleepCommandsSetTheDefaultWhileInactiveAndCurrentHoldsWhileActive()
    async throws
  {
    let rig = Rig()
    defer { rig.close() }

    #expect(try await rig.run(.preventDisplaySleep).value == nil)
    #expect(!rig.model.settings.allowDisplaySleep)
    #expect(try await rig.boolean(.displayAllowed) == false)
    #expect(try await rig.run(.allowDisplaySleep).value == nil)
    #expect(rig.model.settings.allowDisplaySleep)
    #expect(try await rig.boolean(.displayAllowed) == true)

    _ = try await rig.run(.start)
    #expect(try await rig.run(.preventDisplaySleep).value == nil)
    #expect(rig.model.engine.desiredState.displayAwake)
    #expect(rig.model.settings.allowDisplaySleep)
    #expect(try await rig.boolean(.displayAllowed) == false)
    #expect(try await rig.run(.allowDisplaySleep).value == nil)
    #expect(!rig.model.engine.desiredState.displayAwake)
    #expect(try await rig.boolean(.displayAllowed) == true)
  }

  @Test func triggerCommandsFlipTheMasterSwitch() async throws {
    let rig = Rig()
    defer { rig.close() }

    #expect(try await rig.run(.disableTriggers).value == nil)
    #expect(!rig.model.settings.triggersEnabled)
    #expect(try await rig.boolean(.triggersEnabled) == false)
    #expect(try await rig.run(.enableTriggers).value == nil)
    #expect(rig.model.settings.triggersEnabled)
    #expect(try await rig.boolean(.triggersEnabled) == true)
  }

  @Test func closedLidCommandsChangeAndReportTheMode() async throws {
    let rig = Rig()
    defer { rig.close() }
    _ = try await rig.run(.start)

    let enabled = try await rig.run(.enableClosedLid)
    #expect(enabled.value == nil)
    #expect(enabled.errorText == nil)
    #expect(rig.model.engine.holds.first?.closedLid == true)
    #expect(await rig.sudo.readback().confirmedEnabled)
    #expect(try await rig.boolean(.closedLidEnabled) == true)

    #expect(try await rig.run(.disableClosedLid).value == nil)
    #expect(rig.model.engine.holds.first?.closedLid != true)
    #expect(await rig.sudo.readback().confirmedDisabled)
    #expect(try await rig.boolean(.closedLidEnabled) == false)
  }

  @Test func startOptionsSetTheDurationAndDisplay() async throws {
    let rig = Rig()
    defer { rig.close() }

    _ = try await rig.run(
      .start, options: "{duration:2, interval:hours, displaySleepAllowed:false}")
    let timed = try #require(rig.model.engine.holds.first)
    #expect(abs(try #require(timed.expiry).timeIntervalSince(timed.createdAt) - 7200) < 0.01)
    #expect(rig.model.engine.desiredState.displayAwake)

    _ = try await rig.run(
      .start, options: "{duration:0, interval:0, displaySleepAllowed:true}")
    let indefinite = try #require(rig.model.engine.holds.first)
    #expect(rig.model.engine.holds.count == 1)
    #expect(indefinite.id != timed.id)
    #expect(indefinite.expiry == nil)
    #expect(!rig.model.engine.desiredState.displayAwake)

    _ = try await rig.run(.start, options: "{displaySleepAllowed:false}")
    let defaulted = try #require(rig.model.engine.holds.first)
    #expect(abs(try #require(defaulted.expiry).timeIntervalSince(defaulted.createdAt) - 900) < 0.01)
    #expect(rig.model.engine.desiredState.displayAwake)
  }

  @Test func anInvalidOptionFailsWithoutSuspendingOrStarting() throws {
    let rig = Rig()
    defer { rig.close() }
    let command = try rig.command(.start, options: "{duration:5}")

    _ = command.performDefaultImplementation()

    #expect(command.scriptErrorNumber == -1700)
    #expect(command.scriptErrorString?.isEmpty == false)
    #expect(command.suspensions == 0)
    #expect(command.replies.isEmpty)
    #expect(rig.model.engine.holds.isEmpty)
  }

  @Test(arguments: [("DilA", "zzzz"), ("zzzz", "cmOn")])
  func anUnknownEventClassOrCodeIsRejected(eventClass: String, code: String) throws {
    let rig = Rig()
    defer { rig.close() }
    let command = try rig.command(eventClass: eventClass, code: code)

    _ = command.performDefaultImplementation()

    #expect(command.scriptErrorNumber == -1700)
    #expect(command.scriptErrorString == "Unsupported Dilated scripting command.")
    #expect(command.suspensions == 0)
    #expect(command.replies.isEmpty)
    #expect(rig.model.engine.holds.isEmpty)
  }

  @Test func anUnavailableServiceRepliesWithAnError() async throws {
    let rig = Rig()
    defer { rig.close() }
    rig.service.unavailable()

    let reply = try await rig.run(.start)

    #expect(reply.value == nil)
    #expect(reply.errorNumber == -10000)
    #expect(reply.errorText == "Dilated is unavailable or quitting.")
    #expect(rig.model.engine.holds.isEmpty)
  }

  @Test func aModelThatRefusesRepliesWithItsReason() async throws {
    let rig = Rig()
    defer { rig.close() }
    _ = try await rig.run(.stop)

    let reply = try await rig.run(.start)

    #expect(reply.value == nil)
    #expect(reply.errorNumber == -10000)
    #expect(reply.errorText == WakeError.automationPaused.errorDescription)
    #expect(rig.model.engine.holds.isEmpty)
  }

  @Test func closedLidWithoutPermissionIsRefused() async throws {
    let rig = Rig(permission: missingPermissionModel())
    defer { rig.close() }
    _ = try await rig.run(.start)

    let reply = try await rig.run(.enableClosedLid)

    #expect(reply.errorNumber == -10000)
    #expect(reply.errorText == "Set up closed-lid permission in Dilated first.")
    #expect(rig.model.engine.holds.first?.closedLid != true)
    #expect(await !rig.sudo.everEnabled)
  }

  @Test func aCallOffTheMainThreadDoesNothing() async throws {
    let rig = Rig()
    defer { rig.close() }
    let command = try rig.command(.start)

    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
      DispatchQueue.global().async {
        _ = command.performDefaultImplementation()
        done.resume()
      }
    }

    #expect(command.scriptErrorNumber == -1708)
    #expect(command.scriptErrorString?.isEmpty == false)
    #expect(command.suspensions == 0)
    #expect(command.replies.isEmpty)
    #expect(rig.model.engine.holds.isEmpty)
  }
}

private struct Reply {
  let value: NSNumber?
  let errorNumber: Int
  let errorText: String?
}

/// Stands in for the Apple event machinery: it supplies the event and collects the reply.
@MainActor private final class RecordingCommand: DilatedScriptCommand {
  var event: NSAppleEventDescriptor?
  private(set) var suspensions = 0
  private(set) var replies: [Any?] = []

  override var appleEvent: NSAppleEventDescriptor? { event }
  override func suspendExecution() { suspensions += 1 }
  override func resumeExecution(withResult result: Any?) { replies.append(result) }
}

@MainActor private final class Rig {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  let sudo = FakeSudoRunner()
  let service = AutomationService()
  let model: AppModel
  private let lid: ClosedLidController

  init(permission: ClosedLidPermissionModel = readyPermissionModel()) {
    let sudo = sudo
    lid = ClosedLidController(
      transport: LocalClosedLidTransport(
        power: SerialPowerDriver(runner: sudo, readback: { await sudo.readback() }),
        environment: {
          ClosedLidEnvironment(powerSource: .ac, thermal: .nominal, lidClosed: false)
        },
        tickInterval: .seconds(3600)))
    model = AppModel(
      endpoint: .init(stateDirectory: directory), power: { .init() },
      assertions: ScriptAssertions(), closedLid: lid,
      helperMigration: inertMigration(directory), closedLidPermission: permission,
      requestSleep: {}, thermalCenter: NotificationCenter())
    model.settings.defaultMinutes = 15
    service.bind(model)
  }

  func close() {
    model.shutdown()
    lid.invalidate()
    try? FileManager.default.removeItem(at: directory)
  }

  func command(_ operation: ScriptOperation, options: String? = nil) throws -> RecordingCommand {
    try command(eventClass: "DilA", code: operation.rawValue, options: options)
  }

  func command(eventClass: String, code: String, options: String? = nil) throws -> RecordingCommand
  {
    let description = try #require(
      NSScriptCommandDescription(
        suiteName: "DilatedCommandTests", commandName: "command\(code)",
        dictionary: [
          "AppleEventClassCode": eventClass, "AppleEventCode": code,
          "CommandClass": "DilatedScriptCommand",
        ]))
    let command = RecordingCommand(commandDescription: description)
    command.service = service
    if let options {
      let script = try #require(NSAppleScript(source: "return \(options)"))
      var issue: NSDictionary?
      let record = script.executeAndReturnError(&issue)
      #expect(issue == nil)
      // Built in memory and never sent.
      let event = NSAppleEventDescriptor.appleEvent(
        withEventClass: description.appleEventClassCode, eventID: description.appleEventCode,
        targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
        transactionID: AETransactionID(kAnyTransactionID))
      event.setParam(record, forKeyword: 0x6f70_746e)  // optn
      command.event = event
    }
    return command
  }

  func run(_ operation: ScriptOperation, options: String? = nil) async throws -> Reply {
    let command = try command(operation, options: options)
    #expect(command.performDefaultImplementation() == nil)
    #expect(command.suspensions == 1)
    try #require(try await stallTolerantWait { !command.replies.isEmpty })
    #expect(command.replies.count == 1)
    let value = command.replies[0]
    #expect(value == nil || value is NSNumber)
    return Reply(
      value: value as? NSNumber, errorNumber: command.scriptErrorNumber,
      errorText: command.scriptErrorString)
  }

  func boolean(_ operation: ScriptOperation) async throws -> Bool {
    let reply = try await run(operation)
    #expect(reply.errorNumber == 0)
    let value = try #require(reply.value)
    #expect(CFGetTypeID(value) == CFBooleanGetTypeID())
    return value.boolValue
  }

  func integer(_ operation: ScriptOperation) async throws -> Int {
    let reply = try await run(operation)
    #expect(reply.errorNumber == 0)
    let value = try #require(reply.value)
    #expect(CFGetTypeID(value) != CFBooleanGetTypeID())
    return value.intValue
  }
}

@MainActor private final class ScriptAssertions: AssertionControlling {
  var activeTypes: Set<String> { [] }
  func synchronize(holds: [Hold], now: Date) throws {}
  func releaseAll() {}
}
