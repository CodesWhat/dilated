import AppIntents
import DilatedControl
import DilatedUI
import Foundation

struct StartAwakeIntent: AppIntent {
  static let title: LocalizedStringResource = "Start keeping awake"
  static let description = IntentDescription(
    "Keep the Mac awake, allowing display sleep by default. Stop pauses automation until you resume it in Dilated."
  )
  static var supportedModes: IntentModes { .background }
  @AppDependency var service: AutomationService
  @Parameter(title: "Duration in minutes", description: "Leave empty to keep awake indefinitely.")
  var minutes: Double?
  @Parameter(
    title: "Duration phrase",
    description: "For example 2h30 or until 5pm. Choose either this or minutes.")
  var durationPhrase: String?
  @Parameter(title: "Allow display sleep", default: true) var allowDisplaySleep: Bool
  static var parameterSummary: some ParameterSummary {
    Summary("Keep the Mac awake") {
      \.$minutes
      \.$durationPhrase
      \.$allowDisplaySleep
    }
  }
  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
    let id = try await service.start(
      phrase: durationPhrase, minutes: minutes, displayAwake: !allowDisplaySleep)
    return .result(value: id.uuidString)
  }
}

struct StopAwakeIntent: AppIntent {
  static let title: LocalizedStringResource = "Stop keeping awake"
  static let description = IntentDescription(
    "Stop everything Dilated is keeping awake and pause automation until you choose Resume automation in Dilated."
  )
  static var supportedModes: IntentModes { .background }
  @AppDependency var service: AutomationService
  @MainActor func perform() async throws -> some IntentResult {
    try await service.stop()
    return .result()
  }
}

struct AwakeStatusIntent: AppIntent {
  static let title: LocalizedStringResource = "Get awake status"
  static let description = IntentDescription(
    "Get active holds, deadlines, automation pause and the last observed closed-lid permission state."
  )
  static var supportedModes: IntentModes { .background }
  @AppDependency var service: AutomationService
  @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
    .result(value: try await service.status())
  }
}

struct AwakeHoldEntity: AppEntity {
  static let typeDisplayRepresentation = TypeDisplayRepresentation(name: "Awake hold")
  static let defaultQuery = AwakeHoldQuery()
  let id: UUID
  let label: String
  let expiry: Date?
  init(choice: AwakeHoldChoice) {
    id = choice.id
    label = choice.pickerTitle
    expiry = choice.expiry
  }
  var displayRepresentation: DisplayRepresentation {
    if let expiry {
      return .init(title: "\(label)", subtitle: "Ends \(expiry.formatted())")
    }
    return .init(title: "\(label)", subtitle: "Indefinite")
  }
}

struct AwakeHoldQuery: EnumerableEntityQuery {
  @MainActor func allEntities() async throws -> [AwakeHoldEntity] {
    try await AutomationService.shared.awakeHoldChoices().map(AwakeHoldEntity.init)
  }
  @MainActor func entities(for identifiers: [UUID]) async throws -> [AwakeHoldEntity] {
    let holds = try await Dictionary(uniqueKeysWithValues: allEntities().map { ($0.id, $0) })
    return identifiers.compactMap { holds[$0] }
  }
}

private struct ExtendableHoldOptions: DynamicOptionsProvider {
  @MainActor func results() async throws -> [AwakeHoldEntity] {
    try await AutomationService.shared.awakeHoldChoices(extendableOnly: true).map(
      AwakeHoldEntity.init)
  }
}

struct ExtendAwakeIntent: AppIntent {
  static let title: LocalizedStringResource = "Extend awake hold"
  static let description = IntentDescription("Add minutes to a timed awake hold.")
  static var supportedModes: IntentModes { .background }
  @AppDependency var service: AutomationService
  @Parameter(title: "Hold", optionsProvider: ExtendableHoldOptions()) var hold: AwakeHoldEntity
  @Parameter(title: "Minutes to add", default: 15) var minutes: Double
  static var parameterSummary: some ParameterSummary {
    Summary("Extend \(\.$hold) by \(\.$minutes) min")
  }
  @MainActor func perform() async throws -> some IntentResult {
    try await service.extend(id: hold.id, minutes: minutes)
    return .result()
  }
}

struct SetClosedLidIntent: AppIntent {
  static let title: LocalizedStringResource = "Set closed-lid mode"
  static let description = IntentDescription(
    "Change closed-lid for a specific active hold. Requires closed-lid permission and battery warning review. Never changes future defaults."
  )
  static var supportedModes: IntentModes { .background }
  static var authenticationPolicy: IntentAuthenticationPolicy { .requiresAuthentication }
  @AppDependency var service: AutomationService
  @Parameter(title: "Hold") var hold: AwakeHoldEntity?
  @Parameter(title: "Hold ID", description: "Or use the ID returned by Start keeping awake.")
  var holdID: String?
  @Parameter(title: "Enable closed-lid", default: true) var enabled: Bool
  static var parameterSummary: some ParameterSummary {
    Summary("Set closed-lid for \(\.$hold)") {
      \.$enabled
      \.$holdID
    }
  }
  @MainActor func perform() async throws -> some IntentResult {
    let id: UUID
    if let holdID {
      guard let legacyID = UUID(uuidString: holdID) else {
        throw InputError(String(localized: "Hold ID must be a UUID returned by Dilated."))
      }
      if let hold, hold.id != legacyID {
        throw InputError(String(localized: "Choose a hold or enter its ID."))
      }
      id = legacyID
    } else if let hold {
      id = hold.id
    } else {
      let selected = try await $hold.requestValue("Which awake hold?")
      id = selected.id
    }
    try await service.setClosedLid(id: id, enabled: enabled)
    return .result()
  }
}

struct DilatedShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: StartAwakeIntent(), phrases: ["Keep my Mac awake with \(.applicationName)"],
      shortTitle: "Keep awake", systemImageName: "eye")
    AppShortcut(
      intent: StopAwakeIntent(), phrases: ["Stop keeping awake with \(.applicationName)"],
      shortTitle: "Stop keeping awake", systemImageName: "stop.circle")
    AppShortcut(
      intent: AwakeStatusIntent(), phrases: ["Get my \(.applicationName) awake status"],
      shortTitle: "Awake status", systemImageName: "info.circle")
    AppShortcut(
      intent: ExtendAwakeIntent(), phrases: ["Extend my awake hold with \(.applicationName)"],
      shortTitle: "Extend awake hold", systemImageName: "timer")
    AppShortcut(
      intent: SetClosedLidIntent(), phrases: ["Set closed-lid with \(.applicationName)"],
      shortTitle: "Set closed-lid", systemImageName: "laptopcomputer")
  }
}
