import AppKit
import SwiftUI

/// What the About page shows, read from the bundle with fallbacks for tests and `swift run`.
enum AboutInfo {
  static let repository = "https://github.com/CodesWhat/dilated"
  static let links: [(title: String, detail: String, url: URL)] = [
    (String(localized: "Website"), "dilated.app", URL(string: "https://dilated.app")!),
    (
      String(localized: "Privacy policy"), "dilated.app/privacy",
      URL(string: "https://dilated.app/privacy")!
    ),
    (String(localized: "Source on GitHub"), "CodesWhat/dilated", URL(string: repository)!),
    (
      String(localized: "Report an issue"), String(localized: "Bugs and requests on GitHub."),
      URL(string: repository + "/issues")!
    ),
    (
      String(localized: "License"), String(localized: "MIT."),
      URL(string: repository + "/blob/main/LICENSE")!
    ),
    (
      String(localized: "Third-party notices"), String(localized: "Fonts and adapted code."),
      URL(string: repository + "/blob/main/docs/THIRD-PARTY.md")!
    ),
  ]
  static let fallbackVersion = String(localized: "Development build")
  static let fallbackCopyright = String(localized: "Copyright © CodesWhat. Licensed under MIT.")

  static func version(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String {
    func value(_ key: String) -> String? {
      guard let text = (info?[key] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
        !text.isEmpty
      else { return nil }
      return text
    }
    guard let version = value("DilatedDisplayVersion") ?? value("CFBundleShortVersionString")
    else { return fallbackVersion }
    guard let build = value("CFBundleVersion") else { return version }
    return "\(version) (\(build))"
  }

  static func copyright(_ info: [String: Any]? = Bundle.main.infoDictionary) -> String {
    let text = (info?["NSHumanReadableCopyright"] as? String)?
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text?.isEmpty == false ? text! : fallbackCopyright
  }
}

@MainActor struct AboutSettings: View {
  @Bindable var model: AppModel

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      SettingsGroup(eyebrow: "Dilated") {
        HStack(spacing: 16) {
          Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 64, height: 64)
            .accessibilityHidden(true)
          VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: "Dilated").font(DesignFont.heading(SettingsFont.sheetTitle))
            Text(verbatim: AboutInfo.version()).textSelection(.enabled)
              .foregroundStyle(DesignPalette.ink2)
            Text(verbatim: AboutInfo.copyright()).font(DesignFont.sans(SettingsFont.detail))
              .foregroundStyle(DesignPalette.ink2).fixedSize(horizontal: false, vertical: true)
          }
          Spacer(minLength: 0)
          Button("Copy Version") {
            // The copied line goes into bug reports, so it stays in English.
            #if MAS_CHANNEL
              let channel = "Mac App Store"
            #else
              let channel = "Direct"
            #endif
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(
              "Dilated \(AboutInfo.version()) · \(channel)", forType: .string)
          }
        }
        .settingAnchor(.version)
        #if !MAS_CHANNEL
          SettingsRow(.aboutUpdates, detail: model.updater.statusText) {
            Button("Check for Updates…") { model.updater.checkForUpdates() }
              .disabled(!model.updater.canCheckForUpdates).designColumnControl()
          }
        #endif
      }
      SettingsGroup(eyebrow: "Links") {
        ForEach(AboutInfo.links.indices, id: \.self) { index in
          let link = AboutInfo.links[index]
          SettingsRow(.link(index)) {
            Button("Open Link") { NSWorkspace.shared.open(link.url) }
              .accessibilityLabel("Open \(link.title)").designColumnControl()
          }
        }
      }
      #if !MAS_CHANNEL
        Text(SupportLinks.credits).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(
          DesignPalette.ink2
        )
        .multilineTextAlignment(.center).frame(maxWidth: .infinity)
        .fixedSize(horizontal: false, vertical: true)
      #endif
    }
  }
}
