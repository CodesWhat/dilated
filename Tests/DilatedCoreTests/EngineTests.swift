import Foundation
import Testing

@testable import DilatedCore

struct EngineTests {
  let now = Date(timeIntervalSince1970: 1_800_000_000)

  @Test func overlappingHoldsMergeAndEndIndependently() throws {
    var engine = WakeEngine()
    let first = try engine.start(source: .manual, label: "Timer", duration: 60, now: now)
    let second = try engine.start(source: .cli, label: "Build", displayAwake: true, now: now)
    #expect(engine.desiredState.systemAwake)
    #expect(engine.desiredState.displayAwake)
    engine.stop(id: second.id)
    #expect(engine.holds.map(\.id) == [first.id])
    #expect(!engine.desiredState.displayAwake)
    engine.tick(now: now.addingTimeInterval(60))
    #expect(!engine.desiredState.systemAwake)
  }

  @Test func startOrRefreshLeavesOneIndefiniteHoldPerLabel() throws {
    var engine = WakeEngine()
    let first = try engine.startOrRefresh(source: .cli, label: "After wake", now: now)
    let second = try engine.startOrRefresh(
      source: .cli, label: "After wake", now: now.addingTimeInterval(30))
    _ = try engine.startOrRefresh(source: .cli, label: "At launch", now: now)
    #expect(second.id == first.id)
    #expect(engine.holds.filter { $0.label == "After wake" }.count == 1)
    #expect(engine.holds.count == 2)
    #expect(engine.holds.first { $0.label == "After wake" }?.expiry == nil)
    #expect(engine.takeHistoryEvents().count == 2)
  }

  @Test func automaticStartOrRefreshNeverMatchesAUserHoldWithTheSameLabel() throws {
    var engine = WakeEngine()
    let user = try engine.start(source: .cli, label: "After wake", duration: 600, now: now)
    let auto = try engine.startOrRefresh(
      source: .cli, label: "After wake", automatic: true, now: now)
    let again = try engine.startOrRefresh(
      source: .cli, label: "After wake", automatic: true, now: now.addingTimeInterval(30))
    #expect(auto.id != user.id && again.id == auto.id && engine.holds.count == 2)
    #expect(engine.holds.first { $0.id == user.id }?.expiry == now.addingTimeInterval(600))
  }

  @Test func holdsFromOlderSnapshotsDecodeAsNotAutomatic() throws {
    var engine = WakeEngine()
    let auto = try engine.start(source: .cli, label: "At launch", automatic: true, now: now)
    let data = try JSONEncoder().encode(auto)
    var object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(object["automatic"] as? Bool == true)
    object.removeValue(forKey: "automatic")
    let old = try JSONDecoder().decode(
      Hold.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(old.automatic == nil && old.label == "At launch")
  }

  @Test func startOrRefreshRestartsTheDeadlineOfATimedHold() throws {
    var engine = WakeEngine()
    let first = try engine.startOrRefresh(
      source: .cli, label: "After wake", duration: 600, now: now)
    let later = now.addingTimeInterval(400)
    let second = try engine.startOrRefresh(
      source: .cli, label: "After wake", duration: 600, now: later)
    #expect(second.id == first.id && engine.holds.count == 1)
    #expect(engine.holds[0].expiry == later.addingTimeInterval(600))
    engine.tick(now: now.addingTimeInterval(700))
    #expect(engine.holds.count == 1)
    #expect(engine.takeHistoryEvents().count == 1)
  }

  @Test func startOrRefreshKeepsLeaseAndRunnerHoldsTimed() throws {
    var engine = WakeEngine()
    for source in [HoldSource.lease, .runner] {
      let hold = try engine.start(source: source, label: "Agent", duration: 60, now: now)
      #expect(throws: WakeError.invalidDuration) {
        try engine.startOrRefresh(source: source, label: "Agent", now: now)
      }
      #expect(engine.holds.first { $0.id == hold.id }?.expiry == now.addingTimeInterval(60))
    }
  }

