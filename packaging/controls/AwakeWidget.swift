import AppKit
import DilatedCore
import SwiftUI
import WidgetKit

extension AwakeControlState {
  var hostIsRunning: Bool {
    let app = NSRunningApplication(processIdentifier: appPID)
    return app?.bundleIdentifier == AwakeControlStateStore.hostBundleID
      && app?.isTerminated == false
  }
}

struct AwakeWidget: Widget {
  var body: some WidgetConfiguration {
    StaticConfiguration(kind: AwakeControlStateStore.widgetKind, provider: AwakeWidgetProvider()) {
      AwakeWidgetEntryView(entry: $0)
    }
    .configurationDisplayName("Keep Awake")
    .description(
      "Start a 15-minute hold. Turning off stops everything and pauses automation. Resume automation in Dilated."
    )
    .supportedFamilies([.systemSmall, .systemMedium])
  }
}

extension DilatedCore.AwakeWidgetEntry: WidgetKit.TimelineEntry {}

struct AwakeWidgetProvider: TimelineProvider {
  func placeholder(in context: Context) -> AwakeWidgetEntry { .init(date: Date(), status: .off) }

  func getSnapshot(in context: Context, completion: @escaping @Sendable (AwakeWidgetEntry) -> Void)
  {
    completion(current().entries[0])
  }

  func getTimeline(
    in context: Context, completion: @escaping @Sendable (Timeline<AwakeWidgetEntry>) -> Void
  ) {
    let timeline = current()
    completion(
      Timeline(entries: timeline.entries, policy: timeline.refresh.map { .after($0) } ?? .never))
  }

  private func current() -> AwakeWidgetTimeline {
    let state = AwakeControlStateStore.shared()?.read()
    return AwakeWidgetTimeline(
      state: state, hostIsRunning: state?.hostIsRunning == true, now: Date())
  }
}

struct AwakeWidgetEntryView: View {
  @Environment(\.widgetFamily) private var family
  let entry: AwakeWidgetEntry

  var body: some View {
    AwakeWidgetView(entry: entry, family: family)
      .containerBackground(.fill.tertiary, for: .widget)
  }
}

struct AwakeWidgetView: View {
  let entry: AwakeWidgetEntry
  let family: WidgetFamily

  private var awake: Bool {
    switch entry.status {
    case .awake, .awakeWhileNeeded: true
    case .paused, .off: false
    }
  }

  var body: some View {
    if family == .systemMedium {
      // The button's label shares the last line's baseline, however many lines there are.
      HStack(alignment: .lastTextBaseline, spacing: 12) {
        VStack(alignment: .leading, spacing: 4) {
          symbol
          Spacer(minLength: 0)
          summary(showsEnd: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        button
      }
    } else {
      VStack(alignment: .leading, spacing: 4) {
        symbol
        Spacer(minLength: 0)
        summary(showsEnd: false)
        button.frame(maxWidth: .infinity)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  private var symbol: some View {
    Image(systemName: "eye")
      .font(.title2)
      .foregroundStyle(awake ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
      .widgetAccentable()
      .accessibilityHidden(true)
  }

  private func summary(showsEnd: Bool) -> some View {
    VStack(alignment: .leading, spacing: 1) {
      switch entry.status {
      case .awake(let end):
        Text("Awake").font(.headline)
        if let end {
          Text(timerInterval: entry.date...end, countsDown: true)
            .font(.title2.weight(.semibold))
            .monospacedDigit()
          if showsEnd {
            Text("Ends \(AwakeWidgetTimeline.endText(end, from: entry.date))")
              .font(.caption)
              .monospacedDigit()
              .foregroundStyle(.secondary)
          }
        } else {
          Text("Indefinitely").font(.title3)
        }
      case .awakeWhileNeeded:
        Text("Awake").font(.headline)
        Text("While it's needed").font(.title3)
      case .paused:
        Text("Off").font(.headline)
        Text("Automation paused")
          .font(.caption)
          .foregroundStyle(.secondary)
      case .off:
        Text("Off").font(.headline)
      }
    }
    .lineLimit(1)
    .minimumScaleFactor(0.7)
    .accessibilityElement(children: .combine)
  }

  private var button: some View {
    Button(intent: SetAwakeWidgetIntent(value: !awake)) {
      Group {
        if awake { Text("Stop") } else { Text("Start 15 min") }
      }
      .lineLimit(1)
      .frame(maxWidth: family == .systemMedium ? nil : .infinity)
    }
    .buttonStyle(.bordered)
    .accessibilityLabel(
      awake
        ? Text("Stop keeping awake and pause automation") : Text("Keep awake for 15 minutes"))
  }
}
