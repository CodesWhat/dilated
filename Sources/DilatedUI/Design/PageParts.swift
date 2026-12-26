import SwiftUI

/// What sits under a page's title when something needs saying.
struct PageNotices: Equatable, Sendable {
  var note: String?
  var attention: String?
}

extension EnvironmentValues {
  @Entry var pageNotices = PageNotices()
}

struct PageNoticesView: View {
  @Environment(\.pageNotices) private var notices

  var body: some View {
    if let note = notices.note {
      Text(verbatim: note).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
    if let warning = notices.attention {
      Label {
        Text(verbatim: warning).fixedSize(horizontal: false, vertical: true)
      } icon: {
        Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
      }
      .font(DesignFont.sans(SettingsFont.body, .medium))
      .foregroundStyle(DesignPalette.danger)
    }
  }
}

/// A page's title with its main actions on the same line, then its lead and any notices.
struct PageHeader<Trailing: View>: View {
  let page: SettingsPage
  @ViewBuilder var trailing: () -> Trailing

  var body: some View {
    VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
      DesignPageHeader(
        title: String(localized: page.title), detail: page.detail,
        identifier: "pane." + page.rawValue, trailing: trailing)
      PageNoticesView()
    }
  }
}

extension PageHeader where Trailing == EmptyView {
  init(page: SettingsPage) { self.init(page: page) {} }
}

/// The soft square behind a row's icon.
struct IconTile: View {
  let symbol: String

  var body: some View {
    Image(systemName: symbol).font(.system(size: 17)).frame(width: 40, height: 40)
      .background(DesignPalette.soft, in: RoundedRectangle(cornerRadius: 10))
      .accessibilityHidden(true)
  }
}

struct StatusDot: View {
  var body: some View {
    Circle().fill(DesignPalette.accent).frame(width: 10, height: 10)
      .overlay(Circle().strokeBorder(DesignPalette.mark, lineWidth: 1.5).padding(-1.5))
      .accessibilityHidden(true)
  }
}

extension View {
  /// A list row on the page: a hairline above and at least `height` tall.
  func listRow(height: CGFloat = SettingsTheme.rowMinHeight) -> some View {
    padding(.vertical, 10)
      .frame(maxWidth: .infinity, minHeight: height, alignment: .leading)
      .overlay(alignment: .top) { Rectangle().fill(DesignPalette.hair2).frame(height: 1) }
  }

  func secondaryText(_ size: CGFloat = SettingsFont.detail) -> some View {
    font(DesignFont.sans(size)).foregroundStyle(DesignPalette.ink2)
      .fixedSize(horizontal: false, vertical: true)
  }
}

/// A round choice on the Awake page, yellow while it's the running one.
struct PillButtonStyle: ButtonStyle {
  let selected: Bool

  func makeBody(configuration: Configuration) -> some View {
    // A stroked capsule draws stray ticks at its ends.
    let shape = RoundedRectangle(cornerRadius: 23, style: .circular)
    configuration.label.font(DesignFont.sans(SettingsFont.body, .semibold))
      .foregroundStyle(selected ? DesignPalette.onAccent : DesignPalette.ink)
      .padding(.horizontal, 18).frame(minWidth: 74, minHeight: 46)
      .background(selected ? DesignPalette.accent : DesignPalette.surface, in: shape)
      // `mark` is ink in light, where yellow needs an edge. In dark the fill stands out by itself.
      .overlay {
        shape.strokeBorder(
          selected ? DesignPalette.mark : DesignPalette.hair, lineWidth: selected ? 1.5 : 1)
      }
      .overlay { if configuration.isPressed { shape.fill(DesignPalette.sel) } }
      .contentShape(shape)
  }
}

/// Places views left to right and starts a new line when one doesn't fit.
struct FlowLayout: Layout {
  var spacing: CGFloat = 10

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    arrange(width: proposal.width ?? .infinity, subviews: subviews).size
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let places = arrange(width: bounds.width, subviews: subviews).places
    for (subview, place) in zip(subviews, places) {
      subview.place(
        at: CGPoint(x: bounds.minX + place.x, y: bounds.minY + place.y), proposal: .unspecified)
    }
  }

  private func arrange(width: CGFloat, subviews: Subviews) -> (places: [CGPoint], size: CGSize) {
    var places: [CGPoint] = []
    var (x, y, line, widest) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
    for subview in subviews {
      let size = subview.sizeThatFits(.unspecified)
      if x > 0, x + size.width > width {
        x = 0
        y += line + spacing
        line = 0
      }
      places.append(CGPoint(x: x, y: y))
      widest = max(widest, x + size.width)
      x += size.width + spacing
      line = max(line, size.height)
    }
    return (places, CGSize(width: widest, height: y + line))
  }
}