  @Test func startOrRefreshMergesRestoredDuplicates() throws {
    var engine = WakeEngine()
    _ = try engine.start(source: .cli, label: "After wake", duration: 600, now: now)
    _ = try engine.start(source: .cli, label: "After wake", duration: 900, now: now)
    _ = try engine.start(source: .cli, label: "Other", duration: 600, now: now)
    _ = try engine.start(source: .manual, label: "After wake", now: now)
    let kept = try engine.startOrRefresh(
      source: .cli, label: "After wake", duration: 600, now: now.addingTimeInterval(10))
    let matching = engine.holds.filter { $0.source == .cli && $0.label == "After wake" }
    #expect(matching.map(\.id) == [kept.id])
    #expect(engine.holds.count == 3)
  }

  @Test func startOrRefreshKeepsSourcesAndPauseRulesApart() throws {
    var engine = WakeEngine()
    _ = try engine.startOrRefresh(source: .cli, label: "After wake", now: now)
    _ = try engine.startOrRefresh(source: .manual, label: "After wake", now: now)
    #expect(engine.holds.count == 2)
    engine.stopAll()
    #expect(throws: WakeError.automationPaused) {
      try engine.startOrRefresh(source: .cli, label: "After wake", now: now)
    }
  }

  @Test func stopPausesAllAutomationButAllowsManualHolds() throws {
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Manual", now: now)
    let lease = try engine.start(source: .lease, label: "Agent", duration: 60, now: now)
    engine.stopAll()
    #expect(engine.holds.isEmpty)
    #expect(engine.automationPaused)
    #expect(throws: WakeError.automationPaused) {
      try engine.start(source: .cli, label: "CLI", now: now)
    }
    #expect(throws: WakeError.automationPaused) {
      try engine.renew(id: lease.id, duration: 60, now: now)
    }
    _ = try engine.start(source: .manual, label: "Manual", now: now)
    #expect(engine.automationPaused)
    engine.resumeAutomation()
    _ = try engine.start(source: .lease, label: "Agent", duration: 60, now: now)
    #expect(engine.holds.count == 2)
  }

  @Test func stopPauseSurvivesRecoveryForEverySourceAndOverride() throws {
    let sources: [HoldSource] = [
      .manual, .cli, .lease, .runner, .url, .trigger, .shortcut, .appleScript,
    ]
    for source in sources {
      for overrides in 0..<4 {
        let lowPowerOverride = overrides & 1 != 0
        let batteryOverride = overrides & 2 != 0
        var engine = WakeEngine()
        let lease = try engine.start(source: .lease, label: "Before Stop", duration: 60, now: now)
        engine.stopAll(now: now)
        let manual = try engine.start(
          source: .manual, label: "After Stop", duration: 60,
          lowPowerOverride: lowPowerOverride, batteryOverride: batteryOverride,
          closedLid: true, now: now)
        let saved = try JSONEncoder().encode(engine.snapshot)
        engine = WakeEngine(
          snapshot: try JSONDecoder().decode(EngineSnapshot.self, from: saved),
          now: now.addingTimeInterval(1))
        #expect(engine.automationPaused)
        #expect(engine.holds.map(\.id) == [manual.id])
        #expect(engine.holds.first?.expiry == manual.expiry)
        #expect(!engine.desiredState.closedLid)

        if source == .manual {
          _ = try engine.start(
            source: source, label: "Explicit manual", duration: 30,
            lowPowerOverride: lowPowerOverride, batteryOverride: batteryOverride, now: now)
          #expect(engine.holds.count == 2)
        } else {
          #expect(throws: WakeError.automationPaused) {
            try engine.start(
              source: source, label: "Automation", duration: 30,
              lowPowerOverride: lowPowerOverride, batteryOverride: batteryOverride,
              closedLid: true, now: now)
          }
          #expect(engine.holds.map(\.id) == [manual.id])
        }
        #expect(engine.automationPaused)
        #expect(throws: WakeError.automationPaused) {
          try engine.renew(id: lease.id, duration: 30, now: now)
        }
        engine.stopAll(now: now)
        #expect(engine.holds.isEmpty)
        #expect(engine.automationPaused)
      }
    }
  }

  @Test func restorationKeepsDeadlinesAndPauseButNotIndefiniteOrLeases() throws {
    var original = WakeEngine()
    let timer = try original.start(source: .manual, label: "Timer", duration: 600, now: now)
    _ = try original.start(source: .manual, label: "Forever", now: now)
    _ = try original.start(source: .lease, label: "Agent", duration: 600, now: now)
    var restored = WakeEngine(snapshot: original.snapshot, now: now.addingTimeInterval(100))
    #expect(restored.holds == [timer])
    restored.tick(now: now.addingTimeInterval(601))
    #expect(restored.holds.isEmpty)
    original.stopAll()
    let paused = WakeEngine(snapshot: original.snapshot, now: now)
    #expect(paused.automationPaused)
  }

  @Test func quitDiscardsTimersWithoutChangingAnExplicitPause() throws {
    var engine = WakeEngine()
    _ = try engine.start(source: .manual, label: "Timer", duration: 60, now: now)
    engine.quit()
    #expect(WakeEngine(snapshot: engine.snapshot, now: now).holds.isEmpty)
    engine.stopAll()
    engine.quit()
    #expect(engine.snapshot.automationPaused)
  }

  @Test func leasesExpireAndOnlyLeaseIDsCanBeRenewed() throws {
    var engine = WakeEngine()
    let lease = try engine.start(source: .lease, label: "Same label", duration: 10, now: now)
    let other = try engine.start(source: .lease, label: "Same label", duration: 10, now: now)
    #expect(lease.id != other.id)
    try engine.renew(id: lease.id, duration: 30, now: now.addingTimeInterval(5))
    engine.tick(now: now.addingTimeInterval(11))
    #expect(engine.holds.map(\.id) == [lease.id])
    engine.tick(now: now.addingTimeInterval(36))
    #expect(throws: WakeError.holdNotFound) {
      try engine.renew(id: lease.id, duration: 30, now: now.addingTimeInterval(36))
    }
    let manual = try engine.start(source: .manual, label: "Manual", duration: 60, now: now)
    #expect(throws: WakeError.notRenewable) {
      try engine.renew(id: manual.id, duration: 60, now: now)
    }
  }

  @Test func lowPowerModeEndsAllSourcesExceptExplicitOverrides() throws {
    var engine = WakeEngine()
    _ = try engine.start(source: .lease, label: "Agent", duration: 60, now: now)
    let override = try engine.start(
      source: .manual, label: "Override", lowPowerOverride: true, now: now)
    engine.updatePower(PowerState(lowPowerMode: true), now: now)
    #expect(engine.holds == [override])
    #expect(throws: WakeError.lowPowerMode) {
      try engine.start(source: .lease, label: "Agent", duration: 60, now: now)
    }
    #expect(engine.attention?.contains("Low Power Mode") == true)
  }

  @Test func batteryGuardAllowsACAndBlocksLowBatteryStartsAndRestores() throws {
    var engine = WakeEngine(batteryFloor: 20)
    _ = try engine.start(source: .manual, label: "Timer", duration: 60, now: now)
    let saved = engine.snapshot
    engine.updatePower(PowerState(onBattery: true, batteryPercent: 19), now: now)
    #expect(engine.holds.isEmpty)
    #expect(throws: WakeError.lowBattery) {
      try engine.start(source: .manual, label: "Manual", now: now)
    }
    let restored = WakeEngine(
      snapshot: saved, now: now, power: PowerState(onBattery: true, batteryPercent: 19),
      batteryFloor: 20)
    #expect(restored.holds.isEmpty)
    engine.updatePower(PowerState(onBattery: false, batteryPercent: 19), now: now)
    _ = try engine.start(source: .manual, label: "AC", now: now)
  }

  @Test func batteryOverrideOnlyAppliesToTheApprovedHold() throws {
    var engine = WakeEngine(
      power: PowerState(onBattery: true, batteryPercent: 15), batteryFloor: 20)
    let approved = try engine.start(
      source: .manual, label: "Approved", batteryOverride: true, now: now)
    engine.updatePower(PowerState(onBattery: true, batteryPercent: 14), now: now)
    #expect(engine.holds == [approved])
    #expect(throws: WakeError.lowBattery) {
      try engine.start(source: .manual, label: "Other", now: now)
    }
  }
  @Test func acBatteryFloorHonorsTheThresholdAndPowerSourceChanges() throws {
    var engine = WakeEngine(
      power: .init(onBattery: false, batteryPercent: 20), batteryFloor: 20,
      batteryFloorIgnoresAC: false)
    try engine.start(source: .manual, label: "At the floor", duration: 120, now: now)
    engine.updatePower(.init(onBattery: false, batteryPercent: 19), now: now)
    #expect(engine.holds.isEmpty)
    #expect(engine.takeHistoryEvents().last?.endReason == .lowBattery)
    #expect(throws: WakeError.lowBattery) {
      try engine.start(source: .lease, label: "Agent", duration: 60, now: now)
    }
    engine.batteryFloorIgnoresAC = true
    try engine.start(source: .manual, label: "AC exemption", now: now)
    engine.updatePower(.init(onBattery: true, batteryPercent: 19), now: now)
    #expect(engine.holds.isEmpty)
    engine.batteryFloor = nil
    engine.batteryFloorIgnoresAC = false
    try engine.start(source: .manual, label: "Floor off", now: now)
    #expect(engine.holds.count == 1)
  }
  @Test func acBatteryOverrideRestoresOnlyItsOwnTimerAndDoesNotOverrideLowPowerMode() throws {
    var engine = WakeEngine(batteryFloor: 20, batteryFloorIgnoresAC: false)
    try engine.start(source: .manual, label: "Ordinary", duration: 120, now: now)
    let approved = try engine.start(
      source: .manual, label: "Approved", duration: 180, batteryOverride: true, now: now)
    var restored = WakeEngine(
      snapshot: engine.snapshot, now: now.addingTimeInterval(1),
      power: .init(onBattery: false, batteryPercent: 15), batteryFloor: 20,
      batteryFloorIgnoresAC: false)
    #expect(restored.holds == [approved])
    restored.updatePower(.init(onBattery: false, batteryPercent: 14, lowPowerMode: true), now: now)
    #expect(restored.holds.isEmpty)
    #expect(throws: WakeError.lowPowerMode) {
      try restored.start(source: .manual, label: "Battery only", batteryOverride: true, now: now)
    }
    try restored.start(
      source: .manual, label: "Both overrides", lowPowerOverride: true, batteryOverride: true,
      now: now)
    restored.stopAll(now: now)
    #expect(restored.holds.isEmpty && restored.automationPaused)
  }
  @Test func invalidDurationsNeverCreateHolds() {
    var engine = WakeEngine()
    for duration in [0.0, -1, .infinity, .nan] {
      #expect(throws: WakeError.invalidDuration) {
        try engine.start(source: .lease, label: "Bad", duration: duration, now: now)
      }
    }
    #expect(engine.holds.isEmpty)
  }

  @Test func extensionRetainsTheOriginalDeadlineAndRejectsIndefinite() throws {
    var engine = WakeEngine()
    let timer = try engine.start(source: .manual, label: "Timer", duration: 60, now: now)
    try engine.extend(id: timer.id, by: 30, now: now.addingTimeInterval(20))
    #expect(engine.holds.first?.expiry == now.addingTimeInterval(90))
    let indefinite = try engine.start(source: .manual, label: "Forever", now: now)
    #expect(throws: WakeError.notTimed) { try engine.extend(id: indefinite.id, by: 30, now: now) }
  }

  @Test func restoreKeepsDeadlinesDropsExpiredAndNeverRestoresClosedLid() throws {
    var source = WakeEngine()
    let expired = try source.start(source: .manual, label: "Old", duration: 60, now: now)
    let timer = try source.start(
      source: .manual, label: "Timer", duration: 600, displayAwake: true, lowPowerOverride: true,
      batteryOverride: true, now: now)
    let lid = try source.start(
      source: .cli, label: "Lid", duration: 600, closedLid: true, now: now)
    let lease = try source.start(source: .lease, label: "Lease", duration: 600, now: now)
    let forever = try source.start(source: .manual, label: "Forever", now: now)
    var engine = WakeEngine()
    engine.stopAll(now: now)
    engine.resumeAutomation()
    let later = now.addingTimeInterval(120)
    engine.restore(holds: source.holds, now: later)
    #expect(!engine.holds.contains { $0.id == expired.id })
    #expect(engine.holds.first { $0.id == timer.id } == timer)
    #expect(engine.holds.first { $0.id == lid.id }?.closedLid == nil)
    #expect(engine.holds.first { $0.id == lid.id }?.expiry == lid.expiry)
    #expect(engine.holds.contains { $0.id == lease.id })
    #expect(engine.holds.contains { $0.id == forever.id })
    engine.restore(holds: source.holds, now: later)
    #expect(engine.holds.count == 4)
  }
}

