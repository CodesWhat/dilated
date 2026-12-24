import Foundation
import Testing

@testable import DilatedCore

/// One entry per condition kind. `kind(of:)` and `fixture` are exhaustive switches, so a new kind
/// doesn't compile until it has a fixture here.
private enum Kind: CaseIterable {
  case application, frontmost, process, processInstance, schedule, power, battery, displays,
    externalDisplays, mirrored, network, gateway, dns, wifi, volume, audioOutput, usb, bluetooth,
    cpu, networkThroughput, diskThroughput, idle, mediaInUse, audioPlaying, remoteSession,
    calendarEvent
}

private struct Fixture {
  var criterion: TriggerCriterion
  var holds: TriggerInputs
  var fails: TriggerInputs
  var unavailable: [TriggerInputs]
}

private let now = Date(timeIntervalSince1970: 2_000_000_000)

private func kind(of criterion: TriggerCriterion) -> Kind {
  switch criterion {
  case .application(_, let frontmost): frontmost ? .frontmost : .application
  case .process: .process
  case .processInstance: .processInstance
  case .schedule: .schedule
  case .power: .power
  case .battery: .battery
  case .displays(_, _, let external): external ? .externalDisplays : .displays
  case .mirrored: .mirrored
  case .network: .network
  case .gateway: .gateway
  case .dns: .dns
  case .wifi: .wifi
  case .volume: .volume
  case .audioOutput: .audioOutput
  case .usb: .usb
  case .bluetooth: .bluetooth
  case .cpu: .cpu
  case .networkThroughput: .networkThroughput
  case .diskThroughput: .diskThroughput
  case .idle: .idle
  case .mediaInUse: .mediaInUse
  case .audioPlaying: .audioPlaying
  case .remoteSession: .remoteSession
  case .calendarEvent: .calendarEvent
  case .not(let inner): kind(of: inner)
  }
}

private func inputs(_ update: (inout TriggerInputs) -> Void) -> TriggerInputs {
  var input = TriggerInputs()
  update(&input)
  return input
}

private func simple<Value>(
  _ criterion: TriggerCriterion, _ path: WritableKeyPath<TriggerInputs, Value?>, holds: Value,
  fails: Value, invalid: [Value] = []
) -> Fixture {
  Fixture(
    criterion: criterion, holds: inputs { $0[keyPath: path] = holds },
    fails: inputs { $0[keyPath: path] = fails },
    unavailable: [TriggerInputs()] + invalid.map { value in inputs { $0[keyPath: path] = value } })
}

private func address(
  _ criterion: TriggerCriterion, _ path: WritableKeyPath<TriggerInputs, Set<String>>
) -> Fixture {
  Fixture(
    criterion: criterion,
    holds: inputs {
      $0[keyPath: path] = ["192.0.2.1"]
      $0.networkAvailable = true
    },
    // Offline is a real "not on this network".
    fails: inputs { $0.networkAvailable = true }, unavailable: [TriggerInputs()])
}

