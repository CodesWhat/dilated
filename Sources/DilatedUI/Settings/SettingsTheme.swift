// Adapted from CodesWhat/Mouthtype, authored by Scott Benson, relicensed under MIT.
import AppKit
import SwiftUI

/// Colours, type and spacing for Dilated's control panel.
enum SettingsTheme {
  static let controlNS = DesignPalette.NS.ink
  static let control = Color(nsColor: controlNS)

  /// The size the window opens at, and the smallest it resizes to. Both shrink on a smaller screen.
  static let windowSize = NSSize(width: 1200, height: 820)
  static let minimumSize = NSSize(width: 900, height: 620)

  static let sidebarWidth: CGFloat = 224
  static let sidebarRowHeight: CGFloat = 40
  static let sidebarIconSize: CGFloat = 16
  static let sidebarIconColumn: CGFloat = 20

  /// The page panel, inset from the window's top, right and bottom edges.
  static let pageTopInset: CGFloat = 48
  static let pageEdgeInset: CGFloat = 8
  static let pageRadius: CGFloat = 12
  static let contentMaxWidth: CGFloat = 800
  static let pageMargin: CGFloat = 36
  static let awakeMargin: CGFloat = 44
  static let pageTop: CGFloat = 44
  static let pageBottom: CGFloat = 40

  static let panelSize = NSSize(width: 1000, height: 680)
  static let panelMargin: CGFloat = 16
  static let panelRadius: CGFloat = 14
  static let paneMargin: CGFloat = 48

  static let groupSpacing: CGFloat = 24
  static let cornerRadius: CGFloat = 8
  static let surfaceRadius: CGFloat = 12
  static let rowMinHeight: CGFloat = 72
  static let rowPaddingVertical: CGFloat = 12
  static let rowTextSpacing: CGFloat = 2
  static let rowLabelWidth: CGFloat = 200
  static let controlColumn: CGFloat = 184
  static let controlHeight: CGFloat = 36

  /// Where the Settings panel sits in a window of `size`: `panelSize` in the middle when there is
  /// room, `panelMargin` from the sides and bottom when there isn't, and never higher than the page,
  /// which starts below the close, minimize and zoom buttons.
  static func panelFrame(in size: CGSize, maxHeight: CGFloat = panelSize.height) -> CGRect {
    let width = max(0, min(panelSize.width, size.width - 2 * panelMargin))
    let height = max(0, min(maxHeight, size.height - pageTopInset - panelMargin))
    return CGRect(
      x: (size.width - width) / 2, y: max(pageTopInset, (size.height - height) / 2),
      width: width, height: height)
  }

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
  static let minimum: CGFloat = 13
  static let chartAxis: CGFloat = 13
  static let sansName = FontRegistry.sansNames[0]
  static let displayName = FontRegistry.displayName
  static let monoName = FontRegistry.monoName

  static let wordmark: CGFloat = 31
  static let title: CGFloat = 38
  static let sheetTitle: CGFloat = 28
  static let stat: CGFloat = 40
  static let figure: CGFloat = 56
  static let statement: CGFloat = 64
  static let welcome: CGFloat = 60
  static let countdown: CGFloat = 84
  static let countdownUnit: CGFloat = 40
  static let triggerName: CGFloat = 18
  static let keyDisplay: CGFloat = 20
  static let groupHeading: CGFloat = 19
  static let headerDescription: CGFloat = 17
  static let rowName: CGFloat = 16.5
  static let body: CGFloat = 16
  static let sidebarItem: CGFloat = 16
  static let control: CGFloat = 15
  static let detail: CGFloat = 14.5
  static let footer: CGFloat = 14.5
  static let version: CGFloat = 13.5

  static let all: [CGFloat] = [
    wordmark, title, sheetTitle, stat, figure, statement, welcome, countdown, countdownUnit,
    triggerName,
    keyDisplay, groupHeading, headerDescription, rowName, body,
    sidebarItem, control, detail, footer, version, chartAxis,
  ]

  static func sans(_ size: CGFloat) -> Font { .custom(sansName, size: max(size, minimum)) }
  static func heading(_ size: CGFloat) -> Font { .custom(displayName, size: max(size, minimum)) }
  static func mono(_ size: CGFloat) -> Font { .custom(monoName, size: max(size, minimum)) }
}

/// A row or anchored control that is on screen, so a test can hold the screens to the search list.
struct RenderedSettingRow: Equatable, Sendable {
  let row: SettingRow?
  let title: String
}

