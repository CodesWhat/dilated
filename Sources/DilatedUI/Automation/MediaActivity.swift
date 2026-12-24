import CoreAudio
import CoreMediaIO
import DilatedCore
import Foundation

/// Supplies the camera and microphone state for "in use" conditions and says when it changes.
@MainActor protocol MediaActivitySource: AnyObject {
  /// Idempotent. `changed` runs on the main actor whenever the device list or a running state moves.
  func start(changed: @escaping () -> Void)
  func stop()
  /// `nil` when the state can't be read, which never matches.
  func read() -> MediaUsage?
}

/// Reads CoreAudio per-process input state and CoreMediaIO "running somewhere" flags. Neither needs a permission prompt
/// because nothing opens a device or touches its data.
@MainActor final class NativeMediaActivity: MediaActivitySource {
  private struct AudioListener {
    let object: AudioObjectID
    var address: AudioObjectPropertyAddress
    let block: AudioObjectPropertyListenerBlock
  }
  private struct CameraListener {
    let object: CMIOObjectID
    var address: CMIOObjectPropertyAddress
    let block: CMIOObjectPropertyListenerBlock
  }

  private var changed: (() -> Void)?
  private var audioListeners: [AudioListener] = []
  private var cameraListeners: [CameraListener] = []
  private var generation = UUID()
  /// Registered property listeners, for tests.
  var listenerCount: Int { audioListeners.count + cameraListeners.count }

  isolated deinit { stop() }

  func start(changed: @escaping () -> Void) {
    self.changed = changed
    guard audioListeners.isEmpty && cameraListeners.isEmpty else { return }
    registerAll()
  }

  func stop() {
    generation = UUID()
    removeAll()
    changed = nil
  }

  func read() -> MediaUsage? {
    guard let audio = Self.audioProcesses(), let cameras = Self.cameraDevices() else { return nil }
    return MediaUsage(audioProcesses: audio, cameras: cameras)
  }

  // MARK: Listeners

