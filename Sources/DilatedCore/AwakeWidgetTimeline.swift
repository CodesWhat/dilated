import Foundation

public enum AwakeWidgetStatus: Equatable, Sendable {
  /// `until` is nil for a hold with no end.
  case awake(until: Date?)
  case paused
  case off
}

public struct AwakeWidgetEntry: Equatable, Sendable {
  public let date: Date
  public let status: AwakeWidgetStatus

  public init(date: Date, status: AwakeWidgetStatus) {
    self.date = date
    self.status = status
  }
}

public struct AwakeWidgetTimeline: Equatable, Sendable {
  /// An app that crashed can't reload the widget, so a state that claims the app is there is rechecked.
  public static let refreshInterval: TimeInterval = 900
  public let entries: [AwakeWidgetEntry]
  public let refresh: Date?

  public init(state: AwakeControlState?, hostIsRunning: Bool, now: Date) {
    guard let state, hostIsRunning else {
      entries = [.init(date: now, status: .off)]
      refresh = nil
      return
    }
    let idle: AwakeWidgetStatus = state.automationPaused ? .paused : .off
    let recheck = now.addingTimeInterval(Self.refreshInterval)
    guard state.isAwake(at: now, hostIsRunning: true) else {
      entries = [.init(date: now, status: idle)]
      refresh = state.automationPaused ? recheck : nil
      return
    }
    let end = state.latestExpiry
    entries =
      [.init(date: now, status: .awake(until: end))]
      + (end.map { [.init(date: $0, status: idle)] } ?? [])
    refresh = min(recheck, end ?? recheck)
  }
}