@Test func userReturnRestorationExcludesHoldsStoppedWhileAway() throws {
  var engine = WakeEngine()
  let kept = try engine.start(source: .manual, label: "kept", duration: 60)
  let ended = try engine.start(source: .lease, label: "ended", duration: 60)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.holds.isEmpty && engine.automationPaused)
  #expect(engine.userReturnRestoration?.holds.count == 2)
  engine.stop(id: ended.id)
  let restored = engine.resumeAfterUserReturn()
  #expect(restored?.holds == [kept] && restored?.wasPaused == false)
  #expect(engine.holds == [kept] && !engine.automationPaused)
  #expect(engine.userReturnRestoration == nil)
  #expect(engine.resumeAfterUserReturn() == nil)
}

@Test func stoppingASuspendedHoldRemembersTheRelease() throws {
  var engine = WakeEngine()
  let runner = try engine.start(source: .runner, label: "job", duration: 60)
  engine.suspendForUserSwitch(capture: true)
  engine.stop(id: runner.id)
  #expect(engine.wasReleased(id: runner.id))
  #expect(engine.resumeAfterUserReturn()?.holds.isEmpty == true)
  engine.stop(id: UUID())
  #expect(engine.snapshot.released.map(\.id) == [runner.id])
}

@Test func stopAllStoppedRecordsActiveAndSuspendedIDsAsReleased() throws {
  var engine = WakeEngine()
  let suspended = try engine.start(source: .runner, label: "job", duration: 60)
  engine.suspendForUserSwitch(capture: true)
  let active = try engine.start(source: .manual, label: "now")
  engine.stopAll(reason: .stopped)
  #expect(engine.wasReleased(id: active.id))
  #expect(engine.wasReleased(id: suspended.id))
  #expect(Set(engine.snapshot.released.map(\.id)) == [active.id, suspended.id])
}

