import DilatedControl
import DilatedCore
import Foundation

struct AgentActivity {
  struct Run {
    let id: UUID
    let label: String
    let phase: AgentPhase
    let since: TimeInterval
    /// When a hook last reported on the run, whether or not its phase changed.
    var heard: TimeInterval

    var title: String {
      // `label` stays as saved: event actions get it.
      let name = HoldName.display(label, source: .lease)
      return switch phase {
      case .working: String(localized: "\(name) is working")
      case .waiting: String(localized: "\(name) is waiting for input")
      case .finished: String(localized: "\(name) finished")
      }
    }
  }

  private var active: [UUID: Run] = [:]
  /// Runs whose hold is set aside for the user's return. They count for nothing until it's back.
  private var aside: [UUID: Run] = [:]
  private var recent: [Run] = []

  mutating func transition(id: UUID, phase: AgentPhase, holds: [Hold], uptime: TimeInterval)
    -> Run?
  {
    // A run set aside takes the new phase with it, and shows nothing until its hold is back.
    if let parked = aside[id] {
      if phase == .finished {
        aside[id] = nil
      } else if parked.phase != phase {
        aside[id] = Run(
          id: id, label: parked.label, phase: phase, since: uptime, heard: uptime)
      } else {
        aside[id]?.heard = uptime
      }
      return nil
    }
    active[id]?.heard = uptime
    guard active[id]?.phase != phase else { return nil }
    if phase == .finished {
      guard let previous = active.removeValue(forKey: id) else { return nil }
      let run = Run(id: id, label: previous.label, phase: phase, since: uptime, heard: uptime)
      recent.insert(run, at: 0)
      recent = Array(recent.prefix(3))
      return run
    }
    guard let hold = holds.first(where: { $0.id == id && $0.source == .lease }) else {
      return nil
    }
    let tool = AgentHookTool.allCases.first {
      hold.label == AgentCommand.hookLabel(for: $0.rawValue)
    }
    let label = tool?.title ?? hold.label
    let run = Run(id: id, label: label, phase: phase, since: uptime, heard: uptime)
    active[id] = run
    return run
  }

  mutating func retain(_ ids: Set<UUID>, setAside: Set<UUID>) {
    let known = active.merging(aside) { current, _ in current }
    active = known.filter { ids.contains($0.key) }
    aside = known.filter { !ids.contains($0.key) && setAside.contains($0.key) }
  }

  /// Runs that are working or waiting.
  var activeIDs: Set<UUID> { Set(active.keys) }

  func due(at uptime: TimeInterval, minutes: Int) -> [UUID] {
    guard minutes > 0 else { return [] }
    return active.values.compactMap {
      $0.phase == .waiting && uptime - $0.since >= Double(minutes) * 60 ? $0.id : nil
    }
  }

  /// Runs no hook has reported on for this long.
  func quiet(at uptime: TimeInterval, minutes: Int) -> [UUID] {
    active.values.compactMap { uptime - $0.heard >= Double(minutes) * 60 ? $0.id : nil }
  }

  func menuTitles(at uptime: TimeInterval) -> [String] {
    let live = active.values.sorted { $0.since > $1.since }
    let visible = live + recent.filter { uptime - $0.since < 60 }
    let groups = Dictionary(grouping: visible, by: \.label)
    return visible.map { run in
      guard groups[run.label]?.count != 1 else { return run.title }
      return "\(run.title) (\(run.id.uuidString.prefix(6)))"
    }
  }
}