struct RenderedSettingRows: PreferenceKey {
  static let defaultValue: [RenderedSettingRow] = []
  static func reduce(value: inout [RenderedSettingRow], nextValue: () -> [RenderedSettingRow]) {
    value += nextValue()
  }
}

extension View {
  /// Marks something that isn't a `SettingsRow` as the place search scrolls to for `row`.
  func settingAnchor(_ row: SettingRow) -> some View {
    id(AnyHashable(row)).transformPreference(RenderedSettingRows.self) {
      $0.append(.init(row: row, title: row.title))
    }
  }
}

/// One row: title and optional detail on the left, controls in a lined-up column on the right. Text wraps, never
/// truncates. A setting is built from its `SettingRow`, which is also what search reads. `data` is for rows made of
/// what the user or macOS put there (holds, volumes, history). Both render as plain text, so nothing is read as
/// Markdown.
/// The label column keeps at least `rowLabelWidth`; when the controls don't fit beside it they wrap below the label.
struct SettingsRow<Controls: View>: View {
  private let row: SettingRow?
  private let title: String
  private let detail: String?
  private let keys: String?
  private let controls: () -> Controls

  /// `title` and `detail` replace the listed text where the row reports what is happening now.
  init(
    _ row: SettingRow, title: String? = nil, detail: String? = nil, keys: String? = nil,
    @ViewBuilder controls: @escaping () -> Controls
  ) {
    self.row = row
    self.title = title ?? row.title
    self.detail = detail ?? row.detail
    self.keys = keys
    self.controls = controls
  }
  init(data title: String, detail: String? = nil, @ViewBuilder controls: @escaping () -> Controls) {
    row = nil
    self.title = title
    self.detail = detail
    keys = nil
    self.controls = controls
  }

  private var label: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.rowTextSpacing) {
      Text(title).font(DesignFont.sans(SettingsFont.rowName, .medium)).fixedSize(
        horizontal: false, vertical: true)
      if let keys {
        FlowLayout(spacing: 8) {
          Keycaps(shortcut: keys)
          detailText.frame(minHeight: 27)
        }
        .padding(.top, 4)
      } else {
        detailText
      }
    }
  }

  @ViewBuilder private var detailText: some View {
    if let detail, !detail.isEmpty {
      Text(detail).font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
        .fixedSize(horizontal: false, vertical: true)
    }
  }

  @ViewBuilder private var controlColumn: some View {
    if Controls.self != EmptyView.self {
      HStack(spacing: 8) { controls() }
        .frame(minWidth: SettingsTheme.controlColumn, alignment: .trailing)
    }
  }

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .center, spacing: 24) {
        label.frame(
          minWidth: SettingsTheme.rowLabelWidth, idealWidth: SettingsTheme.rowLabelWidth,
          maxWidth: .infinity, alignment: .leading)
        controlColumn.layoutPriority(1)
      }
      VStack(alignment: .leading, spacing: 8) {
        label.frame(maxWidth: .infinity, alignment: .leading)
        controlColumn
      }
    }
    .frame(minHeight: SettingsTheme.rowMinHeight - 2 * SettingsTheme.rowPaddingVertical)
    .modifier(RowAnchor(row: row))
    .transformPreference(RenderedSettingRows.self) {
      $0.append(.init(row: row, title: title))
    }
  }
}

/// Only listed rows are scroll targets; data rows may share a title.
private struct RowAnchor: ViewModifier {
  let row: SettingRow?
  @ViewBuilder func body(content: Content) -> some View {
    if let row { content.id(AnyHashable(row)) } else { content }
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

/// Rows on the page with hairlines between them, under a heading.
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
    VStack(alignment: .leading, spacing: 2) {
      Text(eyebrow).font(DesignFont.sans(SettingsFont.groupHeading, .semibold))
        .foregroundStyle(DesignPalette.ink)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
      Group(subviews: content()) { rows in
        VStack(spacing: 0) {
          ForEach(rows) { row in
            row.padding(.vertical, SettingsTheme.rowPaddingVertical)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.top, row.id == rows.first?.id ? 0 : 1)
              .overlay(alignment: .top) {
                if row.id != rows.first?.id {
                  Rectangle().fill(DesignPalette.hair2).frame(height: 1)
                }
              }
          }
        }
      }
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
  /// The soft fill behind side stats, icon tiles and choices.
  func settingsSurface() -> some View {
    background(DesignPalette.soft, in: RoundedRectangle(cornerRadius: SettingsTheme.surfaceRadius))
  }
}
