#if !MAS_CHANNEL
  import CoreGraphics
  import Foundation
  import Testing

  @testable import DilatedUI

  @MainActor private final class JigglerFixture {
    var allowed = true
    var requests = 0
    var idle: TimeInterval? = 60
    var uptime: TimeInterval = 100
    var pressed = 0
    var cursor = CGPoint(x: 20, y: 40)
    var lastCursor: CGPoint?
    var cursorReads = 0
    var moves: [(from: CGPoint, via: CGPoint)] = []
    lazy var jiggler = MouseJiggler(
      hasPermission: { [unowned self] in allowed },
      requestPermission: { [unowned self] in
        requests += 1
        return false
      },
      idleSeconds: { [unowned self] in idle },
      uptime: { [unowned self] in uptime },
      mouseButtons: { [unowned self] in pressed },
      cursor: { [unowned self] in
        cursorReads += 1
        return cursorReads == 1 ? cursor : lastCursor ?? cursor
      },
      displayBounds: { _ in CGRect(x: 0, y: 0, width: 100, height: 80) },
      postMove: { [unowned self] from, via in
        moves.append((from, via))
        return true
      })
  }

  @MainActor struct MouseJigglerTests {
    @Test func permissionRequestNeedsExplicitEnable() {
      let fixture = JigglerFixture()
      fixture.allowed = false
      #expect(!fixture.jiggler.tick())
      #expect(fixture.requests == 0)
      #expect(!fixture.jiggler.enable())
      #expect(fixture.requests == 1)
      #expect(!fixture.jiggler.tick())
      #expect(fixture.requests == 1)
      #expect(fixture.moves.isEmpty)
    }

    @Test func idleThresholdAndRateLimit() throws {
      let fixture = JigglerFixture()
      #expect(fixture.jiggler.enable())
      #expect(fixture.requests == 0)
      fixture.idle = 59.9
      #expect(fixture.jiggler.tick())
      #expect(fixture.moves.isEmpty)
      fixture.idle = 60
      #expect(fixture.jiggler.tick())
      let first = try #require(fixture.moves.first)
      #expect(first.from == fixture.cursor)
      #expect(first.via == CGPoint(x: fixture.cursor.x + 1, y: fixture.cursor.y))
      fixture.uptime += 59
      #expect(fixture.jiggler.tick())
      #expect(fixture.moves.count == 1)
      fixture.uptime += 1
      #expect(fixture.jiggler.tick())
      #expect(fixture.moves.count == 2)
    }

    @Test func avoidsDraggingChangedCursorAndUnavailableReadings() {
      let fixture = JigglerFixture()
      #expect(fixture.jiggler.enable())
      fixture.pressed = 1
      #expect(fixture.jiggler.tick())
      fixture.pressed = 0
      fixture.idle = nil
      #expect(fixture.jiggler.tick())
      fixture.idle = .infinity
      #expect(fixture.jiggler.tick())
      fixture.idle = 60
      fixture.cursor = CGPoint(x: -1, y: 40)
      #expect(fixture.jiggler.tick())
      fixture.cursor = CGPoint(x: 10, y: 40)
      fixture.cursorReads = 0
      fixture.lastCursor = CGPoint(x: 10, y: 41)
      #expect(fixture.jiggler.tick())
      #expect(fixture.moves.isEmpty)
    }

    @Test func staysOnDisplayAndStopsAfterDisableOrRevocation() throws {
      let fixture = JigglerFixture()
      #expect(fixture.jiggler.enable())
      fixture.cursor = CGPoint(x: 99, y: 40)
      #expect(fixture.jiggler.tick())
      let first = try #require(fixture.moves.first)
      #expect(first.via == CGPoint(x: 98, y: 40))
      fixture.jiggler.disable()
      #expect(!fixture.jiggler.tick())
      #expect(fixture.jiggler.enable())
      fixture.allowed = false
      #expect(!fixture.jiggler.tick())
      fixture.allowed = true
      #expect(!fixture.jiggler.tick())
      #expect(fixture.requests == 0)
      #expect(fixture.moves.count == 1)
    }
  }
#endif