@Test func stopAllForAnAutomaticReasonRecordsNoReleases() throws {
  var engine = WakeEngine()
  let runner = try engine.start(source: .runner, label: "job", duration: 60)
  engine.stopAll(reason: .userSwitch)
  #expect(!engine.wasReleased(id: runner.id))
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.snapshot.released.isEmpty)
}

@Test func releasableHoldsCoverActivePendingAndExcludeManual() throws {
  var engine = WakeEngine()
  let manual = try engine.start(source: .manual, label: "job", duration: 60)
  let pending = try engine.start(source: .lease, label: "job", duration: 60)
  let other = try engine.start(source: .runner, label: "other", duration: 60)
  #expect(engine.releasableHold(id: pending.id) && engine.releasableHold(id: manual.id))
  #expect(engine.releasableHolds(label: "job").map(\.id) == [pending.id])
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.holds.isEmpty)
  #expect(engine.releasableHold(id: pending.id) && engine.releasableHold(id: other.id))
  #expect(engine.releasableHolds(label: "job").map(\.id) == [pending.id])
  #expect(engine.releasableHolds(label: "missing").isEmpty)
  engine.stop(id: pending.id)
  #expect(!engine.releasableHold(id: pending.id))
  #expect(engine.releasableHolds(label: "job").isEmpty)
}

