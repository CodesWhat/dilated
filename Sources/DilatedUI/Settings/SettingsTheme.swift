// Adapted from CodesWhat/Mouthtype, authored by Scott Benson, relicensed under MIT.
import AppKit
import SwiftUI

/// Colours, type and spacing for Dilated's control panel.
enum SettingsTheme {
  static let controlNS = DesignPalette.NS.ink
  static let control = Color(nsColor: controlNS)

  /// The size the window opens at, and the smallest it resizes to. Both shrink on a smaller screen.
  static let windowSize = NSSize(width: 1100, height: 760)
  static let minimumSize = NSSize(width: 900, height: 620)
  static let sidebarWidth: CGFloat = 232
  static let sidebarRowMinHeight: CGFloat = 30
  static let sidebarIconSize: CGFloat = 15
  static let sidebarIconColumn: CGFloat = 20
  static let contentMaxWidth: CGFloat = 800
  static let pageMargin: CGFloat = 32
  static let groupSpacing: CGFloat = 24
  static let cornerRadius: CGFloat = 8
  static let rowMinHeight: CGFloat = 48
  static let rowPaddingHorizontal: CGFloat = 16
  static let rowPaddingVertical: CGFloat = 12
  static let rowTextSpacing: CGFloat = 3
  static let rowLabelWidth: CGFloat = 200

  /// `size`, cut down to what fits in `visible` (a screen's visible frame).
  static func fitted(_ size: NSSize, visible: NSSize?) -> NSSize {
    guard let visible else { return size }
    return NSSize(
      width: min(size.width, visible.width), height: min(size.height, visible.height))
  }
}

/// Every point size the Settings window and its sheets use. Text that is read stays at `minimum`
/// or above.
enum SettingsFont {
  static let minimum: CGFloat = 12
  static let chartAxis: CGFloat = 12
  static let sansName = FontRegistry.sansNames[0]
  static let displayName = FontRegistry.displayName
  static let monoName = FontRegistry.monoName

  static let wordmark: CGFloat = 38
  static let title: CGFloat = 38
  static let sheetTitle: CGFloat = 28
  static let stat: CGFloat = 28
  static let keyDisplay: CGFloat = 20
  static let headerDescription: CGFloat = 15
  static let body: CGFloat = 15
  static let sidebarItem: CGFloat = 14.5
  static let detail: CGFloat = 13
  static let groupHeading: CGFloat = 13
  static let footer: CGFloat = 13
  static let sidebarSection: CGFloat = 12

  static let all: [CGFloat] = [
    wordmark, title, sheetTitle, stat, keyDisplay, headerDescription, body, sidebarItem, detail,
    groupHeading, footer, sidebarSection, chartAxis,
  ]

  static func sans(_ size: CGFloat) -> Font { .custom(sansName, size: max(size, minimum)) }
  static func heading(_ size: CGFloat) -> Font { .custom(displayName, size: max(size, minimum)) }
  static func mono(_ size: CGFloat) -> Font { .custom(monoName, size: max(size, minimum)) }
}

/// One row of a grouped form: title and optional detail on the left, controls on the right. Text wraps, never truncates.
/// Fixed text is a `LocalizedStringResource`; text the user typed, macOS reported or a model built goes through
/// `verbatim`. Both render as plain text, so nothing is read as Markdown.
/// The label column keeps at least `rowLabelWidth`; when the controls don't fit beside it they wrap below the label.
/// Callers keep buttons and popups at their intrinsic size with `.fixedSize()`; nothing is elided, the row grows or wraps instead.
struct SettingsRow<Controls: View>: View {
  private let title: String
  private let detail: String?
  private let controls: () -> Controls

  // No optional resource parameters here: Swift extracts only the first branch of a ternary that
  // fills an optional one.
  init(title: LocalizedStringResource, @ViewBuilder controls: @escaping () -> Controls) {
    self.init(verbatim: String(localized: title), controls: controls)
  }
  init(
    title: LocalizedStringResource, detail: LocalizedStringResource,
    @ViewBuilder controls: @escaping () -> Controls
  ) {
    self.init(
      verbatim: String(localized: title), verbatimDetail: String(localized: detail),
      controls: controls)
  }
  init(
    title: LocalizedStringResource, verbatimDetail: String?,
    @ViewBuilder controls: @escaping () -> Controls
  ) {
    self.init(
      verbatim: String(localized: title), verbatimDetail: verbatimDetail, controls: controls)
  }
  init(
    verbatim title: String, detail: LocalizedStringResource,
    @ViewBuilder controls: @escaping () -> Controls
  ) {
    self.init(verbatim: title, verbatimDetail: String(localized: detail), controls: controls)
  }
  init(
    verbatim title: String, verbatimDetail: String? = nil,
    @ViewBuilder controls: @escaping () -> Controls
  ) {
    self.title = title
    detail = verbatimDetail
    self.controls = controls
  }

