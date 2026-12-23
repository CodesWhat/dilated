import Foundation
import Testing

@testable import DilatedCore

struct RemoteSessionTriggerTests {
  private let now = Date()

  @Test(arguments: [
    ([RemoteProcessSnapshot(name: "sshd-session", uid: 501)], true, false),
    ([.init(name: "sshd-session", uid: 500)], true, false),
    // The root monitor alone, before anyone signs in.
    ([.init(name: "sshd-session", uid: 0)], false, false),
    // Authentication runs as a system account.
    ([.init(name: "sshd-session", uid: 75)], false, false),
    ([.init(name: "sshd-session", uid: 0), .init(name: "sshd-session", uid: 501)], true, false),
    ([.init(name: "sshd", uid: 501)], false, false),
    ([.init(name: "ssh-agent", uid: 501)], false, false),
    ([.init(name: "screensharingd", uid: 0)], false, true),
    (
      [
        .init(name: "ScreenSharingLiveActivityAgent", uid: 501),
        .init(name: "ScreenSharingSubscriber", uid: 501),
      ], false, false
    ),
    ([.init(name: "sshd-session", uid: 501), .init(name: "screensharingd", uid: 0)], true, true),
    ([], false, false),
  ])
  func processesAreClassified(
    processes: [RemoteProcessSnapshot], ssh: Bool, screenSharing: Bool
  ) {
    #expect(
      RemoteSessionUsage(processes: processes)
        == RemoteSessionUsage(ssh: ssh, screenSharing: screenSharing))
  }

  @Test(arguments: [
    (RemoteSessionKind.either, false, false, false), (.either, true, false, true),
    (.either, false, true, true), (.either, true, true, true),
    (.ssh, false, false, false), (.ssh, true, false, true),
    (.ssh, false, true, false), (.ssh, true, true, true),
    (.screenSharing, false, false, false), (.screenSharing, true, false, false),
    (.screenSharing, false, true, true), (.screenSharing, true, true, true),
  ])
  func eachOptionMatchesItsOwnSessions(
    kind: RemoteSessionKind, ssh: Bool, screenSharing: Bool, expected: Bool
  ) {
    var input = TriggerInputs()
    input.remoteSessions = RemoteSessionUsage(ssh: ssh, screenSharing: screenSharing)
    let rule = TriggerRule(name: "Remote", criteria: [.remoteSession(kind: kind)])
    #expect(rule.matches(input, now: now) == expected)
  }

  @Test(arguments: RemoteSessionKind.allCases)
  func unreadableStateNeverMatches(kind: RemoteSessionKind) {
    #expect(!kind.matches(nil))
    let rule = TriggerRule(name: "Remote", criteria: [.remoteSession(kind: kind)])
    #expect(!rule.matches(TriggerInputs(), now: now))
  }

  @Test(arguments: RemoteSessionKind.allCases)
  func ruleCodecRoundTripsEachOption(kind: RemoteSessionKind) throws {
    let rule = TriggerRule(name: "Remote", criteria: [.remoteSession(kind: kind)])
    #expect(rule.validationMessage == nil)
    #expect(try JSONDecoder().decode(TriggerRule.self, from: JSONEncoder().encode(rule)) == rule)
  }

  @Test func storedShapeDecodesAndAnUnknownKindIsRejected() throws {
    let stored = try JSONDecoder().decode(
      TriggerCriterion.self, from: Data(#"{"remoteSession":{"kind":"screenSharing"}}"#.utf8))
    #expect(stored == .remoteSession(kind: .screenSharing))
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(
        TriggerCriterion.self, from: Data(#"{"remoteSession":{"kind":"vnc"}}"#.utf8))
    }
  }

  @Test func olderReaderProjectionOmitsRemoteSessionRulesButKeepsTheRest() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TriggerStore(directory: directory)
    let plain = TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
    let remote = TriggerRule(name: "Remote", criteria: [.remoteSession(kind: .either)])
    try store.save([plain, remote])
    #expect(try store.load() == [plain, remote])
    let projection = try JSONDecoder().decode(
      [TriggerRule].self,
      from: Data(contentsOf: directory.appendingPathComponent("triggers.json")))
    #expect(projection == [plain])
  }

  @Test func aHoldStartsOnConnectAndEndsAfterGraceOnDisconnect() {
    var rule = TriggerRule(name: "Remote", criteria: [.remoteSession(kind: .ssh)])
    rule.graceSeconds = 30
    var input = TriggerInputs()
    var engine = WakeEngine()
    var evaluator = TriggerEvaluator()
    input.remoteSessions = RemoteSessionUsage(ssh: false, screenSharing: false)
    evaluator.reconcile(rules: [rule], inputs: input, engine: &engine, now: now, uptime: 0)
    #expect(engine.holds.isEmpty)
    input.remoteSessions = RemoteSessionUsage(ssh: true, screenSharing: false)
    evaluator.reconcile(rules: [rule], inputs: input, engine: &engine, now: now, uptime: 1)
    #expect(engine.holds.count == 1)
    input.remoteSessions = RemoteSessionUsage(ssh: false, screenSharing: false)
    evaluator.reconcile(rules: [rule], inputs: input, engine: &engine, now: now, uptime: 2)
    #expect(engine.holds.count == 1)
    evaluator.reconcile(rules: [rule], inputs: input, engine: &engine, now: now, uptime: 32)
    #expect(engine.holds.isEmpty)
  }
}
