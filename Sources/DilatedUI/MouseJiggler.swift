#if !MAS_CHANNEL
  import AppKit
  import CoreGraphics

  @MainActor final class MouseJiggler {
    private static let idleInterval: TimeInterval = 60
    private let hasPermission: () -> Bool
    private let requestPermission: () -> Bool
    private let idleSeconds: () -> TimeInterval?
    private let uptime: () -> TimeInterval
    private let mouseButtons: () -> Int
    private let cursor: () -> CGPoint?
    private let displayBounds: (CGPoint) -> CGRect?
    private let postMove: (CGPoint, CGPoint) -> Bool
    private var enabled = false
    private var lastMove: TimeInterval?

    init(
      hasPermission: @escaping () -> Bool = { CGPreflightPostEventAccess() },
      requestPermission: @escaping () -> Bool = { CGRequestPostEventAccess() },
      idleSeconds: @escaping () -> TimeInterval? = { NativeActivityInputs.idleSeconds() },
      uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
      mouseButtons: @escaping () -> Int = { NSEvent.pressedMouseButtons },
      cursor: @escaping () -> CGPoint? = { CGEvent(source: nil)?.location },
      displayBounds: @escaping (CGPoint) -> CGRect? = { MouseJiggler.bounds(at: $0) },
      postMove: @escaping (CGPoint, CGPoint) -> Bool = { MouseJiggler.postMove(from: $0, via: $1) }
    ) {
      self.hasPermission = hasPermission
      self.requestPermission = requestPermission
      self.idleSeconds = idleSeconds
      self.uptime = uptime
      self.mouseButtons = mouseButtons
      self.cursor = cursor
      self.displayBounds = displayBounds
      self.postMove = postMove
    }

    func enable() -> Bool {
      enabled = hasPermission() || requestPermission()
      return enabled
    }

    func disable() {
      enabled = false
      lastMove = nil
    }

    func tick() -> Bool {
      guard enabled else { return false }
      guard hasPermission() else {
        disable()
        return false
      }
      let now = uptime()
      guard lastMove.map({ now - $0 >= Self.idleInterval }) ?? true,
        mouseButtons() == 0, let origin = cursor(), origin.x.isFinite, origin.y.isFinite,
        let bounds = displayBounds(origin), bounds.contains(origin),
        let idle = idleSeconds(), idle.isFinite, idle >= Self.idleInterval
      else { return true }

      let right = CGPoint(x: origin.x + 1, y: origin.y)
      let left = CGPoint(x: origin.x - 1, y: origin.y)
      guard let destination = [right, left].first(where: bounds.contains),
        mouseButtons() == 0, cursor() == origin,
        let idle = idleSeconds(), idle.isFinite, idle >= Self.idleInterval
      else { return true }

      if postMove(origin, destination) { lastMove = now }
      return true
    }

    private static func bounds(at point: CGPoint) -> CGRect? {
      var display: CGDirectDisplayID = 0
      var count: UInt32 = 0
      guard CGGetDisplaysWithPoint(point, 1, &display, &count) == .success, count > 0
      else { return nil }
      return CGDisplayBounds(display)
    }

    private static func postMove(from origin: CGPoint, via destination: CGPoint) -> Bool {
      guard let source = CGEventSource(stateID: .hidSystemState),
        let move = CGEvent(
          mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: destination,
          mouseButton: .left),
        let restore = CGEvent(
          mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: origin,
          mouseButton: .left)
      else { return false }
      source.localEventsSuppressionInterval = 0
      move.post(tap: .cghidEventTap)
      restore.post(tap: .cghidEventTap)
      return true
    }
  }
#endif
