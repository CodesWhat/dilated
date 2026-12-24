#if !MAS_CHANNEL
  import DilatedCore
  import Foundation
  import IOKit

  /// Reports lid changes as `IOPMrootDomain` posts them, without polling.
  @MainActor final class LidEvents {
    /// `kIOPMMessageClamshellStateChange`, which Swift doesn't import. It's
    /// `iokit_family_msg(sub_iokit_powermanagement, 0x100)`: `sys_iokit` (0x38 << 26 = 0xE0000000),
    /// `sub_iokit_powermanagement` (13 << 14 = 0x34000) and the message number 0x100.
    nonisolated static let clamshellStateChange: UInt32 = 0xE003_4100

    private let changed: @MainActor () -> Void
    private var port: IONotificationPortRef?
    private var service: io_service_t = 0
    private var notifier: io_object_t = 0

    init(changed: @escaping @MainActor () -> Void) { self.changed = changed }

    isolated deinit { stop() }

    /// Returns whether the registration worked.
    func start() -> Bool {
      guard notifier == 0 else { return true }
      service = IOServiceGetMatchingService(
        kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
      port = IONotificationPortCreate(kIOMainPortDefault)
      guard service != 0, let port else {
        stop()
        return false
      }
      IONotificationPortSetDispatchQueue(port, .main)
      // The port delivers on the main queue and `stop()` runs there too, so nothing arrives after it.
      let callback: IOServiceInterestCallback = { context, _, message, _ in
        guard message == LidEvents.clamshellStateChange, let context else { return }
        let address = UInt(bitPattern: context)
        MainActor.assumeIsolated {
          guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
          let events = Unmanaged<LidEvents>.fromOpaque(pointer).takeUnretainedValue()
          guard events.notifier != 0 else { return }
          events.changed()
        }
      }
      guard
        IOServiceAddInterestNotification(
          port, service, kIOGeneralInterest, callback, Unmanaged.passUnretained(self).toOpaque(),
          &notifier) == KERN_SUCCESS
      else {
        stop()
        return false
      }
      return true
    }

    func stop() {
      if notifier != 0 { IOObjectRelease(notifier) }
      notifier = 0
      if let port { IONotificationPortDestroy(port) }
      port = nil
      if service != 0 { IOObjectRelease(service) }
      service = 0
    }
  }

  /// Starts the screen saver when the lid goes from open to closed. macOS has no public call to lock
  /// the Mac, so the saver is what locks it, after the Lock Screen password delay.
  @MainActor final class LidCloseScreenSaver {
    /// Subscribes to lid changes. Returns the cancel closure, or nil if it couldn't subscribe.
    typealias Observe =
      @MainActor (_ changed: @escaping @MainActor () -> Void) -> (@MainActor () -> Void)?

    static let launchFailure = String(
      localized: "Couldn't start the screen saver when the lid closed. Your Mac may not be locked.")
    static let watchFailure = String(
      localized:
        "Couldn't watch the lid. Closing it won't start the screen saver, so your Mac may not be locked."
    )

    var onFailure: @MainActor (String) -> Void
    /// True while the last attempt to subscribe failed.
    private(set) var registrationFailed = false
    private let observe: Observe
    private let readLid: @MainActor () -> Bool?
    private let isRunning: @MainActor () -> Bool
    private let launch: @MainActor (_ failed: @escaping @MainActor () -> Void) -> Void
    private var cancel: (@MainActor () -> Void)?
    private var generation = UUID()
    /// The last known lid state, or nil when it hasn't been read.
    private var lidClosed: Bool?

    init(
      observe: @escaping Observe = { changed in
        let events = LidEvents(changed: changed)
        guard events.start() else { return nil }
        return { events.stop() }
      },
      readLid: @escaping @MainActor () -> Bool? = { NativeClosedLidPower.lidClosed() },
      isRunning: @escaping @MainActor () -> Bool = { ScreenSaverController.engineIsRunning() },
      launch: @escaping @MainActor (_ failed: @escaping @MainActor () -> Void) -> Void = {
        ScreenSaverController.launchEngine(failed: $0)
      },
      onFailure: @escaping @MainActor (String) -> Void = { _ in }
    ) {
      self.observe = observe
      self.readLid = readLid
      self.isRunning = isRunning
      self.launch = launch
      self.onFailure = onFailure
    }

    isolated deinit { cancel?() }

    func configure(active: Bool) {
      guard active else {
        stop()
        return
      }
      guard cancel == nil else { return }
      let generation = UUID()
      self.generation = generation
      // Subscribe before reading the baseline, so a change in between still arrives.
      guard
        let cancel = observe({ [weak self] in
          guard let self, self.generation == generation, self.cancel != nil else { return }
          self.lidChanged()
        })
      else {
        let reported = registrationFailed
        registrationFailed = true
        if !reported { onFailure(Self.watchFailure) }
        return
      }
      self.cancel = cancel
      registrationFailed = false
      lidClosed = readLid()
    }

    /// Takes a new baseline without launching. The lid can move while the Mac sleeps.
    func resync() {
      guard cancel != nil, let closed = readLid() else { return }
      lidClosed = closed
    }

    private func stop() {
      generation = UUID()
      registrationFailed = false
      lidClosed = nil
      let cancel = cancel
      self.cancel = nil
      cancel?()
    }

    private func lidChanged() {
      guard let closed = readLid() else { return }
      let wasClosed = lidClosed
      lidClosed = closed
      guard closed, wasClosed == false, !isRunning() else { return }
      launch { [weak self] in self?.onFailure(Self.launchFailure) }
    }
  }

  /// How long the Mac stays unlocked after the screen saver starts, as `sysadminctl` reports it.
  enum ScreenLockDelay: Equatable, Sendable {
    case immediate
    case seconds(Int)
    case off
    case unknown

    /// The line carries a timestamp and process ID, so only the text after "screenLock" counts.
    static func parse(_ output: String) -> ScreenLockDelay {
      if output.contains("screenLock delay is immediate") { return .immediate }
      if output.contains("screenLock is off") { return .off }
      guard let match = output.firstMatch(of: /screenLock delay is ([0-9]+) seconds?/),
        let seconds = Int(match.1)
      else { return .unknown }
      return seconds == 0 ? .immediate : .seconds(seconds)
    }

    /// Only asks for the status. It never changes the setting or passes a password.
    static func read() async -> ScreenLockDelay {
      let result = await SupervisedProcess.run(
        executable: URL(fileURLWithPath: "/usr/sbin/sysadminctl"),
        arguments: ["-screenLock", "status"], environment: [:], capture: .combined, timeout: 3)
      guard let result, !result.timedOut, result.status == 0 else { return .unknown }
      return parse(String(decoding: result.output, as: UTF8.self))
    }

    var detail: String {
      switch self {
      case .immediate: String(localized: "Your Mac locks as soon as the screen saver starts.")
      case .seconds(let seconds):
        String(
          localized:
            "Your Mac stays unlocked for \(Self.duration(seconds)) after the screen saver starts.")
      case .off:
        String(localized: "Your Mac doesn't ask for a password after the screen saver starts.")
      case .unknown: String(localized: "Couldn't read the lock delay. Check Lock Screen settings.")
      }
    }

    private static func duration(_ seconds: Int) -> String {
      let minutes = seconds >= 60 && seconds % 60 == 0
      let count = minutes ? seconds / 60 : seconds
      let number = String(count)
      if minutes {
        return count == 1
          ? String(localized: "\(number) minute") : String(localized: "\(number) minutes")
      }
      return count == 1
        ? String(localized: "\(number) second") : String(localized: "\(number) seconds")
    }
  }
#endif
