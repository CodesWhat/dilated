import Foundation
import Testing

/// Internal terms and the names of pages that no longer exist stay out of what the app says.
struct CatalogWordingTests {
  private static let banned = [
    #"\b[Ll]eases?\b"#, #"[Cc]heckpoint"#, #"\b[Ss]egments?\b"#, #"app-managed"#,
    #"\b([Rr]e|[Dd]is)?[Aa]rm(ed|ing|s)?\b"#, #"[Ww]all.?clock"#, #"[Pp]rojection"#,
    "Battery & Safety", "Batterie & Schutz", "Keyboard Shortcuts", "Notifications & Sounds",
    "Why Awake", "Overview", "Closed Lid", "Enable Keep Drives Awake",
    #"Settings → (Automation|Closed|Battery|Menu|Keep|Notifications)"#, "%lldh %lldm",
    #"(?i)battery floor|configured floor|overrides the floor"#, "Untergrenze", #"\b[Gg]lyph"#,
    "Remove button in Settings", "Stop when the screen locks",
  ]

  private struct Catalog: Decodable {
    struct Entry: Decodable { let localizations: [String: Localization]? }
    struct Localization: Decodable { let stringUnit: Unit? }
    struct Unit: Decodable { let value: String }
    let strings: [String: Entry]
  }

  @Test func catalogHasNoInternalTermsOrOldPageNames() throws {
    let file = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("packaging/Localizable.xcstrings")
    let catalog = try JSONDecoder().decode(Catalog.self, from: Data(contentsOf: file))
    #expect(catalog.strings.count > 500)
    for (key, entry) in catalog.strings {
      let texts = [key] + (entry.localizations ?? [:]).values.compactMap { $0.stringUnit?.value }
      for pattern in Self.banned {
        for text in texts {
          #expect(
            text.range(of: pattern, options: .regularExpression) == nil, "\(pattern): \(text)")
        }
      }
    }
  }
}
