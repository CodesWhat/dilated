import DilatedControl
import Foundation
import Testing

@testable import DilatedCore
@testable import DilatedUI

@MainActor struct AwakeSummaryTests {
  private let now = Date(timeIntervalSince1970: 1_790_000_000)

  private func hold(
    _ source: HoldSource = .manual, label: String = "Manual timer", seconds: TimeInterval? = 3600
  ) -> Hold {
    Hold(
      id: UUID(), source: source, label: label, createdAt: now,
      expiry: seconds.map { now.addingTimeInterval($0) }, displayAwake: false,
      lowPowerOverride: false)
  }

  @Test(arguments: [
    (6120.0, 1, 42, false), (7199.0, 1, 59, false), (7200.0, 2, 0, false),
    (3599.0, 0, 60, false), (61.0, 0, 2, false), (30.0, 0, 1, true),
  ])
  func countdownRoundsLikeTheMenu(left: Double, hours: Int, minutes: Int, under: Bool) {
    let countdown = AwakeCountdown(until: now.addingTimeInterval(left), now: now)
    #expect(countdown.hours == hours && countdown.minutes == minutes)
    #expect(countdown.underAMinute == under)
  }

  @Test func aChangedTimerLightsThePresetItWasGiven() {
    var timer = hold(seconds: 4500)
    // Picked 15 minutes after an hour had passed.
    timer.timedFrom = now.addingTimeInterval(3600)
    #expect(RunningPreset(holds: [timer], presets: [15, 60]) == .minutes(15))
  }

  @Test func countdownIsSpokenInWords() {
    let countdown = AwakeCountdown(until: now.addingTimeInterval(6120), now: now)
    let spoken = countdown.spokenDuration(locale: Locale(identifier: "en_US"))
    #expect(spoken.contains("1 hour") && spoken.contains("42 minutes"))
  }

  @Test func theMinuteScheduleWakesOnlyWhenTheTextChanges() {
    let end = now.addingTimeInterval(6120)
    var date = now
    var shown: [AwakeCountdown] = [AwakeCountdown(until: end, now: now)]
    for _ in 0..<10 {
      let next = MinuteSchedule(ends: [end]).next(after: date)
      #expect(next > date)
      // Nothing changes before the wake.
      #expect(AwakeCountdown(until: end, now: next.addingTimeInterval(-0.05)) == shown.last)
      date = next
      shown.append(AwakeCountdown(until: end, now: date))
    }
    #expect(shown.last?.minutes ?? 99 <= 37)
  }

  @Test func theHeadlineMatchesWhatEndsTheHolds() {
    #expect(AwakeHeadline(holds: []) == .asleep)
    #expect(AwakeHeadline(holds: [hold()]) == .until(now.addingTimeInterval(3600)))
    let manual = hold(label: "Keep awake", seconds: nil)
    #expect(AwakeHeadline(holds: [hold(), manual]) == .indefinite(untilStopped: true))
    let trigger = hold(.trigger, label: "Build", seconds: nil)
    #expect(AwakeHeadline(holds: [trigger]) == .indefinite(untilStopped: false))
    let app = hold(label: "While Xcode runs", seconds: nil)
    #expect(AwakeHeadline(holds: [app]) == .indefinite(untilStopped: false))
  }

  @Test func aLeaseThatOnlyGetsRenewedIsNotShownAsAnEnd() {
    let run = hold(.runner, label: "make", seconds: 60)
    let agent = hold(.lease, label: AgentCommand.hookLabel(for: "claude"), seconds: 90)
    #expect(AwakeHeadline(holds: [run]) == .indefinite(untilStopped: false))
    #expect(AwakeHeadline(holds: [agent]) == .indefinite(untilStopped: false))
    #expect(AwakeHeadline(holds: [hold(), run, agent]) == .until(now.addingTimeInterval(3600)))
    #expect(
      AwakeHeadline(holds: [hold(seconds: 30), run]) == .indefinite(untilStopped: false))
    // A lease with its own label was given its length by hand.
    #expect(
      AwakeHeadline(holds: [hold(.lease, label: "build", seconds: 600)])
        == .until(now.addingTimeInterval(600)))
  }

  @Test func aPresetIsHighlightedOnlyWhenItIsKnown() {
    let presets = [30, 60]
    #expect(RunningPreset(holds: [hold()], presets: presets) == .minutes(60))
    #expect(RunningPreset(holds: [hold(seconds: 4500)], presets: presets) == nil)
    #expect(RunningPreset(holds: [hold(label: "Widget")], presets: presets) == nil)
    #expect(
      RunningPreset(holds: [hold(), hold(.cli, label: "Build", seconds: 7200)], presets: presets)
        == nil)
    #expect(
      RunningPreset(holds: [hold(label: "Keep awake", seconds: nil)], presets: presets)
        == .indefinite)
    #expect(
      RunningPreset(holds: [hold(.trigger, label: "Build", seconds: nil)], presets: presets) == nil)
  }

  private func history() -> SessionHistory {
    var history = SessionHistory()
    let agent = hold(.lease, label: AgentCommand.hookLabel(for: "claude"), seconds: nil)
    let build = hold(.lease, label: "build", seconds: nil)
    for held in [agent, build] {
      history.receive(
        [
          .init(hold: held, at: now),
          .init(hold: held, at: now.addingTimeInterval(60), endReason: .stopped),
        ], now: now.addingTimeInterval(60))
    }
    return history
  }

  @Test func figuresThatCantBeMeasuredAreLeftOut() {
    let later = now.addingTimeInterval(120)
    let all = TodayFigures(
      history: history(), saved: true, power: .init(onBattery: false, batteryPercent: 84),
      now: later)
    #expect(all.awakeSeconds == 60 && all.agentRuns == 1)
    #expect(all.batteryPercent == 84 && all.onBattery == false)
    let off = TodayFigures(
      history: history(), saved: false, power: .init(sourceUnavailable: true), now: later)
    #expect(off.awakeSeconds == nil && off.agentRuns == nil && off.batteryPercent == nil)
    #expect(off.onBattery == nil && off.isEmpty)
  }

  @Test func triggersReadAsOneSentence() {
    func sentence(_ criteria: [TriggerCriterion]) -> String {
      TriggerRule(name: "Rule", criteria: criteria).sentence { _ in "Final Cut Pro" }
    }
    #expect(
      sentence([
        .process(name: "make"),
        .schedule(.init(weekdays: [2, 3, 4, 5, 6], startMinute: 0, endMinute: 0)),
      ]) == "While make is running and it's Monday to Friday")
    #expect(
      sentence([
        .application(bundleID: "com.apple.FinalCut", frontmostOnly: false),
        .not(.power(onBattery: true)),
      ]) == "While Final Cut Pro is open, unless the Mac is on battery")
    #expect(sentence([.not(.audioPlaying)]) == "Unless audio is playing")
    #expect(
      sentence([
        .displays(minimum: 1, maximum: 32, externalOnly: true), .cpu(percent: 40, atLeast: true),
      ])
        == "While an external display is connected and CPU use is at least 40%")
    #expect(
      sentence([.schedule(.init(weekdays: [1, 7], startMinute: 540, endMinute: 1020))])
        .hasSuffix("09:00–17:00"))
  }
}
