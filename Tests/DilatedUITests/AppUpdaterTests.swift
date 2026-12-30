import DilatedUpdates
import Foundation
import Observation
import Testing

@testable import DilatedUI

@MainActor struct AppUpdaterTests {
  @Test func startupReportsUnavailableDriverToExistingConsumers() {
    let driver = UpdateDriverFixture()
    driver.canCheckForUpdates = false
    let updater = AppUpdater(driver: driver, activity: { .idle })
    #expect(updater.canCheckForUpdates)
    var changes = 0
    updater.onChange = { changes += 1 }
    updater.start()
    #expect(!updater.canCheckForUpdates)
    #expect(changes == 1)
  }

  @Test func installationWaitsForClosedLidAndHelperWork() {
    let activity = UpdateActivityFixture()
    let driver = UpdateDriverFixture()
    let updater = AppUpdater(driver: driver, activity: { activity.value })
    updater.start()
    #expect(driver.starts == 1)
    for value in [UpdateActivity.closedLid, .helperChange, .recovering] {
      activity.value = value
      updater.refreshActivity()
      #expect(!updater.canCheckForUpdates)
    }
    var installs = 0
    #expect(updater.postponeInstallation { installs += 1 })
    #expect(!updater.blocksNewWork && !updater.installStaged)
    #expect(installs == 0)
    activity.value = .idle
    updater.refreshActivity()
    #expect(updater.blocksNewWork && updater.installStaged)
    #expect(installs == 1)
    updater.refreshActivity()
    #expect(installs == 1)
  }

  @Test func scheduledUpdateNotifiesAndSurvivesTheCheckItPromptsUntilTheCycleFinishes() {
    let driver = UpdateDriverFixture()
    let updater = AppUpdater(driver: driver, activity: { .idle })
    updater.start()
    var changes = 0
    updater.onChange = { changes += 1 }
    updater.updateAvailable()
    #expect(updater.hasUpdate)
    #expect(changes == 1)
    updater.checkForUpdates()
    #expect(updater.hasUpdate)
    updater.updateFinished(error: nil)
    #expect(!updater.hasUpdate)
    #expect(changes == 2)
  }

  @Test func cancellationClearsDeferredInstallationAndAllowsWorkAgain() {
    let activity = UpdateActivityFixture()
    let updater = AppUpdater(driver: UpdateDriverFixture(), activity: { activity.value })
    updater.start()
    activity.value = .closedLid
    var installed = false
    #expect(updater.postponeInstallation { installed = true })
    updater.updateFinished(error: nil)
    activity.value = .idle
    updater.refreshActivity()
    #expect(!installed)
    #expect(!updater.blocksNewWork)
    #expect(updater.canCheckForUpdates)
    #expect(!updater.postponeInstallation {})
    #expect(updater.blocksNewWork)
    updater.updateFinished(error: nil)
    #expect(!updater.blocksNewWork)
  }

  @Test func aRefusedRelaunchKeepsTheInstallStagedUntilTheCycleFinishes() {
    let updater = AppUpdater(driver: UpdateDriverFixture(), activity: { .idle })
    updater.start()
    #expect(!updater.postponeInstallation {})
    var changes = 0
    var unblocks = 0
    updater.onChange = { changes += 1 }
    updater.onUnblock = { unblocks += 1 }
    updater.relaunchRefused()
    #expect(!updater.blocksNewWork && updater.installStaged)
    #expect(changes == 1 && unblocks == 1)
    #expect(updater.statusText == "The update is ready. Quit Dilated to install it.")
    // Sparkle answers a check during the same cycle by bringing its install button back.
    #expect(updater.canCheckForUpdates)
    updater.checkForUpdates()
    #expect(updater.installStaged)
    updater.updateFinished(error: nil)
    #expect(!updater.installStaged && !updater.blocksNewWork)
    #expect(updater.statusText != "The update is ready. Quit Dilated to install it.")
    #expect(unblocks == 1)
  }

  @Test func driverStartFailureIsShownAndCanBeRetried() {
    let driver = UpdateDriverFixture()
    driver.startError = NSError(
      domain: "Fixture", code: 7,
      userInfo: [NSLocalizedDescriptionKey: "Couldn't start the updater."])
    let updater = AppUpdater(driver: driver, activity: { .idle })
    updater.start()
    #expect(driver.starts == 1)
    #expect(updater.errorMessage == "Couldn't start the updater.")
    #expect(updater.statusText == "Couldn't start the updater.")
    driver.startError = nil
    updater.start()
    #expect(driver.starts == 2)
    #expect(updater.errorMessage == nil)
  }