@Test func everyOtherStopPathClearsTheUserReturnRestoration() throws {
  for clear in [
    { (engine: inout WakeEngine) in engine.stopAll() },
    { (engine: inout WakeEngine) in engine.quit() },
    { (engine: inout WakeEngine) in engine.resumeAutomation() },
  ] {
    var engine = WakeEngine()
    try engine.start(source: .manual, label: "a", duration: 60)
    engine.suspendForUserSwitch(capture: true)
    #expect(engine.userReturnRestoration != nil)
    clear(&engine)
    #expect(engine.userReturnRestoration == nil)
    #expect(engine.resumeAfterUserReturn() == nil)
  }
  var engine = WakeEngine()
  try engine.start(source: .manual, label: "a", duration: 60)
  engine.suspendForUserSwitch(capture: false)
  #expect(engine.userReturnRestoration == nil)
}

@Test func repeatedUserSwitchKeepsTheExistingRecordWhenNothingIsActive() throws {
  var engine = WakeEngine()
  try engine.start(source: .manual, label: "a", duration: 60)
  try engine.start(source: .lease, label: "b", duration: 60)
  try engine.start(source: .runner, label: "c", duration: 60)
  engine.suspendForUserSwitch(capture: true)
  let record = engine.userReturnRestoration
  #expect(record?.holds.count == 3)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration == record)
  let restored = engine.resumeAfterUserReturn()
  #expect(restored?.holds.count == 3 && engine.holds.count == 3)
}

