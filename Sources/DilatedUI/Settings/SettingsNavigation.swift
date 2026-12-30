import SwiftUI

/// Everywhere the window can be sent: the five pages, the Settings panes, and two older
/// destinations that now live on another screen.
enum SettingsPage: String, CaseIterable, Identifiable, Sendable {
  case overview = "Overview"
  case inspector = "Why Awake"
  case statistics = "History"
  case general = "General"
  case menuBar = "Menu Bar"
  case keepAwake = "Keep Awake"
  case safety = "Battery & Safety"
  case closedLid = "Closed Lid"
  case hotKeys = "Keyboard Shortcuts"
  case notifications = "Notifications & Sounds"
  case triggers = "Triggers"
  case agents = "Agents"
  case driveAlive = "Keep Drives Awake"
  case automation = "Automation"
  case advanced = "Advanced"
  case about = "About"

  /// The sidebar, top to bottom.
  static var mainPages: [SettingsPage] {
    [.overview, .triggers, .agents, .closedLid, .statistics]
  }
  /// The Settings panel, top to bottom.
  static let panes: [SettingsPage] = [
    .general, .keepAwake, .safety, .menuBar, .hotKeys, .notifications, .driveAlive, .advanced,
    .about,
  ]
  /// The screen that shows this destination.
  var screen: SettingsPage {
    switch self {
    case .inspector: .overview
    case .automation: .advanced
    default: self
    }
  }
  var isPane: Bool { Self.panes.contains(screen) }

  var title: LocalizedStringResource {
    switch self {
    case .overview, .inspector: "Awake"
    case .statistics: "History"
    case .general: "General"
    case .menuBar: "Menu bar"
    case .keepAwake: "Keep awake"
    case .safety: "Battery and safety"
    case .closedLid: "Closed lid"
    case .hotKeys: "Shortcuts"
    case .notifications: "Notifications"
    case .triggers: "Triggers"
    case .agents: "Agents"
    case .driveAlive: "Drives"
    case .automation, .advanced: "Advanced"
    case .about: "About"
    }
  }
  var id: String { rawValue }
  var symbol: String {
    switch screen {
    case .overview: "clock"
    case .general: "gearshape"
    case .menuBar: "macwindow"
    case .keepAwake: "sun.max"
    case .safety: "battery.25percent"
    case .closedLid: "laptopcomputer"
    case .hotKeys: "keyboard"
    case .triggers: "bolt"
    case .agents: "terminal"
    case .driveAlive: "externaldrive"
    case .notifications: "bell"
    case .statistics: "chart.bar"
    case .advanced: "slider.horizontal.3"
    default: "info.circle"
    }
  }
  /// The line under a page's title. The Awake page and the panes have none.
  var detail: String? {
    switch self {
    case .closedLid:
      String(
        localized:
          "Keep working with the lid shut. Dilated turns sleep back on when you're done.")
    case .triggers: String(localized: "Keep your Mac awake while something is going on.")
    case .agents:
      String(localized: "Stay awake while a coding agent works, and sleep when it's done.")
    default: nil
    }
  }
}

/// A page's SwiftUI identity. Bumping `epoch` rebuilds the page, which drops every sheet it presented.
struct PageIdentity: Hashable {
  let page: SettingsPage?
  let epoch: Int
}

/// Which page is showing and which Settings pane is open over it, so callers can move the window while it is
/// already showing.
@MainActor @Observable final class SettingsNavigation {
  private(set) var page = SettingsPage.overview
  /// Nil while the Settings panel is closed.
  private(set) var pane: SettingsPage?
  /// The row search sent us to.
  private(set) var target: SettingRow?
  var query = ""
  private(set) var sheetEpoch = 0
  private(set) var presentationEpoch = 0
  /// The Awake page was asked for by way of `.inspector`, so the welcome screen must not cover it.
  private(set) var askedWhyAwake = false
  /// False while the window is closed, minimized or covered, which pauses the pages' clocks.
  var windowVisible = false
  /// False until the window is first opened and again once it closes, so there is no page to redraw.
  private(set) var pageLoaded = false
  func loadPage() { pageLoaded = true }
  func unloadPage() { pageLoaded = false }
  func didPresent() { presentationEpoch += 1 }
  /// `NSWindow.endSheet` leaves the SwiftUI presentation state set, so SwiftUI puts the sheet back.
  /// Rebuilding the page is what actually clears that state.
  func dismissSheets() { sheetEpoch += 1 }
  func show(_ destination: SettingsPage, row: SettingRow? = nil) {
    if destination.isPane {
      pane = destination.screen
    } else {
      pane = nil
      page = destination.screen
      askedWhyAwake = destination == .inspector
    }
    target = row
    query = ""
  }
  func closePanel() {
    pane = nil
    target = nil
    query = ""
  }
}
