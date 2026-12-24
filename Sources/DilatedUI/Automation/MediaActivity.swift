import CoreAudio
import CoreMediaIO
import DilatedCore
import Foundation

/// Which media state the enabled rules ask about.
struct MediaWatch: OptionSet, Equatable {
  let rawValue: Int
  /// Camera and microphone use.
  static let capture = MediaWatch(rawValue: 1)
  /// Audio output from other apps.
  static let playback = MediaWatch(rawValue: 2)
}

/// Supplies the camera, microphone and audio output state for trigger conditions and says when it changes.
@MainActor protocol MediaActivitySource: AnyObject {
  /// Idempotent for the same `watching`. `changed` runs on the main actor when a watched state may have moved.
  func start(watching: MediaWatch, changed: @escaping () -> Void)
  func stop()
  /// `nil` when the state can't be read, which never matches.
  func read() -> MediaUsage?
}

/// The CoreAudio process objects, so tests can stand in for them.
@MainActor protocol AudioProcessSystem {
  /// `nil` when the process list can't be read.
  func processes() -> [AudioObjectID]?
  /// `nil` when the flag can't be read.
  func flag(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool?
  func pid(_ process: AudioObjectID) -> pid_t?
  /// Runs `handler` on the main actor when the property changes. Returns a closure that removes the
  /// listener, or `nil` when it couldn't be added.
  func listen(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope, _ handler: @escaping @MainActor () -> Void
  ) -> (() -> Void)?
}

struct NativeAudioProcessSystem: AudioProcessSystem {
  private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress
  {
    .init(
      mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
      mElement: kAudioObjectPropertyElementMain)
  }

  func processes() -> [AudioObjectID]? {
    var address = Self.address(kAudioHardwarePropertyProcessObjectList)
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

  func flag(_ process: AudioObjectID, _ selector: AudioObjectPropertySelector) -> Bool? {
    var address = Self.address(selector)
    var value: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value != 0
  }

  func pid(_ process: AudioObjectID) -> pid_t? {
    var address = Self.address(kAudioProcessPropertyPID)
    var value: pid_t = 0
    var size = UInt32(MemoryLayout<pid_t>.size)
    guard AudioObjectGetPropertyData(process, &address, 0, nil, &size, &value) == noErr else {
      return nil
    }
    return value
  }

  func listen(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope, _ handler: @escaping @MainActor () -> Void
  ) -> (() -> Void)? {
    PropertyListeners.add(
      handler,
      register: { PropertyListeners.registerAudio(object, selector, scope: scope, $0) },
      unregister: { PropertyListeners.unregisterAudio(object, selector, scope: scope, $0) })
  }
}

/// Reads CoreAudio per-process input and output state and CoreMediaIO "running somewhere" flags. None needs a
/// permission prompt because nothing opens a device or touches its data.
@MainActor final class NativeMediaActivity: MediaActivitySource {
  private let audio: any AudioProcessSystem
  private var changed: (() -> Void)?
  private var watching: MediaWatch = []
  /// Closures that remove the listeners.
  private var audioListeners: [() -> Void] = []
  private var cameraListeners: [() -> Void] = []
  private var generation = UUID()
  /// The "is audio playing" and "is the microphone in use" answers the owner last saw, so process
  /// notifications that move neither stay quiet.
  private var lastPlaying: Bool?
  private var lastMicrophone: Bool?
  /// Registered property listeners, for tests.
  var listenerCount: Int { audioListeners.count + cameraListeners.count }

  init(audio: any AudioProcessSystem = NativeAudioProcessSystem()) {
    self.audio = audio
  }

  isolated deinit { stop() }

  func start(watching: MediaWatch, changed: @escaping () -> Void) {
    self.changed = changed
    guard watching != self.watching || listenerCount == 0 else { return }
    removeAll()
    self.watching = watching
    registerAll()
  }

  func stop() {
    generation = UUID()
    removeAll()
    watching = []
    changed = nil
  }

  /// State nothing is watching is reported as unknown rather than read.
  func read() -> MediaUsage? {
    var cameras: [MediaDeviceSnapshot] = []
    if watching.contains(.capture) {
      guard let devices = Self.cameraDevices() else { return nil }
      cameras = devices
    }
    var usage = MediaUsage(audioProcesses: audioProcesses(), cameras: cameras)
    if !watching.contains(.capture) {
      usage.cameraUnknown = true
      usage.microphoneUnknown = true
    }
    if watching.contains(.capture) { lastMicrophone = Self.microphoneState(usage) }
    if watching.contains(.playback) {
      lastPlaying = usage.audioPlayingState
    } else {
      usage.audioPlayingUnknown = true
    }
    return usage
  }

  // MARK: Listeners

