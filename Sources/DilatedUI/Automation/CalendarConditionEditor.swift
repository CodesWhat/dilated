import AppKit
import DilatedCore
import SwiftUI

@MainActor struct CalendarConditionEditor: View {
  @Binding var criterion: TriggerCriterion
  var lead: Int
  var trail: Int
  var all: Bool
  var access = CalendarAccess.shared

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Stepper(
        Self.leadTitle(lead),
        value: Binding(get: { lead }, set: { update(lead: $0, trail: trail, all: all) }),
        in: 0...120)
      Stepper(
        Self.trailTitle(trail),
        value: Binding(get: { trail }, set: { update(lead: lead, trail: $0, all: all) }),
        in: 0...120)
      Toggle(
        "Include all-day events",
        isOn: Binding(get: { all }, set: { update(lead: lead, trail: trail, all: $0) }))
      Text(verbatim: access.permission.message).font(DesignFont.sans(SettingsFont.detail))
        .foregroundStyle(DesignPalette.ink2)
      if access.permission == .notDetermined {
        Button("Allow Calendar access") { access.request() }
      } else if access.permission != .allowed {
        Button("Open Calendar settings") {
          if let url = URL(
            string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Calendars")
          {
            NSWorkspace.shared.open(url)
          }
        }
      }
      Text(
        "Matches during events on this Mac's calendars. Dilated uses event times and skips events that are cancelled or that you declined."
      ).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
    }
    .onAppear { access.refresh() }
  }

  static func leadTitle(_ minutes: Int) -> String {
    let count = String(minutes)
    return minutes == 1
      ? String(localized: "\(count) minute before")
      : String(localized: "\(count) minutes before")
  }

  static func trailTitle(_ minutes: Int) -> String {
    let count = String(minutes)
    return minutes == 1
      ? String(localized: "\(count) minute after") : String(localized: "\(count) minutes after")
  }

  private func update(lead: Int, trail: Int, all: Bool) {
    criterion = .calendarEvent(leadMinutes: lead, trailMinutes: trail, includeAllDay: all)
  }
}