private func fixture(_ kind: Kind) -> Fixture {
  let identity = ProcessIdentity(pid: 7, startedAtMicroseconds: 1)
  let usb = USBDeviceIdentity(vendorID: 1, productID: 2)
  let bluetooth = BluetoothDeviceIdentity(address: "00-11-22-33-44-55")!
  let weekday = Calendar.current.component(.weekday, from: now)
  switch kind {
  case .application:
    return Fixture(
      criterion: .application(bundleID: "a", frontmostOnly: false),
      holds: inputs { $0.applications = ["a"] }, fails: inputs { $0.applications = ["b"] },
      unavailable: [TriggerInputs()])
  case .frontmost:
    return Fixture(
      criterion: .application(bundleID: "a", frontmostOnly: true),
      holds: inputs {
        $0.applications = ["a"]
        $0.frontmostApplication = "a"
      },
      fails: inputs {
        $0.applications = ["a", "b"]
        $0.frontmostApplication = "b"
      }, unavailable: [TriggerInputs(), inputs { $0.applications = ["a"] }])
  case .process:
    return Fixture(
      criterion: .process(name: "make"),
      holds: inputs {
        $0.processNames = ["make"]
        $0.processesAvailable = true
      },
      fails: inputs { $0.processesAvailable = true },
      unavailable: [
        TriggerInputs(),
        inputs {
          $0.processesAvailable = true
          $0.unreadableProcessNames = ["make"]
        },
      ])
  case .processInstance:
    return Fixture(
      criterion: .processInstance(identity),
      holds: inputs {
        $0.processInstances = [identity]
        $0.processesAvailable = true
      },
      fails: inputs { $0.processesAvailable = true }, unavailable: [TriggerInputs()])
  case .schedule:
    // A schedule is always known, so it has no unavailable input.
    return Fixture(
      criterion: .schedule(.init(weekdays: [weekday], startMinute: 0, endMinute: 0)),
      holds: TriggerInputs(), fails: TriggerInputs(), unavailable: [])
  case .power:
    return Fixture(
      criterion: .power(onBattery: true), holds: inputs { $0.power.onBattery = true },
      fails: TriggerInputs(), unavailable: [inputs { $0.power.sourceUnavailable = true }])
  case .battery:
    return simple(
      .battery(minimum: 20, maximum: 80), \.power.batteryPercent, holds: 50, fails: 10,
      invalid: [-1, 101])
  case .displays:
    return simple(
      .displays(minimum: 2, maximum: 3, externalOnly: false), \.displayCount, holds: 2, fails: 1,
      invalid: [-1])
  case .externalDisplays:
    return simple(
      .displays(minimum: 1, maximum: 3, externalOnly: true), \.externalDisplayCount, holds: 1,
      fails: 0, invalid: [-1])
  case .mirrored:
    return simple(.mirrored(true), \.mirroredDisplays, holds: true, fails: false)
  case .network: return address(.network(address: "192.0.2.0/24"), \.addresses)
  case .gateway: return address(.gateway(address: "192.0.2.1"), \.gateways)
  case .dns: return address(.dns(address: "192.0.2.1"), \.dnsServers)
  case .wifi: return simple(.wifi(ssid: Data([1])), \.wifiSSIDs, holds: [Data([1])], fails: [])
  case .volume:
    return simple(.volume(path: "/Volumes/A"), \.mountedVolumes, holds: ["/Volumes/A"], fails: [])
  case .audioOutput:
    return simple(.audioOutput(uid: "a", name: "A"), \.audioOutputUID, holds: "a", fails: "b")
  case .usb:
    return simple(.usb(device: usb, name: "D"), \.usbDevices, holds: [usb], fails: [])
  case .bluetooth:
    return simple(
      .bluetooth(device: bluetooth, name: "B"), \.connectedBluetoothDevices, holds: [bluetooth],
      fails: [])
  case .cpu:
    return simple(
      .cpu(percent: 50, atLeast: true), \.cpuPercent, holds: 60, fails: 40,
      invalid: [.nan, .infinity, -1, 101])
  case .networkThroughput:
    return simple(
      .networkThroughput(kilobytesPerSecond: 1, atLeast: true), \.networkBytesPerSecond,
      holds: 2_000, fails: 0, invalid: [.nan, .infinity, -1])
  case .diskThroughput:
    return simple(
      .diskThroughput(kilobytesPerSecond: 1, atLeast: true), \.diskBytesPerSecond, holds: 2_000,
      fails: 0, invalid: [.nan, .infinity, -1])
  case .idle:
    return simple(
      .idle(seconds: 60, atLeast: true), \.idleSeconds, holds: 90, fails: 1,
      invalid: [.nan, .infinity, -1])
  case .mediaInUse:
    var unread = MediaUsage(cameraInUse: false, microphoneInUse: false)
    unread.cameraUnknown = true
    return simple(
      .mediaInUse(source: .either), \.mediaUsage,
      holds: .init(cameraInUse: true, microphoneInUse: false),
      fails: .init(cameraInUse: false, microphoneInUse: false), invalid: [unread])
  case .audioPlaying:
    var unread = MediaUsage(cameraInUse: false, microphoneInUse: false)
    unread.audioPlayingUnknown = true
    return simple(
      .audioPlaying, \.mediaUsage,
      holds: .init(cameraInUse: false, microphoneInUse: false, audioPlaying: true),
      fails: .init(cameraInUse: false, microphoneInUse: false), invalid: [unread])
  case .remoteSession:
    return simple(
      .remoteSession(kind: .ssh), \.remoteSessions, holds: .init(ssh: true, screenSharing: false),
      fails: .init(ssh: false, screenSharing: false))
  case .calendarEvent:
    let event = CalendarEventSnapshot(
      start: now.addingTimeInterval(-60), end: now.addingTimeInterval(60), isAllDay: false)
    return Fixture(
      criterion: .calendarEvent(leadMinutes: 0, trailMinutes: 0, includeAllDay: false),
      holds: inputs { $0.calendarEvents = [event] }, fails: inputs { $0.calendarEvents = [] },
      unavailable: [
        TriggerInputs(),
        inputs {
          $0.calendarEvents = []
          $0.calendarEventsCurrent = false
        },
      ])
  }
}

private func matches(_ criterion: TriggerCriterion, _ input: TriggerInputs) -> Bool {
  TriggerRule(name: "Test", criteria: [criterion]).matches(input, now: now)
}