  /// Listens on the device lists and on the process and camera activity the watched state needs. A
  /// list change re-registers everything so devices that appear later are watched and removed ones are
  /// dropped.
  ///
  /// macOS never notifies for a process's `IsRunningInput` or `IsRunningOutput`, so those are only
  /// read. It does notify for `IsRunning` when a process starts or stops audio I/O, and for `Devices`
  /// in a direction's scope, which also covers a process already busy in the other direction.
  private func registerAll() {
    let generation = UUID()
    self.generation = generation
    let processListChanged: @MainActor () -> Void = { [weak self] in
      guard let self, self.generation == generation else { return }
      let playing = self.lastPlaying
      let microphone = self.lastMicrophone
      self.removeAll()
      self.registerAll()
      // The process list moves often, so it only reports a new answer.
      if self.lastPlaying != playing || self.lastMicrophone != microphone { self.changed?() }
    }
    let cameraListChanged: @MainActor () -> Void = { [weak self] in
      guard let self, self.generation == generation else { return }
      self.removeAll()
      self.registerAll()
      self.changed?()
    }
    let camera: @MainActor () -> Void = { [weak self] in
      guard let self, self.generation == generation else { return }
      self.changed?()
    }
    // These arrive for either direction and more than once, so only a new answer is reported.
    let process: @MainActor () -> Void = { [weak self] in
      guard let self, self.generation == generation, self.updateAudioAnswers() else { return }
      self.changed?()
    }
    addAudio(
      AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyProcessObjectList,
      processListChanged)
    for object in otherProcesses() ?? [] {
      addAudio(object, kAudioProcessPropertyIsRunning, process)
      if watching.contains(.capture) {
        addAudio(
          object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeInput, process)
      }
      if watching.contains(.playback) {
        addAudio(
          object, kAudioProcessPropertyDevices, scope: kAudioObjectPropertyScopeOutput, process)
      }
    }
    // Read after the listeners are in place so no change falls between the two.
    _ = updateAudioAnswers()
    guard watching.contains(.capture) else { return }
    addCamera(
      CMIOObjectID(kCMIOObjectSystemObject),
      Self.cameraAddress(CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices)),
      cameraListChanged)
    for device in Self.cameraDeviceIDs() ?? [] {
      addCamera(
        device,
        Self.cameraAddress(
          CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
          scope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeWildcard),
          element: CMIOObjectPropertyElement(kCMIOObjectPropertyElementWildcard)),
        camera)
    }
  }

  private func addAudio(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
    _ handler: @escaping @MainActor () -> Void
  ) {
    if let remove = audio.listen(object, selector, scope: scope, handler) {
      audioListeners.append(remove)
    }
  }

  private func addCamera(
    _ object: CMIOObjectID, _ address: CMIOObjectPropertyAddress,
    _ handler: @escaping @MainActor () -> Void
  ) {
    if let remove = PropertyListeners.camera(object, address, handler) {
      cameraListeners.append(remove)
    }
  }

  private func removeAll() {
    for remove in audioListeners + cameraListeners { remove() }
    audioListeners = []
    cameraListeners = []
  }

  // MARK: CoreAudio

  /// Every audio process except Dilated, so its own sounds never count. `nil` when the list can't be read.
  private func otherProcesses() -> [AudioObjectID]? {
    audio.processes().map { $0.filter { audio.pid($0) != getpid() } }
  }

  private func audioProcesses() -> [MediaProcessSnapshot] {
    guard let processes = otherProcesses() else {
      return [
        .init(
          isRunningInput: false, isRunningOutput: false, inputUnreadable: true,
          outputUnreadable: true)
      ]
    }
    return processes.map {
      let input = audio.flag($0, kAudioProcessPropertyIsRunningInput)
      let output = audio.flag($0, kAudioProcessPropertyIsRunningOutput)
      // Without a PID, running output could be Dilated's own.
      let unowned = output != false && audio.pid($0) == nil
      return MediaProcessSnapshot(
        isRunningInput: input == true,
        isRunningOutput: output == true && !unowned,
        inputUnreadable: input == nil,
        outputUnreadable: output == nil || unowned)
    }
  }

  /// Re-reads the watched audio answers and says whether either one moved.
  private func updateAudioAnswers() -> Bool {
    let usage = MediaUsage(audioProcesses: audioProcesses(), cameras: [])
    var moved = false
    if watching.contains(.capture) {
      let microphone = Self.microphoneState(usage)
      moved = microphone != lastMicrophone
      lastMicrophone = microphone
    }
    if watching.contains(.playback) {
      moved = moved || usage.audioPlayingState != lastPlaying
      lastPlaying = usage.audioPlayingState
    }
    return moved
  }

  /// `nil` when no process is seen recording but part of the read failed.
  private static func microphoneState(_ usage: MediaUsage) -> Bool? {
    usage.microphoneInUse ? true : usage.microphoneUnknown ? nil : false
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
