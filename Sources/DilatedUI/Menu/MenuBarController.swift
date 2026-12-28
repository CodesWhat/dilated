// Status-item interaction and template image caching adapted from CodesWhat/Mouthtype, Scott Benson, MIT.
import AppKit
import DilatedCore

@MainActor final class MenuBarController: NSObject, NSMenuDelegate {
  typealias TimerFactory =
    @MainActor (TimeInterval, Bool, @escaping @MainActor @Sendable () -> Bool) -> Timer
  private let makeTimer: TimerFactory
  let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
  private let model: AppModel
  private let openSettings: () -> Void
  private let openAbout: () -> Void
  private let openInspector: () -> Void
  private let openTriggers: () -> Void
  private let presentMenu: @MainActor (NSStatusItem) -> Void
  private var wasAwake = false
  private let uptime: @MainActor () -> TimeInterval
  private var began: TimeInterval
  private var eyeMotionBegan: TimeInterval
  private struct TitleKey: Equatable {
    var countdown: String
    var attention: Bool
    var pointSize: CGFloat
  }
  private var lastTitleKey: TitleKey?
  private var lastAlpha: CGFloat?
  private var lastDescription: String?
  private var burst: Timer?
  private var microMotion: Timer?
  private var cache: [String: NSImage] = [:]
  private var lastFrame = ""
  private var lastGlyphIdentity: String?
  private var lastMotion: Motion?
  // Cached so the animation ticks don't read NSWorkspace; displayOptionsDidChange() refreshes it.
  private var reducedMotion: Bool
  private let readReduceMotion: @MainActor () -> Bool
  private var appliedReducedMotion = false
  private var screenAsleep = false
  private var screenObservers: [NSObjectProtocol] = []
  private var appObservers: [NSObjectProtocol] = []
  private let screenCenter: NotificationCenter
  private let appCenter: NotificationCenter
  private let displayAsleep: @MainActor () -> Bool
  private let hasScreens: @MainActor () -> Bool
  private weak var openMenu: NSMenu?
  // Strongly owns the presented menu (and so its MenuCommand targets, which items only hold weakly)
  // until AppKit has dispatched the chosen item's action after menuDidClose.
  private var presentedMenu: NSMenu?
  private var menuGeneration = 0

