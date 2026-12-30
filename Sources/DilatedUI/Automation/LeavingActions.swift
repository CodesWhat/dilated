import DilatedControl
import DilatedCore
import Foundation
import IOKit

/// Carries out a "When holds finish" action. `failed` is for the screen saver, which only says it
/// couldn't start after the call has returned.
public typealias LeavingRequest =
  @MainActor (LeavingAction, _ failed: @escaping @MainActor () -> Void) throws -> Void

/// The real actions other than sleep, which goes through `AppModel`'s `requestSleep`.
@MainActor struct NativeLeavingActions {
  var saverRunning: () -> Bool = { ScreenSaverController.engineIsRunning() }
  var startSaver: (_ failed: @escaping @MainActor () -> Void) -> Void = {
    ScreenSaverController.launchEngine(failed: $0)
  }
  var displayOff: () throws -> Void = { try DisplayIdleRequest().send() }
  var lockScreen: () throws -> Void = { try ScreenLockCall.lock(ScreenLockCall.resolve()) }

  func perform(_ action: LeavingAction, failed: @escaping @MainActor () -> Void) throws {
    switch action {
    case .sleep: break
    case .screenSaver: if !saverRunning() { startSaver(failed) }
    case .displayOff: try displayOff()
    case .lock:
      try lockScreen()
    }
  }
}

/// Asks the display wrangler to idle the display. The App Sandbox profile allows setting exactly
/// this property on this class.
struct DisplayIdleRequest {
  var find: () -> io_service_t = {
    IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IODisplayWrangler"))
  }
  var set: (io_service_t) -> kern_return_t = {
    IORegistryEntrySetCFProperty($0, "IORequestIdle" as CFString, kCFBooleanTrue)
  }
  var release: (io_service_t) -> Void = { _ = IOObjectRelease($0) }

  func send() throws {
    let wrangler = find()
    guard wrangler != 0 else {
      throw InputError(String(localized: "macOS has no display to turn off."))
    }
    defer { release(wrangler) }
    let status = set(wrangler)
    guard status == KERN_SUCCESS else {
      throw InputError(
        String(localized: "macOS refused to turn off the display (\(String(status)))."))
    }
  }
}

/// The private call behind Lock Screen. It's looked up at run time so nothing links against it.
enum ScreenLockCall {
  typealias Function = @convention(c) () -> Int32
  static let framework =
    "/System/Library/PrivateFrameworks/login.framework/Versions/Current/login"
  static let symbol = "SACLockScreenImmediate"

  static func resolve(framework: String = framework, symbol: String = symbol) -> Function? {
    guard let handle = dlopen(framework, RTLD_LAZY), let pointer = dlsym(handle, symbol) else {
      return nil
    }
    return unsafeBitCast(pointer, to: Function.self)
  }

  static func lock(_ function: Function?) throws {
    guard let function else {
      throw InputError(
        String(
          localized:
            "Dilated can't lock the screen on this version of macOS. Press Control-Command-Q to lock it."
        ))
    }
    let status = function()
    guard status == 0 else {
      throw InputError(
        String(
          localized:
            "Dilated couldn't lock the screen (error \(String(status))). Press Control-Command-Q to lock it."
        ))
    }
  }
}