@Test func explicitStopAllBeatsAnEarlierUserReturnRecord() throws {
  var engine = WakeEngine()
  try engine.start(source: .manual, label: "a", duration: 60)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration != nil)
  engine.stopAll()
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration == nil)
}

@Test func repeatedUserSwitchMergesAManualHoldIntoThePendingRecord() throws {
  var engine = WakeEngine()
  let a = try engine.start(source: .lease, label: "a", duration: 60)
  let b = try engine.start(source: .runner, label: "b", duration: 120)
  engine.suspendForUserSwitch(capture: true)
  let manual = try engine.start(source: .manual, label: "m", duration: 30)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration?.holds.map(\.id) == [a.id, b.id, manual.id])
  let restored = engine.resumeAfterUserReturn()
  #expect(restored?.wasPaused == false)
  #expect(!engine.automationPaused)
  #expect(engine.holds.count == 3)
  #expect(engine.holds.first { $0.id == a.id }?.expiry == a.expiry)
  #expect(engine.holds.first { $0.id == b.id }?.expiry == b.expiry)
  #expect(engine.holds.contains { $0.id == manual.id })
}

@Test func explicitStopAllBetweenSwitchesLeavesOnlyTheLaterManualHold() throws {
  var engine = WakeEngine()
  try engine.start(source: .lease, label: "a", duration: 60)
  try engine.start(source: .runner, label: "b", duration: 60)
  engine.suspendForUserSwitch(capture: true)
  engine.stopAll()
  let manual = try engine.start(source: .manual, label: "m", duration: 30)
  engine.suspendForUserSwitch(capture: true)
  let restored = engine.resumeAfterUserReturn()
  #expect(restored?.holds.map(\.id) == [manual.id])
  #expect(engine.holds.map(\.id) == [manual.id])
  #expect(engine.automationPaused)
}

@Test func repeatedUserSwitchKeepsTheEarlierPauseStateWhenHoldsWereReleasedAway() throws {
  var engine = WakeEngine()
  let a = try engine.start(source: .lease, label: "a", duration: 60)
  engine.suspendForUserSwitch(capture: true)
  engine.stop(id: a.id)
  #expect(engine.userReturnRestoration?.holds.isEmpty == true)
  let manual = try engine.start(source: .manual, label: "m", duration: 30)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration?.wasPaused == false)
  let restored = engine.resumeAfterUserReturn()
  #expect(restored?.holds.map(\.id) == [manual.id])
  #expect(engine.holds.map(\.id) == [manual.id])
  #expect(!engine.automationPaused)
}

@Test func anEmptyPendingRecordSurvivesARepeatedSwitchAndStillResumesAutomation() throws {
  var engine = WakeEngine()
  let lease = try engine.start(source: .lease, label: "a", duration: 60)
  engine.suspendForUserSwitch(capture: true)
  engine.stop(id: lease.id)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration?.holds.isEmpty == true)
  let restored = engine.resumeAfterUserReturn()
  #expect(restored?.wasPaused == false)
  #expect(!engine.automationPaused)
  #expect(engine.holds.isEmpty)
  #expect(engine.attention == nil)
}

@Test func restoreSkipsADuplicateAppleScriptHoldButNotAManualOne() throws {
  var source = WakeEngine()
  let script = try source.start(source: .appleScript, label: "job", duration: 60)
  let manual = try source.start(source: .manual, label: "job", duration: 60)
  var engine = WakeEngine()
  let active = try engine.start(source: .appleScript, label: "job", duration: 60)
  engine.restore(holds: [script, manual])
  #expect(engine.holds.filter { $0.source == .appleScript } == [active])
  #expect(engine.holds.contains(manual))
  #expect(engine.holds.count == 2)
}

