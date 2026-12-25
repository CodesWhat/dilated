import SwiftUI

/// The native checkbox with an edge around its off state, which macOS draws too faint to find on
/// our rows. Behaviour, focus, accessibility and the label stay native.
struct EdgedCheckboxStyle: ToggleStyle {
  static let edgeNS = DesignPalette.NS.ink3
  static let disabledOpacity = 0.6

  func makeBody(configuration: Configuration) -> some View { Box(configuration: configuration) }

  struct Box: View {
    @Environment(\.labelsVisibility) private var labels
    @Environment(\.controlSize) private var controlSize
    @Environment(\.isEnabled) private var isEnabled
    let configuration: Configuration

    var body: some View {
      Toggle(configuration).toggleStyle(.checkbox).overlay(alignment: .topLeading) {
        if !configuration.isOn && !configuration.isMixed {
          if labels == .hidden {
            edge
          } else {
            // The box sits centred on the label's first line, whatever the font.
            Text(verbatim: " ").hidden().frame(width: side).overlay { edge }
          }
        }
      }
    }

    private var side: CGFloat { controlSize == .large ? 18 : 16 }

    private var edge: some View {
      RoundedRectangle(cornerRadius: 5)
        .strokeBorder(Color(nsColor: EdgedCheckboxStyle.edgeNS), lineWidth: 1)
        .frame(width: side, height: side)
        .opacity(isEnabled ? 1 : EdgedCheckboxStyle.disabledOpacity)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
  }
}
