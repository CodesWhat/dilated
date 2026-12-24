import CoreAudio
import CoreMediaIO
import Foundation
import Testing

@testable import DilatedUI

/// Waits for the blocks already queued on the main queue.
@MainActor private func drainMainQueue() async {
  await withCheckedContinuation { done in DispatchQueue.main.async { done.resume() } }
}

/// Runs the C callback the way CoreAudio does, then lets its hop to the main queue land.
@MainActor func deliverAudio(_ client: UnsafeMutableRawPointer) async {
  var address = AudioOutputCatalog.address(kAudioHardwarePropertyDevices)
  _ = audioPropertyListener(AudioObjectID(kAudioObjectSystemObject), 1, &address, client)
  await drainMainQueue()
}

@MainActor private func deliverCamera(_ client: UnsafeMutableRawPointer) async {
  _ = cameraPropertyListener(CMIOObjectID(kCMIOObjectSystemObject), 0, nil, client)
  await drainMainQueue()
}

/// Registers with the real table and no framework, so re-registering can be counted.
@MainActor private final class TableAudioProcesses: AudioProcessSystem {
  var table: [AudioObjectID] = []
  var listChanged: (@MainActor () -> Void)?
  var fails: AudioObjectID?

  func processes() -> [AudioObjectID]? { table }
  func flag(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool? { false }
  func pid(_ process: AudioObjectID) -> pid_t? { 1 }
  func listen(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope, _ handler: @escaping @MainActor () -> Void
  ) -> (() -> Void)? {
    if selector == kAudioHardwarePropertyProcessObjectList { listChanged = handler }
    return PropertyListeners.add(
      handler, register: { _ in object == fails ? kAudioHardwareUnspecifiedError : noErr },
      unregister: { _ in noErr })
  }
}

@MainActor struct AudioPropertyListenerTests {
  @Test(arguments: [false, true])
  func aRemovedListenerNeverRunsItsHandler(camera: Bool) async throws {
    var client: UnsafeMutableRawPointer?
    var removed: [UnsafeMutableRawPointer] = []
    var calls = 0
    let added = PropertyListeners.add(
      { calls += 1 },
      register: {
        client = $0
        return noErr
      },
      unregister: {
        removed.append($0)
        return noErr
      })
    let remove = try #require(added)
    let registered = try #require(client)
    let deliver = camera ? deliverCamera : deliverAudio
    await deliver(registered)
    #expect(calls == 1)
    remove()
    #expect(removed == [registered])
    await deliver(registered)
    #expect(calls == 1)
  }

  @Test func aCallbackStillOnItsWayAtRemovalIsDropped() async throws {
    var client: UnsafeMutableRawPointer?
    var calls = 0
    let added = PropertyListeners.add(
      { calls += 1 },
      register: {
        client = $0
        return noErr
      }, unregister: { _ in noErr })
    let remove = try #require(added)
    var address = AudioOutputCatalog.address(kAudioHardwarePropertyDevices)
    _ = audioPropertyListener(
      AudioObjectID(kAudioObjectSystemObject), 1, &address, try #require(client))
    remove()
    await drainMainQueue()
    #expect(calls == 0)
  }

  @Test func aFailedRegistrationLeavesNoEntry() async throws {
    var client: UnsafeMutableRawPointer?
    var calls = 0
    var removals = 0
    let before = PropertyListeners.count
    let remove = PropertyListeners.add(
      { calls += 1 },
      register: {
        client = $0
        return kAudioHardwareUnspecifiedError
      },
      unregister: { _ in
        removals += 1
        return noErr
      })
    #expect(remove == nil)
    #expect(PropertyListeners.count == before)
    await deliverAudio(try #require(client))
    #expect(calls == 0 && removals == 0)
  }

  @Test func anIDIsNeverHandedOutAgain() throws {
    var clients: [UnsafeMutableRawPointer] = []
    for _ in 0..<3 {
      let added = PropertyListeners.add(
        {},
        register: {
          clients.append($0)
          return noErr
        }, unregister: { _ in noErr })
      let remove = try #require(added)
      remove()
    }
    #expect(Set(clients).count == 3)
  }

  @Test func reregisteringLeavesOnlyTheLiveListeners() throws {
    let audio = TableAudioProcesses()
    let native = NativeMediaActivity(audio: audio)
    let before = PropertyListeners.count
    native.start(watching: .playback) {}
    for count in [3, 1, 4, 4, 2] {
      audio.table = (0..<count).map { AudioObjectID(100 + $0) }
      let changed = try #require(audio.listChanged)
      changed()
      #expect(native.listenerCount == 2 * count + 1)
      #expect(PropertyListeners.count == before + 2 * count + 1)
    }
    audio.fails = 101
    let changed = try #require(audio.listChanged)
    changed()
    // Four processes are left in the list and one of them refuses both listeners.
    audio.table = [100, 101]
    let again = try #require(audio.listChanged)
    again()
    #expect(native.listenerCount == 3)
    #expect(PropertyListeners.count == before + 3)
    native.stop()
    #expect(PropertyListeners.count == before)
  }

  @Test func theNativeListenersRegisterAndLeaveTheTable() throws {
    let system = AudioObjectID(kAudioObjectSystemObject)
    let before = PropertyListeners.count
    let added = NativeAudioProcessSystem().listen(
      system, kAudioHardwarePropertyProcessObjectList, scope: kAudioObjectPropertyScopeGlobal
    ) {}
    let remove = try #require(added)
    #expect(PropertyListeners.count == before + 1)
    remove()
    #expect(PropertyListeners.count == before)
    let native = NativeMediaActivity()
    native.start(watching: [.capture, .playback]) {}
    #expect(native.listenerCount > 0)
    #expect(PropertyListeners.count == before + native.listenerCount)
    native.stop()
    #expect(PropertyListeners.count == before)
  }
}