@Test func restoreKeepsALongerAppleScriptHoldWhenTheActiveOneExpiresSooner() throws {
  let now = Date()
  var source = WakeEngine()
  let longer = try source.start(source: .appleScript, label: "job", duration: 3600, now: now)
  var engine = WakeEngine()
  let shorter = try engine.start(source: .appleScript, label: "job", duration: 5, now: now)
  engine.restore(holds: [longer], now: now)
  #expect(engine.holds.contains(shorter))
  #expect(engine.holds.contains(longer))
  #expect(engine.holds.count == 2)
  engine.tick(now: now.addingTimeInterval(10))
  #expect(engine.desiredState.systemAwake)
  #expect(engine.holds == [longer])
}

@Test func restoreKeepsADisplayAwakeAppleScriptHoldWhenTheActiveOneLacksIt() throws {
  let now = Date()
  var source = WakeEngine()
  let display = try source.start(
    source: .appleScript, label: "job", duration: 60, displayAwake: true, now: now)
  var engine = WakeEngine()
  try engine.start(source: .appleScript, label: "job", duration: 60, now: now)
  #expect(!engine.desiredState.displayAwake)
  engine.restore(holds: [display], now: now)
  #expect(engine.holds.count == 2)
  #expect(engine.desiredState.displayAwake)
}

@Test func restoreSkipsATimedAppleScriptHoldCoveredByAnIndefiniteActiveOne() throws {
  let now = Date()
  var source = WakeEngine()
  let timed = try source.start(
    source: .appleScript, label: "job", duration: 60, displayAwake: true, lowPowerOverride: true,
    batteryOverride: true, now: now)
  var engine = WakeEngine()
  let active = try engine.start(
    source: .appleScript, label: "job", displayAwake: true, lowPowerOverride: true,
    batteryOverride: true, now: now)
  engine.restore(holds: [timed], now: now)
  #expect(engine.holds.filter { $0.label == "job" } == [active])
}

@Test func resumeRestoresEveryAppleScriptHoldFromTheBatch() throws {
  var engine = WakeEngine()
  try engine.start(source: .appleScript, label: "job", duration: 60)
  try engine.start(source: .appleScript, label: "job", duration: 60, displayAwake: true)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.holds.isEmpty)
  let restored = engine.resumeAfterUserReturn()
  #expect(restored?.holds.count == 2)
  #expect(engine.holds.count == 2)
  #expect(engine.desiredState.displayAwake)
}

@Test func userSwitchWithNothingCapturableStillResumesAutomationOnReturn() throws {
  var engine = WakeEngine()
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.automationPaused)
  #expect(engine.userReturnRestoration?.holds.isEmpty == true)
  #expect(engine.userReturnRestoration?.wasPaused == false)
  #expect(engine.resumeAfterUserReturn()?.wasPaused == false)
  #expect(!engine.automationPaused)
}

@Test func triggerOnlySessionResumesAutomationAfterUserReturn() throws {
  var engine = WakeEngine()
  try engine.start(source: .trigger, label: "rule", duration: nil)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration?.holds.isEmpty == true)
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration?.wasPaused == false)
  _ = engine.resumeAfterUserReturn()
  #expect(!engine.automationPaused && engine.holds.isEmpty)
}

@Test func userSwitchWhileAlreadyPausedWithNothingCapturableKeepsNoRecord() throws {
  var engine = WakeEngine()
  engine.stopAll()
  engine.suspendForUserSwitch(capture: true)
  #expect(engine.userReturnRestoration == nil)
  #expect(engine.automationPaused)
}

@Test func updatePowerReportsHoldsItRemovedForSafetyOnly() throws {
  var engine = WakeEngine()
  let kept = try engine.start(source: .manual, label: "kept", duration: nil, lowPowerOverride: true)
  let dropped = try engine.start(source: .trigger, label: "rule", duration: nil)
  let expiring = try engine.start(source: .lease, label: "soon", duration: 1)
  let removed = engine.updatePower(
    .init(lowPowerMode: true), now: Date().addingTimeInterval(5))
  #expect(removed == [dropped.id])
  #expect(engine.holds.map(\.id) == [kept.id])
  #expect(!removed.contains(expiring.id))
}