  init(
    model: AppModel, openSettings: @escaping () -> Void, openAbout: @escaping () -> Void = {},
    openInspector: @escaping () -> Void = {}, openTriggers: @escaping () -> Void = {},
    presentMenu: @escaping @MainActor (NSStatusItem) -> Void = { $0.button?.performClick(nil) },
    makeTimer: @escaping TimerFactory = { interval, repeats, fire in
      let timer = Timer(timeInterval: interval, repeats: repeats) { timer in
        let keepRunning = MainActor.assumeIsolated { fire() }
        if !keepRunning { timer.invalidate() }
      }
      timer.tolerance = min(1, interval / 5)
      RunLoop.main.add(timer, forMode: .common)
      return timer
    },
    screenCenter: NotificationCenter = NSWorkspace.shared.notificationCenter,
    appCenter: NotificationCenter = .default,
    displayAsleep: @escaping @MainActor () -> Bool = { CGDisplayIsAsleep(CGMainDisplayID()) != 0 },
    hasScreens: @escaping @MainActor () -> Bool = { !NSScreen.screens.isEmpty },
    uptime: @escaping @MainActor () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
    reduceMotion: @escaping @MainActor () -> Bool = {
      NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    }
  ) {
    self.model = model
    self.openSettings = openSettings
    self.openAbout = openAbout
    self.openInspector = openInspector
    self.openTriggers = openTriggers
    self.presentMenu = presentMenu
    self.makeTimer = makeTimer
    self.screenCenter = screenCenter
    self.appCenter = appCenter
    self.displayAsleep = displayAsleep
    self.hasScreens = hasScreens
    self.uptime = uptime
    began = uptime()
    eyeMotionBegan = began
    readReduceMotion = reduceMotion
    reducedMotion = reduceMotion()
    super.init()
    screenObservers = [
      screenCenter.addObserver(
        forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: nil
      ) { [weak self] _ in MainActor.assumeIsolated { self?.screensDidSleep() } },
      screenCenter.addObserver(
        forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: nil
      ) { [weak self] _ in MainActor.assumeIsolated { self?.screensDidWake() } },
      // The screens-did-wake notification can go missing, so a system wake clears the flag too.
      screenCenter.addObserver(
        forName: NSWorkspace.didWakeNotification, object: nil, queue: nil
      ) { [weak self] _ in MainActor.assumeIsolated { self?.wakeIfDisplayAwake() } },
    ]
    appObservers = [
      appCenter.addObserver(
        forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: nil
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          guard self?.hasScreens() == true else { return }
          self?.wakeIfDisplayAwake()
        }
      }
    ]
    statusItem.button?.target = self
    statusItem.button?.action = #selector(clicked)
    statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
    statusItem.button?.setAccessibilityLabel("Dilated")  // not localized: product name
    refresh()
  }
  @objc private func clicked() {
    let right = NSApp.currentEvent?.type == .rightMouseUp
    if right != model.settings.swapClicks {
      model.toggle()
      refresh()
      return
    }
    showMenu()
  }
  func showMenu() {
    guard statusItem.button != nil else { return }
    let menu = AwakeMenu.make(
      model: model, openSettings: openSettings, openAbout: openAbout, openInspector: openInspector,
      openTriggers: openTriggers)
    menu.delegate = self
    menuGeneration += 1
    presentedMenu = menu
    statusItem.menu = menu
    presentMenu(statusItem)
  }
  /// Re-reads the system Reduce Motion setting, then applies it.
  func displayOptionsDidChange() {
    reducedMotion = readReduceMotion()
    refresh()
  }
  private func screensDidSleep() {
    screenAsleep = true
    stopAnimation()
  }
  private func screensDidWake() {
    guard screenAsleep else { return }
    screenAsleep = false
    began = uptime()
    startAnimation()
    updateImage()
  }
  /// Resumes after a wake signal other than `screensDidWake`, unless the display is still asleep.
  private func wakeIfDisplayAwake() {
    guard screenAsleep, !displayAsleep() else { return }
    screensDidWake()
  }
  private func stopAnimation() {
    burst?.invalidate()
    burst = nil
    microMotion?.invalidate()
    microMotion = nil
  }
  private func startAnimation() {
    stopAnimation()
    // A wake the notifications missed leaves the flag set, so a starting hold checks the display itself.
    if screenAsleep, !displayAsleep() { screenAsleep = false }
    guard !screenAsleep, !model.engine.holds.isEmpty, !model.settings.useCustomGlyph,
      model.settings.glyph.animates(motion: model.settings.motion, reduceMotion: reducedMotion)
    else { return }
    animateBurst()
    let period: TimeInterval =
      switch model.settings.glyph {
      case .can: 8
      case .spiralEyes: model.settings.motion == .subtle ? 12 : 6
      default: model.settings.motion == .subtle ? 10 : 5
      }
    microMotion = makeTimer(period, true) { [weak self] in
      guard let self else { return false }
      self.animateBurst()
      return true
    }
  }
  func refresh() {
    // A missed screensDidWake leaves the flag set; the maintenance tick lands here, so check the display.
    wakeIfDisplayAwake()
    if let openMenu { AwakeMenu.refreshStatus(in: openMenu, model: model) }
    let awake = !model.engine.holds.isEmpty
    if lastGlyphIdentity != model.glyphSelectionID {
      cache.removeAll(keepingCapacity: true)
      lastFrame = ""
    }
    if awake != wasAwake || lastGlyphIdentity != model.glyphSelectionID
      || lastMotion != model.settings.motion
      || appliedReducedMotion != reducedMotion
    {
      wasAwake = awake
      lastGlyphIdentity = model.glyphSelectionID
      lastMotion = model.settings.motion
      appliedReducedMotion = reducedMotion
      began = uptime()
      startAnimation()
    }
    updateImage()
    let countdown = model.settings.countdown && awake ? " " + countdownText : ""
    let attention = model.attention != nil
    let pointSize = model.settings.countdownTextSize.pointSize
    let titleKey = TitleKey(countdown: countdown, attention: attention, pointSize: pointSize)
    // The 1s model tick calls this too. An unchanged title isn't rewritten, so an indefinite
    // hold doesn't relayout the status item every second.
    if titleKey != lastTitleKey {
      let title = NSMutableAttributedString(string: "")
      if attention {
        title.append(
          NSAttributedString(
            string: " !",
            attributes: [
              .foregroundColor: DesignPalette.NS.orange,
              .font: NSFont.systemFont(ofSize: 12, weight: .bold),
            ]))
      }
      title.append(NSAttributedString(string: countdown))
      statusItem.button?.attributedTitle = title
      statusItem.button?.font = .monospacedDigitSystemFont(ofSize: pointSize, weight: .regular)
      lastTitleKey = titleKey
    }
    let dimIdle =
      model.settings.useCustomGlyph
      ? model.settings.customGlyphDimIdle : model.settings.lowOpacityIdle
    let alpha: CGFloat = !awake && dimIdle ? 0.5 : 1
    if alpha != lastAlpha {
      statusItem.button?.alphaValue = alpha
      lastAlpha = alpha
    }
    let description =
      String(localized: "Dilated: \(model.statusText)")
      + (model.closedLid.active && !model.closedLidEndingSoon
        ? String(localized: ". Closed lid is on.") : "")
      + (model.attention.map { ". \($0)" } ?? "")
    if description != lastDescription {
      statusItem.button?.toolTip = description
      statusItem.button?.setAccessibilityLabel(description)
      lastDescription = description
    }
  }
  /// ∞ when there's no end to count down to, including a deadline that gets renewed.
  private var countdownText: String {
    switch AwakeHeadline(holds: model.engine.holds) {
    case .asleep: ""
    case .indefinite: "∞"
    case .until(let end):
      model.settings.countdownFormat.remaining(
        until: end, now: model.now, seconds: model.settings.countdownSeconds,
        hourCycle: model.settings.countdownHourCycle)
    }
  }
  func menuWillOpen(_ menu: NSMenu) { openMenu = menu }
  func menuDidClose(_ menu: NSMenu) {
    openMenu = nil
    if statusItem.menu === menu { statusItem.menu = nil }
    let generation = menuGeneration
    DispatchQueue.main.async { [weak self] in
      guard let self, self.menuGeneration == generation else { return }
      self.presentedMenu = nil
    }
  }
  private func animateBurst() {
    burst?.invalidate()
    burst = nil
    let now = uptime()
    eyeMotionBegan = now
    let end = now + 2
    if model.settings.glyph.nextFrameChange(after: 0) != nil {
      // The frames only change at known boundaries, so wake at those instead of polling.
      updateImage(at: now)
      scheduleNextFrame(until: end, after: now)
      return
    }
    burst = makeTimer(0.125, true) { [weak self] in
      guard let self else { return false }
      guard self.uptime() < end else {
        self.updateImage()
        return false
      }
      self.updateImage()
      return true
    }
  }
  /// Schedules the wake for the first frame boundary after `sampled`, the uptime the caller rendered at.
  /// The boundary comes from that same sample, so a callback that runs late still gets the frame it
  /// skipped, immediately, instead of the one after it.
  private func scheduleNextFrame(until end: TimeInterval, after sampled: TimeInterval? = nil) {
    let sampled = sampled ?? uptime()
    guard let change = model.settings.glyph.nextFrameChange(after: sampled - began),
      began + change < end
    else { return }
    burst = makeTimer(max(0, began + change - uptime()), false) { [weak self] in
      guard let self else { return false }
      let rendered = self.uptime()
      self.updateImage(at: rendered)
      self.scheduleNextFrame(until: end, after: rendered)
      return false
    }
  }
  private func updateImage(at sampled: TimeInterval? = nil) {
    let glyph = model.settings.glyph
    let frame =
      model.settings.useCustomGlyph
      ? (model.engine.holds.isEmpty ? "off" : "on")
      : glyph.frame(
        awake: !model.engine.holds.isEmpty,
        elapsed: (sampled ?? uptime())
          - (glyph == .bugEyes ? eyeMotionBegan : began),
        motion: model.settings.motion,
        reduceMotion: reducedMotion)
    let mark = model.closedLid.active ? "armed" : ""
    let key = model.glyphSelectionID + frame + mark
    guard key != lastFrame else { return }
    if cache[key] == nil, let base = model.menuGlyphImage(frame: frame) {
      if mark.isEmpty {
        cache[key] = base
      } else {
        let image = NSImage(size: base.size, flipped: false) { rect in
          base.draw(in: rect)
          NSColor.black.setFill()
          NSBezierPath(
            roundedRect: NSRect(x: 5, y: 0, width: rect.width - 10, height: 1), xRadius: 0.5,
            yRadius: 0.5
          ).fill()
          return true
        }
        image.isTemplate = true
        cache[key] = image
      }
    }
    guard let image = cache[key] else {
      model.message = String(localized: "The selected menu bar icon couldn't be loaded.")
      return
    }
    statusItem.button?.image = image
    lastFrame = key
  }
  func stop() {
    openMenu = nil
    presentedMenu = nil
    stopAnimation()
    for observer in screenObservers { screenCenter.removeObserver(observer) }
    screenObservers = []
    for observer in appObservers { appCenter.removeObserver(observer) }
    appObservers = []
    NSStatusBar.system.removeStatusItem(statusItem)
  }
}
