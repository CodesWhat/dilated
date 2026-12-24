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
    var scope = kAudioObjectPropertyScopeGlobal
  }
  var table: [AudioObjectID: Process]? = [:]
  var listeners: [Key: @MainActor () -> Void] = [:]
  /// Registrations not yet removed, which counts a second one for the same key.
  var live = 0

  func processes() -> [AudioObjectID]? { table.map { $0.keys.sorted() } }
  func flag(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool? {
    selector == kAudioProcessPropertyIsRunningInput
      ? table?[process]?.input : table?[process]?.output
  }
  func pid(_ process: AudioObjectID) -> pid_t? { table?[process]?.pid }
  func listen(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope, _ handler: @escaping @MainActor () -> Void
  ) -> (() -> Void)? {
    let key = Key(object: object, selector: selector, scope: scope)
    listeners[key] = handler
    live += 1
    return { [weak self] in
      MainActor.assumeIsolated {
        self?.listeners[key] = nil
        self?.live -= 1
      }
    }
  }

  /// Changes what a process is doing and sends only what macOS sends for it: IsRunning when the
  /// process starts or stops doing I/O altogether, and Devices in both scopes when either direction
  /// moves. The per-direction IsRunningInput and IsRunningOutput flags never notify.
  func run(_ process: AudioObjectID, input: Bool = false, output: Bool = false) {
    let was = table?[process]
    table?[process]?.input = input
    table?[process]?.output = output
    if (was?.input == true || was?.output == true) != (input || output) {
      notify(runningKey(process))
    }
    if was?.input != input || was?.output != output {
      notify(devicesKey(process, kAudioObjectPropertyScopeInput))
      notify(devicesKey(process, kAudioObjectPropertyScopeOutput))
    }
  }
  func notify(_ key: Key) { listeners[key]?() }
  func listChanged() { notify(list) }
  let system = AudioObjectID(kAudioObjectSystemObject)
  var list: Key { .init(object: system, selector: kAudioHardwarePropertyProcessObjectList) }
  func runningKey(_ process: AudioObjectID) -> Key {
    .init(object: process, selector: kAudioProcessPropertyIsRunning)
  }
  func devicesKey(_ process: AudioObjectID, _ scope: AudioObjectPropertyScope) -> Key {
    .init(object: process, selector: kAudioProcessPropertyDevices, scope: scope)
  }
  func inputKeys(_ process: AudioObjectID) -> Set<Key> {
    [runningKey(process), devicesKey(process, kAudioObjectPropertyScopeInput)]
  }
  func outputKeys(_ process: AudioObjectID) -> Set<Key> {
    [runningKey(process), devicesKey(process, kAudioObjectPropertyScopeOutput)]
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
    #expect(Set(audio.listeners.keys) == audio.outputKeys(10).union([audio.list]))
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
    #expect(Set(audio.listeners.keys) == audio.outputKeys(10).union([audio.list]))
    #expect(native.listenerCount == 3)
    native.start(watching: .capture) {}
    #expect(Set(audio.listeners.keys) == audio.inputKeys(10).union([audio.list]))
    native.start(watching: [.capture, .playback]) {}
    #expect(
      Set(audio.listeners.keys)
        == audio.inputKeys(10).union(audio.outputKeys(10)).union([audio.list]))
    // IsRunning serves both directions, so it's registered once.
    #expect(audio.live == 4)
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
    audio.notify(audio.runningKey(10))
    #expect(changes == 0)
    // IsRunning and Devices both arrive for one start.
    audio.run(10, output: true)
    #expect(changes == 1)
    audio.run(12, output: true)
    audio.run(10)
    #expect(changes == 1)
    audio.run(12)
    #expect(changes == 2)
    // A read, such as the slow poll, counts as the owner seeing the answer.
    audio.table?[10]?.output = true
    _ = native.read()
    audio.notify(audio.runningKey(10))
    #expect(changes == 2)
  }

  @Test(arguments: [MediaWatch.playback, .capture])
  func aListedProcessStartingAndStoppingIsReported(watching: MediaWatch) throws {
    let audio = FakeAudioProcesses()
    audio.table = [10: .init()]
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    var changes = 0
    native.start(watching: watching) { changes += 1 }
    let capture = watching == .capture
    audio.run(10, input: capture, output: !capture)
    #expect(changes == 1)
    var usage = try #require(native.read())
    #expect(capture ? usage.microphoneInUse : usage.audioPlaying)
    audio.run(10)
    #expect(changes == 2)
    usage = try #require(native.read())
    #expect(!usage.microphoneInUse && !usage.audioPlaying)
  }

  @Test(arguments: [MediaWatch.playback, .capture])
  func aProcessThatAppearsAndThenStartsIsReported(watching: MediaWatch) {
    let audio = FakeAudioProcesses()
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    var changes = 0
    native.start(watching: watching) { changes += 1 }
    audio.table = [10: .init()]
    audio.listChanged()
    #expect(changes == 0)
    let capture = watching == .capture
    audio.run(10, input: capture, output: !capture)
    #expect(changes == 1)
  }

  @Test(arguments: [MediaWatch.playback, .capture])
  func theOtherDirectionStaysQuiet(watching: MediaWatch) {
    let audio = FakeAudioProcesses()
    audio.table = [10: .init()]
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    var changes = 0
    native.start(watching: watching) { changes += 1 }
    let capture = watching == .capture
    audio.run(10, input: !capture, output: capture)
    audio.run(10)
    #expect(changes == 0)
  }

  /// IsRunning stays on while the process keeps its first direction going, so only Devices arrives.
  @Test(arguments: [MediaWatch.playback, .capture])
  func aBusyProcessStartingTheWatchedDirectionIsReported(watching: MediaWatch) {
    let audio = FakeAudioProcesses()
    let capture = watching == .capture
    audio.table = [10: .init(input: !capture, output: capture)]
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    var changes = 0
    native.start(watching: watching) { changes += 1 }
    audio.run(10, input: true, output: true)
    #expect(changes == 1)
    audio.run(10, input: !capture, output: capture)
    #expect(changes == 2)
  }

  @Test func oneNotificationReportsBothDirectionsOnce() {
    let audio = FakeAudioProcesses()
    audio.table = [10: .init()]
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    var changes = 0
    native.start(watching: [.capture, .playback]) { changes += 1 }
    audio.run(10, input: true, output: true)
    #expect(changes == 1)
  }

  @Test(arguments: [MediaWatch.playback, .capture])
  func aProcessListChangeReregistersAndReportsOnlyANewAnswer(watching: MediaWatch) {
    let audio = FakeAudioProcesses()
    let native = NativeMediaActivity(audio: audio)
    defer { native.stop() }
    var changes = 0
    native.start(watching: watching) { changes += 1 }
    let capture = watching == .capture
    let keys = capture ? audio.inputKeys : audio.outputKeys
    let busy = FakeAudioProcesses.Process(input: capture, output: !capture)
    let other = FakeAudioProcesses.Process(input: !capture, output: capture)
    audio.table = [10: .init()]
    audio.listChanged()
    #expect(changes == 0)
    #expect(Set(audio.listeners.keys) == keys(10).union([audio.list]))
    audio.table = [10: .init(), 11: other]
    audio.listChanged()
    #expect(changes == 0)
    audio.table = [10: .init(), 12: busy]
    audio.listChanged()
    #expect(changes == 1)
    audio.table = [10: .init(), 12: busy, 13: busy]
    audio.listChanged()
    #expect(changes == 1)
    audio.table = [10: .init()]
    audio.listChanged()
    #expect(changes == 2)
    native.stop()
    #expect(audio.listeners.isEmpty && native.listenerCount == 0)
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