  @Test func failedUpdateCycleShowsErrorAndUnblocksWork() {
    let updater = AppUpdater(driver: UpdateDriverFixture(), activity: { .idle })
    updater.start()
    #expect(!updater.postponeInstallation {})
    #expect(updater.blocksNewWork)
    let failure = NSError(
      domain: "Fixture", code: 9, userInfo: [NSLocalizedDescriptionKey: "The download failed."])
    updater.updateFinished(error: failure)
    #expect(!updater.blocksNewWork)
    #expect(updater.canCheckForUpdates)
    #expect(updater.errorMessage == "The download failed.")
    #expect(updater.statusText == "The download failed.")
  }

  @Test func closedLidCheckErrorIsSuppressedAfterCompletion() throws {
    let activity = UpdateActivityFixture()
    let updater = AppUpdater(driver: UpdateDriverFixture(), activity: { activity.value })
    updater.start()
    let idleText = updater.statusText
    activity.value = .closedLid
    updater.refreshActivity()
    let blocked = #expect(throws: NSError.self) { try updater.mayCheckForUpdates() }
    let error = try #require(blocked)
    #expect(error.domain == "DilatedUpdates")
    #expect(error.code == 1)
    updater.updateFinished(error: error)
    #expect(updater.errorMessage == nil)
    activity.value = .idle
    updater.refreshActivity()
    #expect(updater.statusText == idleText)
  }

  @Test func launchPolicyRequiresAReleaseBundleWithSignedFeedConfiguration() {
    let info: [String: Any] = [
      "SUFeedURL": "https://dilated.app/updates/appcast.xml",
      "SUPublicEDKey": "ehOxBirzN5y9MqUzYKsrYwgn4MAle82Z3rQIvYpZlhY=",
      "SURequireSignedFeed": true, "SUVerifyUpdateBeforeExtraction": true,
      "SURequireFeedBundleIdentifier": true, "SUAllowsPackageUpdates": false,
      "SUAllowsKeyRotationBeforeExtraction": false,
      "DilatedUpdatesEnabled": true,
    ]
    let bundle = URL(fileURLWithPath: "/Applications/Dilated.app")
    #expect(UpdateLaunchPolicy.allows(arguments: ["DilatedApp"], bundleURL: bundle, info: info))
    for key in [
      "SUPublicEDKey", "SURequireSignedFeed", "SUVerifyUpdateBeforeExtraction",
      "SURequireFeedBundleIdentifier", "SUAllowsPackageUpdates",
      "SUAllowsKeyRotationBeforeExtraction", "DilatedUpdatesEnabled",
    ] {
      var invalid = info
      invalid.removeValue(forKey: key)
      #expect(
        !UpdateLaunchPolicy.allows(arguments: ["DilatedApp"], bundleURL: bundle, info: invalid))
    }
    for (key, value) in [
      ("SURequireFeedBundleIdentifier", false), ("SUAllowsPackageUpdates", true),
      ("SUAllowsKeyRotationBeforeExtraction", true),
    ] {
      var invalid = info
      invalid[key] = value
      #expect(
        !UpdateLaunchPolicy.allows(arguments: ["DilatedApp"], bundleURL: bundle, info: invalid))
    }
    #expect(
      !UpdateLaunchPolicy.allows(
        arguments: ["DilatedApp", "--settings"], bundleURL: bundle, info: info))
    #expect(
      !UpdateLaunchPolicy.allows(
        arguments: ["DilatedApp"], bundleURL: URL(fileURLWithPath: "/tmp/debug"), info: info))
  }
}

@MainActor @Observable private final class UpdateActivityFixture {
  var value = UpdateActivity.idle
}

@MainActor private final class UpdateDriverFixture: UpdateDriving {
  weak var delegate: (any UpdateDriverDelegate)?
  var onChange: (() -> Void)?
  var canCheckForUpdates = true
  var automaticallyChecksForUpdates = false
  var starts = 0
  var startError: (any Error)?
  func start() throws {
    starts += 1
    if let startError { throw startError }
  }
  func checkForUpdates() {}
}
