import AppKit
import CoreAudio
import DilatedCore
import SwiftUI
import Testing
import ViewInspector

@testable import DilatedUI

/// Stands in for CoreAudio, so no test depends on what this Mac is playing.
@MainActor private final class FakeAudioProcesses: AudioProcessSystem {
  struct Process {
    var pid: pid_t? = 1
    var input: Bool? = false
    var output: Bool? = false
  }
  struct Key: Hashable {
    var object: AudioObjectID
    var selector: AudioObjectPropertySelector
  }
  var table: [AudioObjectID: Process]? = [:]
  var listeners: [Key: @MainActor () -> Void] = [:]

  func processes() -> [AudioObjectID]? { table.map { $0.keys.sorted() } }
  func flag(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool? {
    selector == kAudioProcessPropertyIsRunningInput
      ? table?[process]?.input : table?[process]?.output
  }
  func pid(_ process: AudioObjectID) -> pid_t? { table?[process]?.pid }
  func listen(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    _ handler: @escaping @MainActor () -> Void
  ) -> (() -> Void)? {
    let key = Key(object: object, selector: selector)
    listeners[key] = handler
    return { [weak self] in MainActor.assumeIsolated { self?.listeners[key] = nil } }
  }

  func output(_ process: AudioObjectID) {
    listeners[.init(object: process, selector: kAudioProcessPropertyIsRunningOutput)]?()
  }
  func listChanged() {
    listeners[.init(object: system, selector: kAudioHardwarePropertyProcessObjectList)]?()
  }
  let system = AudioObjectID(kAudioObjectSystemObject)
  var list: Key { .init(object: system, selector: kAudioHardwarePropertyProcessObjectList) }
  func inputKey(_ process: AudioObjectID) -> Key {
    .init(object: process, selector: kAudioProcessPropertyIsRunningInput)
  }
  func outputKey(_ process: AudioObjectID) -> Key {
    .init(object: process, selector: kAudioProcessPropertyIsRunningOutput)
  }
}

@MainActor struct AudioPlayingActivityTests {
  @Test func requirementsFollowTheRuleMix() {
    let call = TriggerCriterion.mediaInUse(source: .either)
    #expect(TriggerRequirements(criteria: []).media == [])
    #expect(TriggerRequirements(criteria: [call]).media == .capture)
    #expect(TriggerRequirements(criteria: [.audioPlaying]).media == .playback)
    #expect(TriggerRequirements(criteria: [.not(.audioPlaying)]).media == .playback)
    #expect(TriggerRequirements(criteria: [call, .audioPlaying]).media == [.capture, .playback])
  }

  @Test func monitorPassesTheNeedsOnAndMatches() {
    let audio = FakeAudioProcesses()
    audio.table = [10: .init(output: true)]
    let monitor = TriggerMonitor(
      readPower: { .init() }, mediaSource: NativeMediaActivity(audio: audio),
      workspaceNotifications: NotificationCenter(), changed: {})
    defer { monitor.stop() }
    let rule = TriggerRule(name: "Music", criteria: [.audioPlaying])
    monitor.configure(rules: [rule])
    #expect(monitor.pollingInterval == 30)
    #expect(Set(audio.listeners.keys) == [audio.list, audio.outputKey(10)])
    #expect(rule.matches(monitor.read(), now: Date()))
    monitor.configure(rules: [])
    #expect(audio.listeners.isEmpty && monitor.pollingInterval == nil)
  }

  @Test func listenersFollowWhatIsWatchedAndSkipOurOwnProcess() {
    let audio = FakeAudioProcesses()
    audio.table = [10: .init(), 11: .init(pid: getpid())]
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    native.start(watching: .playback) {}
    #expect(Set(audio.listeners.keys) == [audio.list, audio.outputKey(10)])
    #expect(native.listenerCount == 2)
    native.start(watching: .capture) {}
    #expect(Set(audio.listeners.keys) == [audio.list, audio.inputKey(10)])
    native.start(watching: [.capture, .playback]) {}
    #expect(Set(audio.listeners.keys) == [audio.list, audio.inputKey(10), audio.outputKey(10)])
    native.stop()
    #expect(audio.listeners.isEmpty && native.listenerCount == 0)
  }

  @Test func ourOwnSoundsDoNotCount() throws {
    let audio = FakeAudioProcesses()
    audio.table = [11: .init(pid: getpid(), output: true)]
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    native.start(watching: .playback) {}
    #expect(try #require(native.read()).audioPlayingState == false)
    audio.table?[10] = .init(output: true)
    #expect(try #require(native.read()).audioPlayingState == true)
  }

  @Test func unreadableStateIsUnknown() throws {
    let audio = FakeAudioProcesses()
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    native.start(watching: .playback) {}
    for process: FakeAudioProcesses.Process in [
      .init(output: nil), .init(pid: nil, output: true), .init(pid: nil, output: nil),
    ] {
      audio.table = [10: process]
      #expect(try #require(native.read()).audioPlayingState == nil)
    }
    audio.table = [10: .init(pid: nil)]
    #expect(try #require(native.read()).audioPlayingState == false)
    audio.table = nil
    let usage = try #require(native.read())
    #expect(usage.audioPlayingState == nil)
    #expect(usage.cameraUnknown && usage.microphoneUnknown)
  }

  @Test func onlyANewAnswerIsReported() {
    let audio = FakeAudioProcesses()
    audio.table = [10: .init(), 12: .init()]
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    var changes = 0
    native.start(watching: .playback) { changes += 1 }
    audio.output(10)
    #expect(changes == 0)
    audio.table?[10]?.output = true
    audio.output(10)
    #expect(changes == 1)
    audio.table?[12]?.output = true
    audio.output(12)
    audio.table?[10]?.output = false
    audio.output(10)
    #expect(changes == 1)
    audio.table?[12]?.output = false
    audio.output(12)
    #expect(changes == 2)
    // A read, such as the slow poll, counts as the owner seeing the answer.
    audio.table?[10]?.output = true
    _ = native.read()
    audio.output(10)
    #expect(changes == 2)
  }

  @Test func aProcessListChangeReregistersAndReportsOnlyANewAnswer() {
    let audio = FakeAudioProcesses()
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    var changes = 0
    native.start(watching: .playback) { changes += 1 }
    audio.table = [10: .init()]
    audio.listChanged()
    #expect(changes == 0)
    #expect(Set(audio.listeners.keys) == [audio.list, audio.outputKey(10)])
    audio.table = [10: .init(), 12: .init(output: true)]
    audio.listChanged()
    #expect(changes == 1)
    audio.table = [10: .init()]
    audio.listChanged()
    #expect(changes == 2)
  }

  #if DEBUG
    @Test func theEditorWarnsThatSilentStreamsCount() throws {
      _ = NSApplication.shared
      FontRegistry.registerBundledFonts()
      var criterion: (any View)?
      defer { criterion = nil }
      var editor = TriggerRuleEditor(
        rule: TriggerRule(name: "Music", criteria: [.audioPlaying]), save: { _ in }, remove: {})
      editor.criterionDidAppear = { criterion = $0 }
      let host = NSHostingView(rootView: editor)
      host.setFrameSize(host.fittingSize)
      host.layoutSubtreeIfNeeded()
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      host.cacheDisplay(in: host.bounds, to: bitmap)
      _ = try #require(criterion).inspect().find(
        text:
          "Matches while another app has sound output open, which some keep while paused or silent. A grace delay covers gaps between songs."
      )
    }
  #endif
}
