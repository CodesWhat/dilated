import Foundation
import Testing

@testable import DilatedCore

struct MediaTriggerTests {
  private let now = Date()

  @Test(arguments: [
    (MediaSource.either, false, false, false), (.either, true, false, true),
    (.either, false, true, true), (.either, true, true, true),
    (.camera, false, false, false), (.camera, true, false, true),
    (.camera, false, true, false), (.camera, true, true, true),
    (.microphone, false, false, false), (.microphone, true, false, false),
    (.microphone, false, true, true), (.microphone, true, true, true),
  ])
  func eachOptionMatchesItsOwnHardware(
    source: MediaSource, camera: Bool, microphone: Bool, expected: Bool
  ) {
    var input = TriggerInputs()
    input.mediaUsage = MediaUsage(cameraInUse: camera, microphoneInUse: microphone)
    let rule = TriggerRule(name: "Call", criteria: [.mediaInUse(source: source)])
    #expect(rule.matches(input, now: now) == expected)
  }

  @Test func unreadableStateNeverMatches() {
    for source in MediaSource.allCases {
      let rule = TriggerRule(name: "Call", criteria: [.mediaInUse(source: source)])
      #expect(!rule.matches(TriggerInputs(), now: now))
    }
  }

  @Test func playbackWithoutInputDoesNotCountAsAMicrophone() {
    let playing = MediaProcessSnapshot(isRunningInput: false, isRunningOutput: true)
    let idle = MediaProcessSnapshot(isRunningInput: false, isRunningOutput: false)
    let capturing = MediaProcessSnapshot(isRunningInput: true, isRunningOutput: false)
    #expect(!MediaUsage(audioProcesses: [playing, idle], cameras: []).microphoneInUse)
    #expect(!MediaUsage(audioProcesses: [], cameras: []).microphoneInUse)
    #expect(MediaUsage(audioProcesses: [playing, capturing], cameras: []).microphoneInUse)
    var input = TriggerInputs()
    input.mediaUsage = MediaUsage(audioProcesses: [playing], cameras: [])
    for source in [MediaSource.microphone, .either] {
      let rule = TriggerRule(name: "Mic", criteria: [.mediaInUse(source: source)])
      #expect(!rule.matches(input, now: now))
    }
  }

  @Test func anyRunningCameraCountsAsCameraUse() {
    let off = MediaDeviceSnapshot(isRunning: false)
    let on = MediaDeviceSnapshot(isRunning: true)
    #expect(!MediaUsage(audioProcesses: [], cameras: [off]).cameraInUse)
    #expect(MediaUsage(audioProcesses: [], cameras: [off, on]).cameraInUse)
  }

  @Test(arguments: MediaSource.allCases)
  func ruleCodecRoundTripsEachOption(source: MediaSource) throws {
    let rule = TriggerRule(name: "Call", criteria: [.mediaInUse(source: source)])
    #expect(rule.validationMessage == nil)
    #expect(try JSONDecoder().decode(TriggerRule.self, from: JSONEncoder().encode(rule)) == rule)
  }

  @Test func storedShapeDecodesAndOlderCriteriaDecodeUnchanged() throws {
    let media = try JSONDecoder().decode(
      TriggerCriterion.self, from: Data(#"{"mediaInUse":{"source":"camera"}}"#.utf8))
    #expect(media == .mediaInUse(source: .camera))
    let legacy = try JSONDecoder().decode(
      TriggerCriterion.self, from: Data(#"{"power":{"onBattery":true}}"#.utf8))
    #expect(legacy == .power(onBattery: true))
    #expect(throws: (any Error).self) {
      try JSONDecoder().decode(
        TriggerCriterion.self, from: Data(#"{"mediaInUse":{"source":"screen"}}"#.utf8))
    }
  }

  @Test func olderReaderProjectionOmitsMediaRulesButKeepsTheRest() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TriggerStore(directory: directory)
    let plain = TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
    let call = TriggerRule(name: "Call", criteria: [.mediaInUse(source: .either)])
    try store.save([plain, call])
    #expect(try store.load() == [plain, call])
    let projection = try JSONDecoder().decode(
      [TriggerRule].self,
      from: Data(contentsOf: directory.appendingPathComponent("triggers.json")))
    #expect(projection == [plain])
  }

  @Test func evaluationFollowsSnapshotChanges() throws {
    let rule = TriggerRule(name: "Call", criteria: [.mediaInUse(source: .either)])
    var input = TriggerInputs()
    var engine = WakeEngine()
    var evaluator = TriggerEvaluator()
    input.mediaUsage = MediaUsage(cameraInUse: false, microphoneInUse: false)
    evaluator.reconcile(rules: [rule], inputs: input, engine: &engine, now: now, uptime: 0)
    #expect(engine.holds.isEmpty)
    input.mediaUsage = MediaUsage(cameraInUse: false, microphoneInUse: true)
    evaluator.reconcile(rules: [rule], inputs: input, engine: &engine, now: now, uptime: 1)
    #expect(engine.holds.count == 1)
    input.mediaUsage = MediaUsage(cameraInUse: false, microphoneInUse: false)
    evaluator.reconcile(rules: [rule], inputs: input, engine: &engine, now: now, uptime: 2)
    #expect(engine.holds.isEmpty)
  }
}
