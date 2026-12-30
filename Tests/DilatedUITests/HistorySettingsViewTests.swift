import DilatedCore
import Foundation
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor struct HistorySettingsViewTests {
    private static let clearAll =
      "Completed reasons and sleep and wake events are removed. Active reasons keep running and their history starts again now."
    private static let clearReasons =
      "Completed reasons are removed. Active reasons keep running and their history starts again now. Use the sleep and wake controls to clear the damaged log."

    @Test(arguments: [false, true], [false, true])
    func clearingHistoryAsksFirstAndKeepsActiveReasons(confirm: Bool, damaged: Bool) async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let powerFile = directory.appendingPathComponent("history-power.jsonl")
      let store = HistoryStore(directory: directory)
      try store.save(history([(.cli, "Finished")], events: damaged ? 0 : 1))
      let bytes = Data("malformed log\n".utf8)
      if damaged { try bytes.write(to: powerFile) }
      let model = pageModel(directory)
      defer { model.shutdown() }
      model.start(duration: 600)
      let holds = model.engine.holds
      let records = model.history.records
      let events = model.history.powerEvents
      let running = model.history.active.map(\.holdID)
      #expect(records.map(\.label) == ["Finished"] && running == holds.map(\.id))
      let page = try await historyPage(model)
      defer { page.close() }
      #expect((try? page.live().find(ViewType.ConfirmationDialog.self)) == nil)

      try page.button("Clear history…").tap()
      try page.render()
      #expect(model.history.records == records && model.history.powerEvents == events)
      let dialog = try page.live().find(ViewType.ConfirmationDialog.self)
      #expect(try dialog.title().string() == "Clear saved history?")
      let message = damaged ? Self.clearReasons : Self.clearAll
      _ = try dialog.message().find(text: message)
      try dialog.actions().find(button: confirm ? "Clear history" : "Cancel").tap()

      #expect(model.history.records == (confirm ? [] : records))
      #expect(model.history.powerEvents == (confirm ? [] : events))
      #expect(model.engine.holds == holds && model.history.active.map(\.holdID) == running)
      let saved = try store.load()
      #expect(saved.records.map(\.label).contains("Finished") != confirm)
      #expect(saved.powerEvents.count == (confirm ? 0 : events.count))
      if damaged { #expect(try Data(contentsOf: powerFile) == bytes) }
    }

    @Test(arguments: [false, true])
    func clearingADamagedLogAsksFirstAndKeepsAwakeHistory(confirm: Bool) async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let powerFile = directory.appendingPathComponent("history-power.jsonl")
      try HistoryStore(directory: directory).save(history([(.cli, "Finished")]))
      let bytes = Data("malformed log\n".utf8)
      try bytes.write(to: powerFile)
      let model = pageModel(directory)
      defer { model.shutdown() }
      let issue = try #require(model.history.powerIssue)
      let records = model.history.records
      let page = try await historyPage(model)
      defer { page.close() }
      #expect(try page.texts().contains(issue))

      try page.button("Clear damaged sleep and wake log…").tap()
      try page.render()
      #expect(try Data(contentsOf: powerFile) == bytes)
      let dialog = try page.live().find(ViewType.ConfirmationDialog.self)
      #expect(try dialog.title().string() == "Clear damaged sleep and wake log?")
      _ = try dialog.message().find(
        text: "This deletes the saved sleep and wake log. Your awake history stays available.")
      try dialog.actions().find(button: confirm ? "Clear sleep and wake log" : "Cancel").tap()
      try page.render()

      #expect((model.history.powerIssue == nil) == confirm)
      #expect(try Data(contentsOf: powerFile) == (confirm ? Data() : bytes))
      #expect(model.history.records == records)
      #expect(try page.texts().contains(issue) != confirm)
      #expect(page.hasButton("Clear damaged sleep and wake log…") != confirm)
      #expect(try page.texts().contains("Finished"))
    }

    @Test func aFailedClearOfADamagedLogShowsItsError() async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      // A folder at the log's path is unreadable as history and can't be overwritten.
      try FileManager.default.createDirectory(
        at: directory.appendingPathComponent("history-power.jsonl"),
        withIntermediateDirectories: false)
      let model = pageModel(directory)
      defer { model.shutdown() }
      let issue = try #require(model.history.powerIssue)
      let page = try await historyPage(model)
      defer { page.close() }
      let prefix = "Couldn't clear the sleep and wake log: "
      #expect(try !page.texts().contains { $0.hasPrefix(prefix) })

      try page.button("Clear damaged sleep and wake log…").tap()
      try page.render()
      try page.live().find(ViewType.ConfirmationDialog.self).actions()
        .find(button: "Clear sleep and wake log").tap()
      try page.render()

      let shown = try page.texts().first { $0.hasPrefix(prefix) }
      #expect((shown?.count ?? 0) > prefix.count)
      #expect(model.history.powerIssue == issue)
      #expect(page.hasButton("Clear damaged sleep and wake log…"))
    }

    @Test func theSourceFilterShowsOnlyThatSourcesReasons() async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      try HistoryStore(directory: directory).save(
        history([(.manual, "By hand"), (.cli, "From shell")]))
      let model = pageModel(directory)
      defer { model.shutdown() }
      let page = try await historyPage(model)
      defer { page.close() }
      let labels: Set<String> = ["By hand", "From shell"]
      func shown() throws -> Set<String> { labels.intersection(try page.texts()) }
      func choose(_ source: String) throws {
        try page.popup("Source").select(value: source)
        try page.render()
      }
      let none = "Nothing recorded from this source."
      #expect(try shown() == labels)

      try choose("cli")
      #expect(try shown() == ["From shell"])
      #expect(try !page.texts().contains(none))
      try choose("manual")
      #expect(try shown() == ["By hand"])
      try choose("url")
      #expect(try shown().isEmpty)
      #expect(try page.texts().contains(none))
      #expect(try !page.texts().contains("No recorded reasons yet."))
      try choose("all")
      #expect(try shown() == labels)
      #expect(try !page.texts().contains(none))
    }

    @Test(arguments: [50, 51])
    func reasonsPastFiftyWaitForShowMore(count: Int) async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      try HistoryStore(directory: directory).save(
        history((0..<count).map { (.cli, "Reason \($0)") }))
      let model = pageModel(directory)
      defer { model.shutdown() }
      let page = try await historyPage(model)
      defer { page.close() }
      // A row's layout alternatives can repeat its text, so count distinct labels.
      func shown() throws -> Set<String> {
        Set(try page.texts().filter { $0.hasPrefix("Reason ") })
      }
      #expect(try shown().count == 50)
      // Newest first, so only the oldest reason is held back.
      #expect(try shown().contains("Reason 0") == (count == 50))
      #expect(page.hasButton("Show more") == (count > 50))
      guard count > 50 else { return }

      try page.button("Show more").tap()
      try page.render()
      #expect(try shown().count == count)
      #expect(try shown().contains("Reason 0"))
      #expect(!page.hasButton("Show more"))
    }

    @Test func showMoreEventsRevealsTheOlderOnes() async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      try HistoryStore(directory: directory).save(history([], events: 26))
      let model = pageModel(directory)
      defer { model.shutdown() }
      let page = try await historyPage(model)
      defer { page.close() }
      func shown() throws -> Int {
        Set(try page.texts().filter { $0.contains("Cause: ") }).count
      }
      #expect(try shown() == 25)

      try page.button("Show more events").tap()
      try page.render()
      #expect(try shown() == 26)
      #expect(try page.texts().contains { $0.contains("Cause: Cause 0\n") })
      #expect(!page.hasButton("Show more events"))
    }

    @Test func turningSavingOffSaysSoAndDisablesPowerRecording() async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      let model = pageModel(directory)
      defer { model.shutdown() }
      let page = try await historyPage(model)
      defer { page.close() }
      let note = "History saving is off, so nothing new is recorded."
      #expect(try !page.texts().contains(note))
      #expect(try !page.toggle("Record sleep and wake").isDisabled())

      try page.toggle("Save awake history").tap()
      try page.render()
      #expect(!model.settings.historyEnabled)
      #expect(try page.texts().contains(note))
      #expect(try page.toggle("Record sleep and wake").isDisabled())
    }

    @Test func aDamagedLogDisablesPowerRecording() async throws {
      let directory = try pageDirectory()
      defer { try? FileManager.default.removeItem(at: directory) }
      try Data("malformed log\n".utf8).write(
        to: directory.appendingPathComponent("history-power.jsonl"))
      let model = pageModel(directory)
      defer { model.shutdown() }
      #expect(model.settings.historyEnabled && model.history.powerIssue != nil)
      let page = try await historyPage(model)
      defer { page.close() }
      #expect(try page.toggle("Record sleep and wake").isDisabled())
    }

    private func historyPage(_ model: AppModel) async throws -> MountedPage<HistorySettings> {
      try await MountedPage(HistorySettings(model: model)) { $0.didAppear = $1 }
    }

    /// Finished reasons a minute apart, oldest first, and wake events a second apart.
    private func history(_ reasons: [(HoldSource, String)], events: Int = 0) throws
      -> SessionHistory
    {
      var history = SessionHistory()
      let now = Date()
      for (index, reason) in reasons.enumerated() {
        let start = now.addingTimeInterval(Double(index - reasons.count) * 60)
        var engine = WakeEngine()
        try engine.start(source: reason.0, label: reason.1, now: start)
        history.receive(engine.takeHistoryEvents(), now: start)
        engine.stopAll(now: start.addingTimeInterval(30))
        history.receive(engine.takeHistoryEvents(), now: start.addingTimeInterval(30))
      }
      for index in 0..<events {
        history.recordPowerEvent(
          .init(
            kind: .wake, at: now.addingTimeInterval(Double(index - events)),
            cause: "Cause \(index)", assertionTypes: []))
      }
      return history
    }
  }
#endif
