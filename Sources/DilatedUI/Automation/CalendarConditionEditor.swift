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
        "\(lead) minutes before",
        value: Binding(get: { lead }, set: { update(lead: $0, trail: trail, all: all) }),
        in: 0...120)
      Stepper(
        "\(trail) minutes after",
        value: Binding(get: { trail }, set: { update(lead: lead, trail: $0, all: all) }),
        in: 0...120)
      Toggle(
        "Include all-day events",
        isOn: Binding(get: { all }, set: { update(lead: lead, trail: trail, all: $0) }))
      Text(verbatim: access.permission.message).font(.caption).foregroundStyle(.secondary)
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
      ).font(.caption).foregroundStyle(.secondary)
    }
    .onAppear { access.refresh() }
  }

  private func update(lead: Int, trail: Int, all: Bool) {
    criterion = .calendarEvent(leadMinutes: lead, trailMinutes: trail, includeAllDay: all)
  }
}
