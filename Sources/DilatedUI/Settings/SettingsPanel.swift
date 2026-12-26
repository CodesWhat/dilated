import SwiftUI

/// A sidebar or panel navigation row: symbol, title, the soft fill when selected.
struct SettingsNavRow: View {
  let title: String
  let symbol: String
  let selected: Bool
  let focused: Bool
  let action: () -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: SettingsTheme.cornerRadius)
    Button(action: action) {
      HStack(spacing: 11) {
        Image(systemName: symbol).font(.system(size: SettingsTheme.sidebarIconSize))
          .foregroundStyle(selected ? DesignPalette.ink : DesignPalette.ink2)
          .frame(width: SettingsTheme.sidebarIconColumn).accessibilityHidden(true)
        Text(verbatim: title).font(DesignFont.sans(SettingsFont.sidebarItem, .medium))
          .foregroundStyle(DesignPalette.ink).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
      }
      .padding(.horizontal, 10).frame(minHeight: SettingsTheme.sidebarRowHeight)
      .background(selected ? DesignPalette.sel : .clear, in: shape)
      .overlay(shape.strokeBorder(focused ? DesignPalette.ink : .clear, lineWidth: 1))
      .contentShape(shape)
    }
    .buttonStyle(.plain).focusable(true, interactions: [.activate, .edit])
    .focusEffectDisabled()
    .accessibilityLabel(title)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

extension View {
  /// Scrolls to the row search picked, once the rows are laid out.
  @MainActor func scrollsToSetting(_ row: SettingRow?, model: AppModel, _ reader: ScrollViewProxy)
    -> some View
  {
    task(id: row) {
      guard let row else { return }
      try? await Task.sleep(for: .milliseconds(50))
      reader.scrollTo(AnyHashable(SettingsSearch.anchor(row, model: model)), anchor: .top)
    }
  }
}

/// The Settings panel over the dimmed window: search and the pane list, then the open pane. It is part of the
/// window rather than a sheet, so it can't hold up a quit.
@MainActor struct SettingsPanel<Content: View>: View {
  let model: AppModel
  @Bindable var navigation: SettingsNavigation
  let pane: SettingsPage
  @ViewBuilder var content: () -> Content
  @FocusState private var searching: Bool
  @FocusState private var focused: SettingsPage?

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: SettingsTheme.panelRadius)
    HStack(spacing: 0) {
      list.frame(width: SettingsTheme.sidebarWidth).frame(maxHeight: .infinity, alignment: .top)
        .background(DesignPalette.bg)
      detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        .overlay(alignment: .topTrailing) {
          DesignCloseButton { navigation.closePanel() }.padding(14)
        }
    }
    .background(DesignPalette.panel)
    .clipShape(shape)
    .contentShape(shape)
    .shadow(color: DesignPalette.shadow, radius: 30, y: 20)
    .onExitCommand { navigation.closePanel() }
    .onAppear {
      Task { @MainActor in searching = true }
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(String(localized: "Settings"))
    .accessibilityAddTraits(.isModal)
  }

  private var list: some View {
    VStack(spacing: 4) {
      search.padding(.bottom, 8)
      ScrollView {
        VStack(spacing: 4) {
          ForEach(SettingsPage.panes) { item in
            SettingsNavRow(
              title: String(localized: item.title), symbol: item.symbol,
              selected: navigation.query.isEmpty && pane == item, focused: focused == item
            ) {
              focused = item
              navigation.show(item)
            }
            .focused($focused, equals: item)
            .accessibilityIdentifier("settings." + item.rawValue)
          }
        }
        .onMoveCommand { direction in
          guard direction == .up || direction == .down else { return }
          let panes = SettingsPage.panes
          let index = panes.firstIndex(of: focused ?? pane) ?? 0
          let next = panes[max(0, min(panes.count - 1, index + (direction == .down ? 1 : -1)))]
          navigation.show(next)
          focused = next
        }
      }
    }
    .padding([.horizontal, .top], 12).padding(.bottom, 14)
  }

  private var search: some View {
    let shape = RoundedRectangle(cornerRadius: SettingsTheme.cornerRadius)
    return HStack(spacing: 8) {
      Image(systemName: "magnifyingglass").foregroundStyle(DesignPalette.ink2)
        .accessibilityHidden(true)
      TextField("Search settings", text: $navigation.query)
        .textFieldStyle(.plain).font(DesignFont.sans(SettingsFont.control))
        .focused($searching)
        .accessibilityIdentifier("settings.search")
    }
    .padding(.horizontal, 11).frame(height: 38)
    .background(DesignPalette.surface, in: shape)
    .overlay(shape.strokeBorder(searching ? DesignPalette.ink : DesignPalette.hair, lineWidth: 1))
  }

  @ViewBuilder private var detail: some View {
    if navigation.query.trimmingCharacters(in: .whitespaces).isEmpty {
      ScrollViewReader { reader in
        ScrollView {
          VStack(alignment: .leading, spacing: SettingsTheme.groupSpacing) {
            DesignPageHeader(
              title: String(localized: pane.title), identifier: "pane." + pane.rawValue
            ) {}
            content()
          }
          .padding(.horizontal, SettingsTheme.paneMargin).padding(.top, 32).padding(.bottom, 32)
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollsToSetting(navigation.target, model: model, reader)
        .id(PageIdentity(page: pane, epoch: navigation.sheetEpoch))
      }
    } else {
      SettingsSearchResults(model: model, navigation: navigation)
    }
  }
}

/// Rows whose title or detail holds the query, each with the screen it opens.
@MainActor struct SettingsSearchResults: View {
  let model: AppModel
  let navigation: SettingsNavigation

  var body: some View {
    let results = SettingsSearch.results(navigation.query, model: model)
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        DesignPageHeader(title: String(localized: "Search results"), identifier: "pane.Search") {}
          .padding(.bottom, 12)
        if results.isEmpty {
          Text("No settings match").foregroundStyle(DesignPalette.ink2)
        }
        ForEach(results, id: \.self) { row in
          Button {
            navigation.show(row.page, row: row)
          } label: {
            HStack(spacing: 24) {
              VStack(alignment: .leading, spacing: SettingsTheme.rowTextSpacing) {
                Text(verbatim: row.title).font(DesignFont.sans(SettingsFont.rowName, .medium))
                if let detail = row.detail {
                  Text(verbatim: detail).font(DesignFont.sans(SettingsFont.detail))
                    .foregroundStyle(DesignPalette.ink2).lineLimit(2)
                }
              }
              .multilineTextAlignment(.leading)
              .frame(maxWidth: .infinity, alignment: .leading)
              Text(verbatim: String(localized: row.page.title))
                .font(DesignFont.sans(SettingsFont.detail)).foregroundStyle(DesignPalette.ink2)
            }
            .padding(.vertical, SettingsTheme.rowPaddingVertical)
            .frame(minHeight: 60).contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .overlay(alignment: .bottom) {
            Rectangle().fill(DesignPalette.hair2).frame(height: 1)
          }
        }
      }
      .padding(.horizontal, SettingsTheme.paneMargin).padding(.vertical, 32)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