struct NegatedTriggerTests {
  @Test(arguments: Kind.allCases)
  private func eachConditionHasThreeStates(_ expected: Kind) {
    let fixture = fixture(expected)
    #expect(kind(of: fixture.criterion) == expected)
    let negated = TriggerCriterion.not(fixture.criterion)
    #expect(matches(fixture.criterion, fixture.holds))
    #expect(!matches(negated, fixture.holds))
    if expected != .schedule {
      #expect(!matches(fixture.criterion, fixture.fails))
      #expect(matches(negated, fixture.fails))
    }
    for input in fixture.unavailable {
      #expect(!matches(fixture.criterion, input))
      #expect(!matches(negated, input))
    }
  }

  @Test func aNegatedScheduleMatchesOutsideIt() {
    let other = Calendar.current.component(.weekday, from: now) % 7 + 1
    let schedule = TriggerCriterion.schedule(
      .init(weekdays: [other], startMinute: 0, endMinute: 0))
    #expect(!matches(schedule, TriggerInputs()))
    #expect(matches(.not(schedule), TriggerInputs()))
  }

  @Test func aFailedPowerReadKeepsThePlainResultAndNeverMatchesNegated() {
    let input = inputs { $0.power.sourceUnavailable = true }
    #expect(matches(.power(onBattery: false), input))
    #expect(!matches(.not(.power(onBattery: true)), input))
    #expect(!matches(.not(.power(onBattery: false)), input))
  }

  @Test func nestedNotAndInvalidInnerConditionsAreRejected() {
    let inner = TriggerCriterion.power(onBattery: true)
    #expect(TriggerCriterion.not(inner).isValid)
    #expect(!TriggerCriterion.not(.not(inner)).isValid)
    #expect(!TriggerCriterion.not(.process(name: "")).isValid)
    #expect(TriggerRule(name: "No", criteria: [.not(.not(inner))]).validationMessage != nil)
    #expect(!matches(.not(.not(inner)), inputs { $0.power.onBattery = true }))
    #expect(TriggerCriterion.not(inner).base == inner && TriggerCriterion.not(inner).isNegated)
    #expect(inner.base == inner && !inner.isNegated)
  }

  @Test func negatedConditionsRoundTrip() throws {
    let rule = TriggerRule(
      name: "Not", criteria: Kind.allCases.prefix(12).map { .not(fixture($0).criterion) })
    let data = try JSONEncoder().encode(rule)
    #expect(try JSONDecoder().decode(TriggerRule.self, from: data) == rule)
  }
}

struct NegatedTriggerStoreTests {
  private struct Record: Codable {
    var schemaVersion: Int
    var rules: [TriggerRule]
    var legacy: [TriggerRule]
    var pendingLegacy: [TriggerRule]?
  }

  private let plain = TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
  private let negated = TriggerRule(name: "Not battery", criteria: [.not(.power(onBattery: true))])

  private func directory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }
  private func record(_ directory: URL) throws -> Record {
    try JSONDecoder().decode(
      Record.self,
      from: Data(contentsOf: directory.appendingPathComponent("triggers-v2.json")))
  }
  private func projection(_ directory: URL) throws -> [TriggerRule] {
    try JSONDecoder().decode(
      [TriggerRule].self,
      from: Data(contentsOf: directory.appendingPathComponent("triggers.json")))
  }

  @Test func onlyNegatedRulesRaiseTheStampAndStayOutOfTheOlderFile() throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TriggerStore(directory: directory)
    var focus = plain
    focus.id = UUID()
    focus.focusControlled = true
    try store.save([plain])
    #expect(try record(directory).schemaVersion == 1)
    try store.save([plain, focus])
    #expect(try record(directory).schemaVersion == 2)
    try store.save([plain, focus, negated])
    #expect(try record(directory).schemaVersion == 3)
    #expect(try projection(directory) == [plain])
    #expect(try store.load() == [plain, focus, negated])
    // The reader before this one accepts only 1 and 2.
    #expect(![1, 2].contains(try record(directory).schemaVersion))
    try store.save([plain])
    #expect(try record(directory).schemaVersion == 1)
  }

  @Test func backupRecoveryAcceptsSchemaThree() throws {
    let directory = directory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TriggerStore(directory: directory)
    try store.save([plain, negated])
    try Data("garbage".utf8).write(to: directory.appendingPathComponent("triggers-v2.json"))
    #expect(try #require(store.recovery()).ruleCount == 2)
    #expect(try store.restoreLastGood(confirmed: true) == [plain, negated])
    #expect(try record(directory).schemaVersion == 3)
  }
}