  /// Listens on both device lists, and on every device's running flag. A list change re-registers
  /// everything so devices that appear later are watched and removed ones are dropped.
  private func registerAll() {
    let generation = UUID()
    self.generation = generation
    let refresh: @MainActor () -> Void = { [weak self] in
      guard let self, self.generation == generation else { return }
      self.removeAll()
      self.registerAll()
      self.changed?()
    }
    let notify: @MainActor () -> Void = { [weak self] in
      guard let self, self.generation == generation else { return }
      self.changed?()
    }
    addAudio(
      AudioObjectID(kAudioObjectSystemObject),
      Self.audioAddress(kAudioHardwarePropertyProcessObjectList), refresh)
    for process in Self.audioProcessIDs() ?? [] {
      addAudio(process, Self.audioAddress(kAudioProcessPropertyIsRunningInput), notify)
    }
    addCamera(
      CMIOObjectID(kCMIOObjectSystemObject),
      Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices)), refresh)
    for device in Self.cameraDeviceIDs() ?? [] {
      addCamera(
        device,
        Self.cameraAddress(
          CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
          scope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
          element: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)),
        notify)
    }
  }

  private func addAudio(
    _ object: AudioObjectID, _ address: AudioObjectPropertyAddress,
    _ handler: @escaping @MainActor () -> Void
  ) {
    var address = address
    let block: AudioObjectPropertyListenerBlock = { _, _ in
      MainActor.assumeIsolated { handler() }
    }
    guard AudioObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else {
      return
    }
    audioListeners.append(AudioListener(object: object, address: address, block: block))
  }

  private func addCamera(
    _ object: CMIOObjectID, _ address: CMIOObjectPropertyAddress,
    _ handler: @escaping @MainActor () -> Void
  ) {
    var address = address
    let block: CMIOObjectPropertyListenerBlock = { _, _ in
      MainActor.assumeIsolated { handler() }
    }
    guard CMIOObjectAddPropertyListenerBlock(object, &address, .main, block) == noErr else {
      return
    }
    cameraListeners.append(CameraListener(object: object, address: address, block: block))
  }

  private func removeAll() {
    for var listener in audioListeners {
      _ = AudioObjectRemovePropertyListenerBlock(
        listener.object, &listener.address, .main, listener.block)
    }
    for var listener in cameraListeners {
      _ = CMIOObjectRemovePropertyListenerBlock(
        listener.object, &listener.address, .main, listener.block)
    }
    audioListeners = []
    cameraListeners = []
  }

  // MARK: CoreAudio

  private static func audioAddress(
    _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
  ) -> AudioObjectPropertyAddress {
    .init(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
  }

  private static func audioProcessIDs() -> [AudioObjectID]? {
    var address = audioAddress(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    let system = AudioObjectID(kAudioObjectSystemObject)
    guard AudioObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
      return nil
    }
    guard size > 0 else { return [] }
    var processes = [AudioObjectID](
      repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    guard AudioObjectGetPropertyData(system, &address, 0, nil, &size, &processes) == noErr
    else { return nil }
    return Array(processes.prefix(Int(size) / MemoryLayout<AudioObjectID>.size))
  }

  /// `nil` when the flag can't be read.
  private static func audioFlag(
    _ process: AudioObjectID, _ selector: AudioObjectPropertySelector
  ) -> Bool? {
    var address = audioAddress(selector)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value != 0
  }

  static func audioProcesses() -> [MediaProcessSnapshot]? {
    var address = audioAddress(kAudioHardwarePropertyProcessObjectList)
    var size: UInt32 = 0
    guard
      AudioObjectGetPropertyDataSize(
        AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr
    else { return nil }
    guard let processes = audioProcessIDs() else {
      return [.init(isRunningInput: false, isRunningOutput: false, inputUnreadable: true)]
    }
    return processes.map {
      let input = audioFlag($0, kAudioProcessPropertyIsRunningInput)
      return MediaProcessSnapshot(
        isRunningInput: input == true,
        isRunningOutput: audioFlag($0, kAudioProcessPropertyIsRunningOutput) == true,
        inputUnreadable: input == nil)
    }
  }

  // MARK: CoreMediaIO

  private static func cameraAddress(
    _ selector: CMIOObjectPropertySelector,
    scope: CMIOObjectPropertyScope = CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
    element: CMIOObjectPropertyElement = CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain)
  ) -> CMIOObjectPropertyAddress {
    .init(mSelector: selector, mScope: scope, mElement: element)
  }

  private static func cameraDeviceIDs() -> [CMIOObjectID]? {
    var address = cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
    var size: UInt32 = 0
    let system = CMIOObjectID(kCMIOObjectSystemObject)
    guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr else {
      return nil
    }
    guard size > 0 else { return [] }
    var devices = [CMIOObjectID](
      repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
    var used: UInt32 = 0
    guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr
    else { return nil }
    return Array(devices.prefix(Int(used) / MemoryLayout<CMIOObjectID>.size))
  }

  /// `nil` when the flag can't be read.
  private static func cameraRunning(_ device: CMIOObjectID) -> Bool? {
    var address = cameraAddress(
      CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
      scope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
      element: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard))
    var value: UInt32 = 0
    var used: UInt32 = 0
    guard
      CMIOObjectGetPropertyData(
        device, &address, 0, nil, UInt32(MemoryLayout<UInt32>.size), &used, &value) == noErr
    else { return nil }
    return value != 0
  }

  static func cameraDevices() -> [MediaDeviceSnapshot]? {
    guard let devices = cameraDeviceIDs() else {
      return [.init(isRunning: false, unreadable: true)]
    }
    return devices.map {
      let running = cameraRunning($0)
      return MediaDeviceSnapshot(isRunning: running == true, unreadable: running == nil)
    }
  }
}
