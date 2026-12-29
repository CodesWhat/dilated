import DilatedCore
import Foundation
import Testing
import ViewInspector

@testable import DilatedUI

#if DEBUG
  @MainActor struct FeedbackSettingsViewTests {
    @Test(arguments: [FeedbackAuthorization.allowed, .denied])
    func turningNotificationsOnNeedsPermission(_ answer: FeedbackAuthorization) async throws {
      let fake = FakeFeedback()
      fake.permission = .notDetermined
      fake.answer = answer
      let page = try await FeedbackPage(fake)
      defer { page.close() }
      #expect(try page.mounted.texts().contains("Not requested"))
      #expect(fake.requests == 0)
      let refusal = "Notifications aren't allowed. You can change this in macOS Settings."

      try page.mounted.toggle("Show notifications").tap()
      #expect(
        try await stallTolerantWait {
          fake.requests == 1 && !page.model.feedback.requestingPermission
        })
      let allowed = answer == .allowed
      #expect(
        try await stallTolerantWait { page.model.settings.feedback.notifications == allowed })
      try page.mounted.render()

      #expect(try page.mounted.toggle("Show notifications").isOn() == allowed)
      #expect(try page.mounted.texts().contains(answer.title))
      #expect(try page.mounted.texts().contains(refusal) != allowed)
      #expect(try page.mounted.button("Test notification").isDisabled() != allowed)
    }

    @Test func turningNotificationsOffNeverAsks() async throws {
      let fake = FakeFeedback()
      let page = try await FeedbackPage(fake) { $0.notifications = true }
      defer { page.close() }
      #expect(try page.mounted.toggle("Show notifications").isOn())

      try page.mounted.toggle("Show notifications").tap()
      try page.mounted.render()

      #expect(!page.model.settings.feedback.notifications)
      #expect(try !page.mounted.toggle("Show notifications").isOn())
      #expect(fake.requests == 0)
    }

    @Test func theToggleIsDisabledWhileARequestIsPending() async throws {
      let fake = FakeFeedback()
      fake.permission = .notDetermined
      fake.holdsRequest = true
      let page = try await FeedbackPage(fake)
      defer { page.close() }
      #expect(try !page.mounted.toggle("Show notifications").isDisabled())

      try page.mounted.toggle("Show notifications").tap()
      #expect(try await stallTolerantWait { fake.pending != nil })
      try page.mounted.render()
      #expect(try page.mounted.toggle("Show notifications").isDisabled())

      fake.finishRequest(.allowed)
      #expect(try await stallTolerantWait { page.model.settings.feedback.notifications })
      try page.mounted.render()
      #expect(try !page.mounted.toggle("Show notifications").isDisabled())
    }

    @Test(
      arguments: [false, true],
      [FeedbackAuthorization.allowed, .denied, .notDetermined])
    func testNotificationNeedsTheSettingAndPermission(
      on: Bool, permission: FeedbackAuthorization
    ) async throws {
      let fake = FakeFeedback()
      fake.permission = permission
      let page = try await FeedbackPage(fake) { $0.notifications = on }
      defer { page.close() }
      let enabled = on && permission == .allowed
      let button = try page.mounted.button("Test notification")
      #expect(button.isDisabled() != enabled)
      guard enabled else { return }

      try button.tap()
      #expect(try await stallTolerantWait { !fake.notices.isEmpty })
      #expect(fake.notices.map(\.body) == ["Notifications are ready."])
      #expect(fake.requests == 0)
    }

    @Test(arguments: FeedbackCue.allCases)
    func choosingASoundChangesOnlyItsCue(_ cue: FeedbackCue) async throws {
      let fake = FakeFeedback()
      let page = try await FeedbackPage(fake)
      defer { page.close() }
      let name = String(localized: cue.title)
      let choice: FeedbackSound = cue == .start ? .rest : .awake
      var expected = page.model.settings.feedback

      try page.mounted.popup("\(name) sound").select(value: FeedbackSound?.some(choice))
      expected[keyPath: cue.choice] = choice
      expected[keyPath: cue.enabled] = true
      #expect(page.model.settings.feedback == expected)

      try page.mounted.render()
      try page.mounted.popup("\(name) sound").select(value: FeedbackSound?.none)
      expected[keyPath: cue.enabled] = false
      #expect(page.model.settings.feedback == expected)
      #expect(fake.played.isEmpty)
    }

    @Test func aFailedSoundChangeShowsItsError() async throws {
      let fake = FakeFeedback()
      let page = try await FeedbackPage(fake)
      defer { page.close() }
      let before = page.model.settings.feedback
      try blockSettings(in: page.directory)
      var expected = ""
      do { try page.model.setFeedbackSound(.rest, for: .start) } catch {
        expected = error.localizedDescription
      }
      try #require(!expected.isEmpty)
      #expect(try !page.mounted.texts().contains(expected))

      try page.mounted.popup("Start sound").select(value: FeedbackSound?.some(.rest))
      try page.mounted.render()

      #expect(try page.mounted.texts().contains(expected))
      #expect(page.model.settings.feedback == before)
    }

    @Test(arguments: FeedbackCue.allCases)
    func previewPlaysTheCuesChosenSound(_ cue: FeedbackCue) async throws {
      let fake = FakeFeedback()
      // Each cue gets a sound other than its default.
      let page = try await FeedbackPage(fake) {
        $0.startChoice = .rest
        $0.endChoice = .extended
        $0.extendChoice = .awake
      }
      defer { page.close() }
      let label = "Preview \(String(localized: cue.title)) sound"

      try page.mounted.live().find(ViewType.Button.self) {
        try $0.accessibilityLabel().string() == label
      }.tap()

      #expect(fake.played == [page.model.settings.feedback[keyPath: cue.choice]])
    }

    @Test func theWarningLeadTimeNeedsExpiryWarnings() async throws {
      let page = try await FeedbackPage(FakeFeedback())
      defer { page.close() }
      func stepper() throws -> InspectableView<ViewType.Stepper> {
        try page.mounted.live().find(ViewType.Stepper.self) {
          try $0.accessibilityLabel().string() == "Time before the hold ends"
        }
      }
      #expect(try stepper().isDisabled())

      try page.mounted.toggle("Warn before a timed hold ends").tap()
      try page.mounted.render()
      #expect(page.model.settings.feedback.expiryWarnings)
      #expect(try !stepper().isDisabled())
    }

    @Test func theReminderSaysOffOrHowOften() async throws {
      let page = try await FeedbackPage(FakeFeedback())
      defer { page.close() }
      #expect(try page.mounted.texts().contains("Off"))
      #expect(try !page.mounted.texts().contains { $0.hasPrefix("Every ") })

      page.model.settings.feedback.reminderMinutes = 15
      try page.mounted.render()
      #expect(try page.mounted.texts().contains("Every 15 min"))
    }
  }

  @MainActor private final class FeedbackPage {
    let directory: URL
    let model: AppModel
    let mounted: MountedPage<FeedbackSettingsView>

    init(_ fake: FakeFeedback, configure: (inout FeedbackSettings) -> Void = { _ in }) async throws
    {
      directory = try pageDirectory()
      let model = pageModel(directory)
      self.model = model
      // Replaced before anything asks it, so macOS is never asked and nothing is audible.
      model.feedback = FeedbackController(service: fake, sounds: fake)
      var feedback = model.settings.feedback
      configure(&feedback)
      model.settings.feedback = feedback
      mounted = try await MountedPage(FeedbackSettingsView(model: model)) { $0.didAppear = $1 }
      #expect(try await stallTolerantWait { model.feedback.permission != .unknown })
      try mounted.render()
    }
    func close() {
      mounted.close()
      model.shutdown()
      try? FileManager.default.removeItem(at: directory)
    }
  }

  @MainActor private final class FakeFeedback: FeedbackService, FeedbackSoundPlaying {
    var permission = FeedbackAuthorization.allowed
    var answer = FeedbackAuthorization.allowed
    var holdsRequest = false
    private(set) var pending: CheckedContinuation<FeedbackAuthorization, Never>?
    private(set) var requests = 0
    private(set) var notices: [FeedbackNotice] = []
    private(set) var played: [FeedbackSound] = []

    func authorization() async -> FeedbackAuthorization { permission }
    func requestAuthorization() async throws -> FeedbackAuthorization {
      requests += 1
      if holdsRequest { return await withCheckedContinuation { pending = $0 } }
      permission = answer
      return answer
    }
    func finishRequest(_ value: FeedbackAuthorization) {
      permission = value
      pending?.resume(returning: value)
      pending = nil
    }
    func send(_ notice: FeedbackNotice) async throws { notices.append(notice) }
    func cancel(_ ids: [UUID]) {}
    func play(_ choice: FeedbackSound) throws { played.append(choice) }
    func stop() {}
  }
#endif
