import Foundation
import Testing

@testable import DilatedCore

struct AudioPlayingTriggerTests {
  private let now = Date()
  private let rule = TriggerRule(name: "Music", criteria: [.audioPlaying])

  private func usage(_ processes: [MediaProcessSnapshot]) -> TriggerInputs {
    var input = TriggerInputs()
    input.mediaUsage = MediaUsage(audioProcesses: processes, cameras: [])
    return input
  }

  @Test func matchesOnlyRunningOutput() {
    let playing = MediaProcessSnapshot(isRunningInput: false, isRunningOutput: true)
    let capturing = MediaProcessSnapshot(isRunningInput: true, isRunningOutput: false)
    #expect(rule.matches(usage([capturing, playing]), now: now))
    #expect(!rule.matches(usage([capturing]), now: now))
    #expect(!rule.matches(usage([]), now: now))
    #expect(!rule.matches(TriggerInputs(), now: now))
  }

  @Test func anUnreadableOutputFlagIsUnknownUnlessSomethingElseIsPlaying() {
    let unread = MediaProcessSnapshot(
      isRunningInput: false, isRunningOutput: false, outputUnreadable: true)
    let playing = MediaProcessSnapshot(isRunningInput: false, isRunningOutput: true)
    let negated = TriggerRule(name: "Quiet", criteria: [.not(.audioPlaying)])
    #expect(MediaUsage(audioProcesses: [unread], cameras: []).audioPlayingState == nil)
    #expect(!rule.matches(usage([unread]), now: now))
    #expect(!negated.matches(usage([unread]), now: now))
    #expect(rule.matches(usage([unread, playing]), now: now))
    #expect(negated.matches(usage([]), now: now))
    #expect(!negated.matches(usage([playing]), now: now))
  }

  @Test func ruleCodecRoundTripsTheStoredShape() throws {
    #expect(rule.validationMessage == nil)
    #expect(try JSONDecoder().decode(TriggerRule.self, from: JSONEncoder().encode(rule)) == rule)
    let stored = try JSONDecoder().decode(
      TriggerCriterion.self, from: Data(#"{"audioPlaying":{}}"#.utf8))
    #expect(stored == .audioPlaying)
  }

  @Test func olderReaderProjectionOmitsAudioRules() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = TriggerStore(directory: directory)
    let plain = TriggerRule(name: "AC", criteria: [.power(onBattery: false)])
    try store.save([plain, rule])
    #expect(try store.load() == [plain, rule])
    let projection = try JSONDecoder().decode(
      [TriggerRule].self,
      from: Data(contentsOf: directory.appendingPathComponent("triggers.json")))
    #expect(projection == [plain])
  }
}
