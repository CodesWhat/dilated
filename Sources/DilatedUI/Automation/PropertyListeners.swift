import CoreAudio
import CoreMediaIO
import Foundation

/// CoreAudio and CoreMediaIO property listeners registered with C functions, which can be removed again.
/// The block variants can't be from Swift: each call bridges the closure to a new block object, so removal
/// reports success and leaves the listener in place.
///
/// A callback arrives on a framework thread and can still be running when removal returns, so its client
/// data is an ID that's never reused, looked up on the main actor, rather than a pointer to an object.
@MainActor enum PropertyListeners {
  private static var handlers: [Int: @MainActor () -> Void] = [:]
  private static var lastID = 0
  /// Listeners in the table, for tests.
  static var count: Int { handlers.count }

  /// Runs `handler` on the main actor for each callback made with the client data passed to `register`.
  /// Returns a closure that removes the listener, or `nil` when it couldn't be added.
  static func add(
    _ handler: @escaping @MainActor () -> Void,
    register: (UnsafeMutableRawPointer) -> OSStatus,
    unregister: @escaping @MainActor (UnsafeMutableRawPointer) -> OSStatus
  ) -> (() -> Void)? {
    lastID += 1
    let id = lastID
    guard let client = UnsafeMutableRawPointer(bitPattern: id) else { return nil }
    handlers[id] = handler
    guard register(client) == noErr else {
      handlers[id] = nil
      return nil
    }
    return {
      handlers[id] = nil
      _ = unregister(client)
    }
  }

  static func registerAudio(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
    _ client: UnsafeMutableRawPointer
  ) -> OSStatus {
    var address = AudioOutputCatalog.address(selector, scope: scope)
    return AudioObjectAddPropertyListener(object, &address, audioPropertyListener, client)
  }

  static func unregisterAudio(
    _ object: AudioObjectID, _ selector: AudioObjectPropertySelector,
    scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
    _ client: UnsafeMutableRawPointer
  ) -> OSStatus {
    var address = AudioOutputCatalog.address(selector, scope: scope)
    return AudioObjectRemovePropertyListener(object, &address, audioPropertyListener, client)
  }

  static func camera(
    _ object: CMIOObjectID, _ address: CMIOObjectPropertyAddress,
    _ handler: @escaping @MainActor () -> Void
  ) -> (() -> Void)? {
    var address = address
    return add(
      handler,
      register: { CMIOObjectAddPropertyListener(object, &address, cameraPropertyListener, $0) },
      unregister: { CMIOObjectRemovePropertyListener(object, &address, cameraPropertyListener, $0) }
    )
  }

  fileprivate static func run(_ id: Int) { handlers[id]?() }
}

// File scope keeps these off the main actor, which the frameworks don't call them on.
let audioPropertyListener: AudioObjectPropertyListenerProc = { _, _, _, client in
  deliver(client)
  return noErr
}

let cameraPropertyListener: CMIOObjectPropertyListenerProc = { _, _, _, client in
  deliver(client)
  return noErr
}

private func deliver(_ client: UnsafeMutableRawPointer?) {
  let id = Int(bitPattern: client)
  DispatchQueue.main.async { MainActor.assumeIsolated { PropertyListeners.run(id) } }
}
