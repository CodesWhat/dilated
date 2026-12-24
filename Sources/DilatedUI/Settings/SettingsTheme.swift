// Adapted from CodesWhat/Mouthtype, authored by Scott Benson, relicensed under MIT.
import AppKit
import SwiftUI

/// Colours, type and spacing for Dilated's control panel.
enum SettingsTheme {
  static let controlNS = DesignPalette.NS.ink
  static let control = Color(nsColor: controlNS)

  static let windowSize = NSSize(width: 900, height: 620)
  static let minimumSize = NSSize(width: 860, height: 600)
  static let sidebarWidth: CGFloat = 212
  static let headerHeight: CGFloat = 46
  static let rowMinHeight: CGFloat = 36
  static let rowLabelWidth: CGFloat = 220
}

/// Every point size the Settings window uses. Nothing may go below `minimum`.
enum SettingsFont {
  static let minimum: CGFloat = 10
  static let sansName = FontRegistry.sansNames[0]
  static let displayName = FontRegistry.displayName
  static let monoName = FontRegistry.monoName

  static let wordmark: CGFloat = 28
  static let title: CGFloat = 22
  static let headerDescription: CGFloat = 12.5
  static let body: CGFloat = 13
  static let detail: CGFloat = 11.5
  static let eyebrow: CGFloat = 10
  static let footer: CGFloat = 10

  static let all: [CGFloat] = [wordmark, title, headerDescription, body, detail, eyebrow, footer]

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
    VStack(alignment: .leading, spacing: 2) {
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
      HStack(alignment: .center, spacing: 14) {
        label.frame(
          minWidth: SettingsTheme.rowLabelWidth, idealWidth: SettingsTheme.rowLabelWidth,
          maxWidth: .infinity, alignment: .leading)
        controlRow.layoutPriority(1)
      }
      VStack(alignment: .leading, spacing: 6) {
        label.frame(maxWidth: .infinity, alignment: .leading)
        controlRow
      }
    }
    .frame(minHeight: SettingsTheme.rowMinHeight - 8)
  }
}

/// Plain secondary text row inside a group (notes, warnings), wrapping at any width.
struct SettingsNote: View {
  private let text: String
  private let tone: Color

  init(text: LocalizedStringResource, tone: Color = .secondary) {
    self.init(verbatim: String(localized: text), tone: tone)
  }
  init(verbatim text: String, tone: Color = .secondary) {
    self.text = text
    self.tone = tone
  }

  var body: some View {
    Text(text).font(SettingsFont.sans(SettingsFont.detail)).foregroundStyle(tone)
      .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// Labelled control rows with the printed rules and square corners of the Gas Station pack.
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
    VStack(alignment: .leading, spacing: 0) {
      Text(eyebrow).font(SettingsFont.mono(SettingsFont.eyebrow)).tracking(1)
        .foregroundStyle(DesignPalette.ink2)
        .padding(.horizontal, 12).padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
      Rectangle().fill(DesignPalette.hair).frame(height: 1)
      Group(subviews: content()) { rows in
        VStack(spacing: 0) {
          ForEach(rows) { row in
            row.padding(.horizontal, 12).padding(.vertical, 8)
              .frame(maxWidth: rows.count > 1 ? .infinity : nil)
              .padding(.top, row.id == rows.first?.id ? 0 : 1)
              .overlay(alignment: .top) {
                if row.id != rows.first?.id {
                  Rectangle().fill(DesignPalette.hair2).frame(height: 1).padding(.horizontal, 12)
                }
              }
          }
        }
      }
      .background(DesignPalette.surface)
      if let footer {
        Text(footer).font(SettingsFont.sans(SettingsFont.detail)).foregroundStyle(
          DesignPalette.ink2
        )
        .fixedSize(horizontal: false, vertical: true).padding(12)
      }
    }
    .background(DesignPalette.surface).clipShape(RoundedRectangle(cornerRadius: 4))
    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(DesignPalette.hair, lineWidth: 1))
  }
}

/// Set false by `DesignPage`, which owns the scrolling, so a hosted `SettingsForm` page lays out in place instead of nesting a scroll view.
extension EnvironmentValues {
  @Entry var settingsFormScrolls = true
}

/// The scrolling page body: groups stacked 14 pt apart. Inside a `DesignPage` it only stacks, with no margins of its own.
struct SettingsForm<Content: View>: View {
  @Environment(\.settingsFormScrolls) private var scrolls
  @ViewBuilder var content: () -> Content

  var body: some View {
    if scrolls {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) { content() }
          .padding(.horizontal, 24).padding(.top, 6).padding(.bottom, 16).frame(
            maxWidth: .infinity, alignment: .leading)
      }
    } else {
      VStack(alignment: .leading, spacing: 14) { content() }.frame(
        maxWidth: .infinity, alignment: .leading)
    }
  }
}
