import AppKit
import Testing

@testable import DilatedUI

private let shown = DockWindowFacts(isVisible: true)
/// What AppKit reports for a window in the Dock.
private let miniaturized = DockWindowFacts(
  isVisible: false, isMiniaturized: true, canBecomeMain: false)

/// A window off screen can't become main, so this one says it can.
private final class MainCapableWindow: NSWindow {
  override var canBecomeMain: Bool { true }
}

/// Counts removals, so a released observer can be told apart from one that only ignores posts.
private final class CountingCenter: NotificationCenter, @unchecked Sendable {
  var removals = 0
  override func removeObserver(_ observer: Any) {
    removals += 1
    super.removeObserver(observer)
  }
}

/// Stands in for the app: the saved mode, the windows on screen and every policy applied.
@MainActor private final class DockFixture {
  var mode = DockIconMode.whileWindowOpen
  var windows: [DockWindowFacts] = []
  var closings: [NSWindow?] = []
  var applied: [NSApplication.ActivationPolicy] = []
  var appliedClosings: [NSWindow?] = []
  let center = CountingCenter()

  func presence() -> DockPresence {
    DockPresence(
      mode: { self.mode },
      windows: { closing in
        self.closings.append(closing)
        return self.windows
      },
      apply: { policy, closing in
        self.applied.append(policy)
        self.appliedClosings.append(closing)
      },
      notifications: center)
  }
}

@MainActor private func offscreenWindow() -> NSWindow {
  let window = NSWindow(
    contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled, .closable],
    backing: .buffered, defer: true)
  window.isReleasedWhenClosed = false
  return window
}

private let followed: [Notification.Name] = [
  NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
  NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification,
  NSWindow.willCloseNotification,
]

struct DockIconModeTests {
  static let windows: [(DockWindowFacts, counts: Bool)] = [
    (shown, true),
    (miniaturized, true),
    (.init(isVisible: false), false),
    (.init(isVisible: true, isPanel: true), false),
    (.init(isVisible: true, canBecomeMain: false), false),
    (.init(isVisible: true, isClosing: true), false),
    (.init(isVisible: false, isMiniaturized: true, isClosing: true), false),
  ]

  @Test(arguments: windows)
  func onlyARealWindowThatStaysCountsForTheDock(window: DockWindowFacts, counts: Bool) {
    #expect(window.countsForDock == counts)
    #expect(DockIconMode.never.policy(windows: [window]) == .accessory)
    #expect(DockIconMode.always.policy(windows: [window]) == .regular)
    #expect(
      DockIconMode.whileWindowOpen.policy(windows: [window]) == (counts ? .regular : .accessory))
  }

  @Test func withNoWindowOnlyAlwaysShowsInTheDock() {
    #expect(DockIconMode.never.policy(windows: []) == .accessory)
    #expect(DockIconMode.whileWindowOpen.policy(windows: []) == .accessory)
    #expect(DockIconMode.always.policy(windows: []) == .regular)
  }

  @Test func oneRealWindowAmongOthersIsEnough() {
    let panel = DockWindowFacts(isVisible: true, isPanel: true)
    #expect(DockIconMode.whileWindowOpen.policy(windows: [panel, shown]) == .regular)
  }

  @MainActor @Test func windowFactsComeFromTheWindow() {
    let window = MainCapableWindow(
      contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: true)
    #expect(DockWindowFacts(window) == DockWindowFacts(isVisible: false, canBecomeMain: true))
    #expect(DockWindowFacts(window, closing: window).isClosing)
    #expect(!DockWindowFacts(window, closing: offscreenWindow()).isClosing)
    let panel = NSPanel(
      contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
      backing: .buffered, defer: true)
    #expect(DockWindowFacts(panel).isPanel)
  }
}

@MainActor struct DockPresenceTests {
  @Test func refreshAppliesOnlyAChange() {
    let fixture = DockFixture()
    let presence = fixture.presence()
    presence.refresh()
    #expect(fixture.applied.isEmpty)
    fixture.windows = [shown]
    presence.refresh()
    presence.refresh()
    #expect(fixture.applied == [.regular])
    #expect(presence.policy == .regular)
    fixture.mode = .never
    presence.refresh()
    #expect(fixture.applied == [.regular, .accessory])
    #expect(presence.policy == .accessory)
  }

  @Test func startAppliesTheSavedModeAtOnce() {
    let fixture = DockFixture()
    fixture.mode = .always
    let presence = fixture.presence()
    presence.start()
    #expect(fixture.applied == [.regular])
  }

  @Test(arguments: followed)
  func followsAWindowChange(name: Notification.Name) {
    let fixture = DockFixture()
    let presence = fixture.presence()
    presence.start()
    let window = offscreenWindow()
    fixture.windows = [shown]
    fixture.center.post(name: name, object: window)
    #expect(fixture.applied == [.regular])
    let closing = name == NSWindow.willCloseNotification ? window : nil
    #expect(fixture.closings.count == 2)
    #expect(fixture.closings.last == .some(closing))
    #expect(fixture.appliedClosings == [closing])
    withExtendedLifetime(presence) {}
  }

  @Test func startingTwiceObservesOnce() {
    let fixture = DockFixture()
    let presence = fixture.presence()
    presence.start()
    presence.start()
    #expect(fixture.closings.count == 1)
    fixture.center.post(name: NSWindow.didBecomeKeyNotification, object: nil)
    #expect(fixture.closings.count == 2)
    withExtendedLifetime(presence) {}
  }

  @Test func releasingItStopsObserving() {
    let fixture = DockFixture()
    var presence: DockPresence? = fixture.presence()
    presence?.start()
    presence = nil
    #expect(fixture.center.removals == followed.count)
    for name in followed { fixture.center.post(name: name, object: nil) }
    #expect(fixture.closings.count == 1)
  }
}

struct DockRestorePlanTests {
  private let window = DockSurvivor(id: "window", canTakeKey: true)
  private let other = DockSurvivor(id: "other", canTakeKey: true)
  private let pill = DockSurvivor(id: "pill", canTakeKey: false)

  @Test func anActiveAppGetsItsKeyWindowBack() {
    let plan = DockRestorePlan.make(visible: [other, window], wasActive: true, key: "window")
    #expect(plan == .init(restore: ["other", "window"], activate: true, key: "window"))
  }

  @Test func anInactiveAppIsNeverActivated() {
    let plan = DockRestorePlan.make(visible: [window], wasActive: false, key: "window")
    #expect(plan == .init(restore: ["window"], activate: false, key: nil))
  }

  @Test(arguments: ["pill", "closed"])
  func aKeyWindowThatCantTakeFocusIsNotRekeyed(key: String) {
    let plan = DockRestorePlan.make(visible: [window, pill], wasActive: true, key: key)
    #expect(plan == .init(restore: ["window", "pill"], activate: true, key: nil))
  }

  @Test func nonactivatingPanelsAloneNeverTakeFocus() {
    let plan = DockRestorePlan.make(visible: [pill], wasActive: true, key: "pill")
    #expect(plan == .init(restore: ["pill"], activate: false, key: nil))
  }

  @Test func nothingLeftRestoresNothing() {
    let plan = DockRestorePlan<String>.make(visible: [], wasActive: true, key: "window")
    #expect(plan == .init(restore: [], activate: false, key: nil))
  }
}
