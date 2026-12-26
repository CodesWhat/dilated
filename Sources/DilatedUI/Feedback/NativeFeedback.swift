import AppKit
import DilatedControl
import Foundation
import UserNotifications

@MainActor private final class ForegroundFeedback: NSObject, UNUserNotificationCenterDelegate {
  var onAction: ((UUID, ExpiryAction) -> Void)?

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    guard let action = ExpiryAction(rawValue: response.actionIdentifier),
      let id = UUID(uuidString: response.notification.request.identifier)
    else { return }
    await MainActor.run { self.onAction?(id, action) }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions { [.banner, .list] }
}

@MainActor final class NativeFeedbackService: FeedbackService {
  private var center: UNUserNotificationCenter?
  private let delegate = ForegroundFeedback()
  var onAction: ((UUID, ExpiryAction) -> Void)? {
    didSet {
      delegate.onAction = onAction
      _ = current()
    }
  }
  private let launchID = UUID().uuidString
  private static let expiryCategory = "dilated.expiry"
  static func supportsNotifications(bundleID: String?) -> Bool {
    bundleID == "com.codeswhat.dilated"
  }

  private func current() -> UNUserNotificationCenter? {
    guard Self.supportsNotifications(bundleID: Bundle.main.bundleIdentifier) else { return nil }
    if let center { return center }
    let center = UNUserNotificationCenter.current()
    center.delegate = delegate
    let actions = ExpiryAction.allCases.map {
      UNNotificationAction(
        identifier: $0.rawValue, title: $0.title,
        options: $0 == .end ? [.authenticationRequired, .destructive] : [.authenticationRequired])
    }
    center.setNotificationCategories([
      UNNotificationCategory(
        identifier: Self.expiryCategory, actions: actions,
        intentIdentifiers: [], options: [])
    ])
    let launch = launchID
    center.getDeliveredNotifications { delivered in
      let stale = delivered.map(\.request).filter {
        $0.content.categoryIdentifier == "dilated.expiry"
          && $0.content.userInfo["launch"] as? String != launch
      }
      if !stale.isEmpty {
        UNUserNotificationCenter.current().removeDeliveredNotifications(
          withIdentifiers: stale.map(\.identifier))
      }
    }
    self.center = center
    return center
  }
  func authorization() async -> FeedbackAuthorization {
    guard let center = current() else { return .unavailable }
    let status = await center.notificationSettings().authorizationStatus
    switch status {
    case .authorized, .provisional: return .allowed
    case .notDetermined: return .notDetermined
    default: return .denied
    }
  }
  func requestAuthorization() async throws -> FeedbackAuthorization {
    guard let center = current() else { return .unavailable }
    _ = try await center.requestAuthorization(options: [.alert])
    return await authorization()
  }
  func send(_ notice: FeedbackNotice) async throws {
    guard let center = current() else {
      throw InputError(String(localized: "Open the installed Dilated app to use notifications."))
    }
    let request = UNNotificationRequest(
      identifier: notice.id.uuidString, content: Self.content(notice, launchID: launchID),
      trigger: nil)
    try await center.add(request)
  }
  /// What the notification center is handed for a notice.
  static func content(_ notice: FeedbackNotice, launchID: String) -> UNMutableNotificationContent {
    let content = UNMutableNotificationContent()
    content.title = notice.title
    content.body = notice.body
    content.threadIdentifier = "dilated." + notice.kind.thread
    if case .expiry = notice.kind {
      content.categoryIdentifier = expiryCategory
      content.userInfo["launch"] = launchID
    }
    return content
  }
  func cancel(_ ids: [UUID]) {
    guard let center, !ids.isEmpty else { return }
    center.removePendingNotificationRequests(withIdentifiers: ids.map(\.uuidString))
    center.removeDeliveredNotifications(withIdentifiers: ids.map(\.uuidString))
  }
}

@MainActor struct FeedbackSoundStore {
  let directory: URL
  private var folder: URL { directory.appendingPathComponent("sounds", isDirectory: true) }
  func data(for choice: FeedbackSound) throws -> Data {
    let file: URL
    if let id = choice.customID {
      file = folder.appendingPathComponent(id.uuidString + ".sound")
    } else if let resource = choice.resource,
      let url = Bundle.module.url(
        forResource: resource, withExtension: "wav", subdirectory: "Sounds")
    {
      file = url
    } else {
      throw InputError(String(localized: "The sound couldn't be found."))
    }
    return try Self.readInput(file)
  }
  nonisolated static func readInput(_ file: URL) throws -> Data {
    try CustomAssetFile.read(
      file, notRegular: String(localized: "Choose a regular audio file."),
      tooLarge: String(localized: "Choose a sound up to 2 MB."))
  }
  func save(_ data: Data, name: String) throws -> FeedbackSound {
    guard !data.isEmpty, data.count <= 2_000_000 else {
      throw InputError(String(localized: "Choose a sound up to 2 MB."))
    }
    guard let sound = NSSound(data: data), sound.duration.isFinite,
      (0...10).contains(sound.duration), sound.duration > 0
    else {
      throw InputError(String(localized: "Choose a supported audio file up to 10 seconds long."))
    }
    let id = UUID()
    try CustomAssetFile.write(data, to: folder.appendingPathComponent(id.uuidString + ".sound"))
    let label = String(name.prefix(200))
    // not localized: saved in settings
    return .custom(id: id, name: label.isEmpty ? "Custom sound" : label)
  }
  func remove(_ id: UUID) throws {
    try CustomAssetFile.remove(folder.appendingPathComponent(id.uuidString + ".sound"))
  }
}

@MainActor final class NativeFeedbackSounds: FeedbackSoundPlaying {
  private let store: FeedbackSoundStore
  private var current: NSSound?
  init(directory: URL) { store = FeedbackSoundStore(directory: directory) }
  func play(_ choice: FeedbackSound) throws {
    let data = try store.data(for: choice)
    guard let sound = NSSound(data: data) else {
      throw InputError(String(localized: "The selected sound couldn't be decoded."))
    }
    current?.stop()
    guard sound.play() else {
      throw InputError(String(localized: "The selected sound couldn't be played."))
    }
    current = sound
  }
  func stop() {
    current?.stop()
    current = nil
  }
}