@Test(arguments: [HoldSource.lease, .runner])
func renewingASetAsideLeaseKeepsItFromLapsing(_ source: HoldSource) throws {
  let start = Date(timeIntervalSince1970: 1_800_000_000)
  var engine = WakeEngine()
  let id = try engine.start(source: source, label: "job", duration: 600, now: start).id
  engine.suspendForUserSwitch(capture: true, now: start)
  func refused(at seconds: TimeInterval) {
    #expect(throws: WakeError.automationPaused) {
      try engine.renew(id: id, duration: 600, now: start.addingTimeInterval(seconds))
    }
    #expect(engine.holds.isEmpty && !engine.desiredState.systemAwake)
  }
  func expiry() -> TimeInterval? {
    engine.userReturnRestoration?.holds.first?.expiry?.timeIntervalSince(start)
  }
  // Half or more is left, so there's nothing to save yet.
  refused(at: 300)
  #expect(expiry() == 600)
  refused(at: 301)
  #expect(expiry() == 901)
  refused(at: 900)
  #expect(expiry() == 1500)
  _ = engine.resumeAfterUserReturn(now: start.addingTimeInterval(1499))
  #expect(engine.holds.map(\.id) == [id])
  try engine.renew(id: id, duration: 600, now: start.addingTimeInterval(1499))
}

@Test func aSetAsideLeaseWhoseRenewalsStopStillLapses() throws {
  let start = Date(timeIntervalSince1970: 1_800_000_000)
  var engine = WakeEngine()
  let id = try engine.start(source: .lease, label: "job", duration: 600, now: start).id
  engine.suspendForUserSwitch(capture: true, now: start)
  #expect(throws: WakeError.automationPaused) {
    try engine.renew(id: id, duration: 600, now: start.addingTimeInterval(500))
  }
  #expect(engine.isSetAside(id: id, now: start.addingTimeInterval(1099)))
  #expect(!engine.isSetAside(id: id, now: start.addingTimeInterval(1100)))
  // Once it has lapsed a renew can't revive it.
  #expect(throws: WakeError.holdNotFound) {
    try engine.renew(id: id, duration: 600, now: start.addingTimeInterval(1100))
  }
  _ = engine.resumeAfterUserReturn(now: start.addingTimeInterval(1100))
  #expect(engine.holds.isEmpty)
}

@Test func aSetAsideRenewExtendsOnlyALeaseByAValidDurationAndNeverShortensIt() throws {
  let start = Date(timeIntervalSince1970: 1_800_000_000)
  var engine = WakeEngine()
  let manual = try engine.start(source: .manual, label: "timer", duration: 600, now: start)
  let lease = try engine.start(source: .lease, label: "job", duration: 600, now: start)
  engine.suspendForUserSwitch(capture: true, now: start)
  func renew(_ id: UUID, _ duration: TimeInterval, at seconds: TimeInterval) {
    #expect(throws: WakeError.automationPaused) {
      try engine.renew(id: id, duration: duration, now: start.addingTimeInterval(seconds))
    }
  }
  renew(manual.id, 600, at: 500)
  for invalid in [0, -1, .infinity, .nan, 315_576_001] {
    renew(lease.id, invalid, at: 500)
  }
  renew(lease.id, 100, at: 10)
  #expect(engine.userReturnRestoration?.holds == [manual, lease])
}

@Test func releasingASetAsideLeaseDuringTheSwitchStillEndsIt() throws {
  let start = Date(timeIntervalSince1970: 1_800_000_000)
  var engine = WakeEngine()
  let id = try engine.start(source: .lease, label: "job", duration: 600, now: start).id
  engine.suspendForUserSwitch(capture: true, now: start)
  #expect(throws: WakeError.automationPaused) {
    try engine.renew(id: id, duration: 600, now: start.addingTimeInterval(400))
  }
  engine.stop(id: id, now: start.addingTimeInterval(410))
  #expect(throws: (any Error).self) {
    try engine.renew(id: id, duration: 600, now: start.addingTimeInterval(420))
  }
  _ = engine.resumeAfterUserReturn(now: start.addingTimeInterval(430))
  #expect(engine.holds.isEmpty)
}