  private var label: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.rowTextSpacing) {
      Text(title).font(SettingsFont.sans(SettingsFont.body)).fixedSize(
        horizontal: false, vertical: true)
      if let detail, !detail.isEmpty {
        Text(detail).font(SettingsFont.sans(SettingsFont.detail)).foregroundStyle(
          DesignPalette.ink2
        )
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  private var controlRow: some View { HStack(spacing: 8) { controls() } }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: 16) {
        label.frame(
          minWidth: SettingsTheme.rowLabelWidth, idealWidth: SettingsTheme.rowLabelWidth,
          maxWidth: .infinity, alignment: .leading)
        controlRow.layoutPriority(1)
      }
      VStack(alignment: .leading, spacing: 8) {
        label.frame(maxWidth: .infinity, alignment: .leading)
        controlRow
      }
    }
    .frame(minHeight: SettingsTheme.rowMinHeight - 2 * SettingsTheme.rowPaddingVertical)
  }
}

/// Plain secondary text row inside a group (notes, warnings), wrapping at any width.
struct SettingsNote: View {
  private let text: String
  private let tone: Color

  init(text: LocalizedStringResource, tone: Color = DesignPalette.ink2) {
    self.init(verbatim: String(localized: text), tone: tone)
  }
  init(verbatim text: String, tone: Color = DesignPalette.ink2) {
    self.text = text
    self.tone = tone
  }

  var body: some View {
    Text(text).font(SettingsFont.sans(SettingsFont.detail)).foregroundStyle(tone)
      .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Labelled control rows on one hairline-edged surface, under a heading that sits outside it.
struct SettingsGroup<Content: View>: View {
  private let eyebrow: String
  private let footer: String?
  private let content: () -> Content

  init(eyebrow: LocalizedStringResource, @ViewBuilder content: @escaping () -> Content) {
    self.eyebrow = String(localized: eyebrow)
    footer = nil
    self.content = content
  }
  init(
    eyebrow: LocalizedStringResource, footer: LocalizedStringResource,
    @ViewBuilder content: @escaping () -> Content
  ) {
    self.eyebrow = String(localized: eyebrow)
    self.footer = String(localized: footer)
    self.content = content
  }
  init(verbatim eyebrow: String, @ViewBuilder content: @escaping () -> Content) {
    self.eyebrow = eyebrow
    footer = nil
    self.content = content
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(eyebrow).font(DesignFont.sans(SettingsFont.groupHeading, .semibold))
        .foregroundStyle(DesignPalette.ink)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
      Group(subviews: content()) { rows in
        VStack(spacing: 0) {
          ForEach(rows) { row in
            row.padding(.horizontal, SettingsTheme.rowPaddingHorizontal)
              .padding(.vertical, SettingsTheme.rowPaddingVertical)
              .frame(
                maxWidth: .infinity, minHeight: SettingsTheme.rowMinHeight, alignment: .leading
              )
              .padding(.top, row.id == rows.first?.id ? 0 : 1)
              .overlay(alignment: .top) {
                if row.id != rows.first?.id {
                  Rectangle().fill(DesignPalette.hair2).frame(height: 1)
                    .padding(.horizontal, SettingsTheme.rowPaddingHorizontal)
                }
              }
          }
        }
      }
      .settingsSurface()
      if let footer {
        Text(footer).font(SettingsFont.sans(SettingsFont.footer)).foregroundStyle(
          DesignPalette.ink2
        )
        .fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

extension View {
  /// The one surface behind groups, notes and cards.
  func settingsSurface() -> some View {
    let shape = RoundedRectangle(cornerRadius: SettingsTheme.cornerRadius)
    return background(DesignPalette.surface).clipShape(shape)
      .overlay(shape.strokeBorder(DesignPalette.hair, lineWidth: 1))
  }
}

/// Set false by `DesignPage`, which owns the scrolling, so a hosted `SettingsForm` page lays out in place instead of nesting a scroll view.
extension EnvironmentValues {
  @Entry var settingsFormScrolls = true
}

/// The scrolling page body: groups stacked `groupSpacing` apart. Inside a `DesignPage` it only stacks, with no margins of its own.
struct SettingsForm<Content: View>: View {
  @Environment(\.settingsFormScrolls) private var scrolls
  @ViewBuilder var content: () -> Content

  var body: some View {
    if scrolls {
      ScrollView {
        VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) { content() }
          .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 16).frame(
            maxWidth: .infinity, alignment: .leading)
      }
    } else {
      VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) { content() }.frame(
        maxWidth: .infinity, alignment: .leading)
    }
  }
}
