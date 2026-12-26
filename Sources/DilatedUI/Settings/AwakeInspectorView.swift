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
  private let executablePath: (pid_t) -> String?

  init(
    read: @escaping () -> PowerAssertionReport = {
      AssertionInspector.report(appPID: ProcessInfo.processInfo.processIdentifier)
    },
    executablePath: @escaping (pid_t) -> String? = {
      NSRunningApplication(processIdentifier: $0)?.executableURL?.path
    }
  ) {
    self.read = read
    self.executablePath = executablePath
  }

  func open(reasons: [String]) {
    self.reasons = reasons.map { Reason(label: $0) }
    let entries = read().assertions
    checkedAt = Date()
    let snapshot = entries.map { entry in
      let path = executablePath(entry.pid) ?? ""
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

  /// Dilated's own requests are the holds listed above them.
  private var others: [AwakeInspectorModel.Row] { inspector.rows.filter { $0.owner != .dilated } }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        Text("Other apps keeping it awake")
          .font(DesignFont.sans(SettingsFont.groupHeading, .semibold))
          .fixedSize(horizontal: false, vertical: true)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
        if let time = inspector.checkedAt {
          Text("Checked at \(time.formatted(date: .omitted, time: .standard))").monospacedDigit()
            .secondaryText()
        }
        Button("Refresh") { inspector.open(reasons: reasons) }
      }
      VStack(spacing: 0) {
        if others.isEmpty {
          Text("No other apps are asking macOS to stay awake.").secondaryText()
            .listRow(height: 52)
        }
        ForEach(others) { row in
          let request = row.entry.name ?? String(localized: "Unnamed request")
          VStack(alignment: .leading, spacing: 2) {
            Text(verbatim: row.entry.processName ?? String(localized: "Unknown process"))
              .font(DesignFont.sans(SettingsFont.rowName, .medium))
              .fixedSize(horizontal: false, vertical: true)
            // Anything that isn't an app says what kind of process it is.
            let owner =
              row.owner == .applications ? "" : "\(String(localized: row.owner.title)) · "
            Text(verbatim: "\(owner)\(row.explanation) · \(request)").secondaryText()
            Text("\(row.entry.type) · PID \(String(row.entry.pid))")
              .secondaryText(SettingsFont.minimum)
          }
          .listRow()
        }
      }
      Text(
        "Apps can ask macOS to stay awake. This list shows those requests when you open this page or choose Refresh. Closed-lid settings and other macOS behavior can also affect sleep. Change another app's requests in that app."
      )
      .secondaryText(SettingsFont.footer)
    }
    .onAppear { inspector.open(reasons: reasons) }
  }
}
