import AppKit
import DilatedCore
import Foundation
import SwiftUI

@MainActor @Observable final class AwakeInspectorModel {
  enum Owner: String, CaseIterable {
    case dilated = "Dilated"
    case applications = "Other apps"
    case system = "System"
    case unresolved = "Other processes"

    var title: LocalizedStringResource {
      switch self {
      case .dilated: "Dilated"
      case .applications: "Other apps"
      case .system: "System"
      case .unresolved: "Other processes"
      }
    }
  }
  struct Row: Identifiable {
    let owner: Owner
    var explanation: String { Self.explanation(for: entry.type) }
    static func explanation(for type: String) -> String {
      switch type {
      case "PreventUserIdleDisplaySleep": String(localized: "Keeps the display on")
      case "PreventUserIdleSystemSleep": String(localized: "Prevents idle sleep")
      case "PreventSystemSleep": String(localized: "Requests that the Mac stay awake")
      case "UserIsActive": String(localized: "Reports user activity")
      case "BackgroundTask": String(localized: "Requests background time")
      default: type
      }
    }
    let id = UUID()
    let entry: PowerAssertionEntry
  }
  struct Reason: Identifiable {
    let id = UUID()
    let label: String
  }
  private(set) var checkedAt: Date?
  private(set) var rows: [Row] = []
  private(set) var reasons: [Reason] = []
  private let read: () -> PowerAssertionReport

  init(
    read: @escaping () -> PowerAssertionReport = {
      AssertionInspector.report(appPID: ProcessInfo.processInfo.processIdentifier)
    }
  ) { self.read = read }

  func open(reasons: [String]) {
    self.reasons = reasons.map { Reason(label: $0) }
    let entries = read().assertions
    checkedAt = Date()
    let snapshot = entries.map { entry in
      let path = NSRunningApplication(processIdentifier: entry.pid)?.executableURL?.path ?? ""
      let system =
        entry.pid == 0 || path.hasPrefix("/System/Library/") || path.hasPrefix("/usr/libexec/")
      let owner: Owner
      if entry.ours {
        owner = .dilated
      } else if system {
        owner = .system
      } else if path.isEmpty {
        owner = .unresolved
      } else {
        owner = .applications
      }
      return Row(owner: owner, entry: entry)
    }
    rows = Owner.allCases.flatMap { owner in snapshot.filter { $0.owner == owner } }
  }
}

@MainActor struct AwakeInspectorView: View {
  let reasons: [String]
  @State private var inspector: AwakeInspectorModel

  init(reasons: [String], inspector: AwakeInspectorModel = AwakeInspectorModel()) {
    self.reasons = reasons
    _inspector = State(initialValue: inspector)
  }

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      HStack {
        if let time = inspector.checkedAt {
          Text("Checked at \(time.formatted(date: .omitted, time: .standard))").monospacedDigit()
        }
        Spacer()
        Button("Refresh") { inspector.open(reasons: reasons) }
      }
      if !inspector.reasons.isEmpty {
        SettingsGroup(eyebrow: "DILATED AWAKE REASONS") {
          ForEach(inspector.reasons) { reason in
            SettingsNote(verbatim: reason.label)
          }
        }
      }
      SettingsGroup(eyebrow: "MACOS POWER ASSERTIONS") {
        if inspector.rows.isEmpty {
          SettingsNote(text: "No power assertions reported.")
        } else {
          ForEach(AwakeInspectorModel.Owner.allCases, id: \.self) { owner in
            let rows = inspector.rows.filter { $0.owner == owner }
            if !rows.isEmpty {
              Text(verbatim: String(localized: owner.title))
                .font(DesignFont.sans(SettingsFont.groupHeading, .semibold))
                .accessibilityAddTraits(.isHeader)
              ForEach(rows) { row in
                let request = row.entry.name ?? String(localized: "Unnamed request")
                SettingsRow(
                  verbatim: row.entry.processName ?? String(localized: "Unknown process"),
                  verbatimDetail: String(
                    localized:
                      "\(row.explanation) · PID \(String(row.entry.pid)) · \(row.entry.type)\n\(request)"
                  )
                ) {
                  EmptyView()
                }
              }
            }
          }
        }
      }
      Text(
        "Apps can ask macOS to stay awake. This list shows those requests when you open this page or choose Refresh. Closed-lid settings and other macOS behavior can also affect sleep. Change another app's requests in that app."
      )
      .font(DesignFont.sans(SettingsFont.footer)).foregroundStyle(DesignPalette.ink2)
      .fixedSize(horizontal: false, vertical: true)
    }
    .onAppear { inspector.open(reasons: reasons) }
  }
}
