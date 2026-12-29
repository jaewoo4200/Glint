import SwiftUI

// GlintFeatures · GlintWell: the opaque sunken well of the menu bar window (DESIGN.md §10.14, §17.7). Moved unchanged
// from MenuBarScreen's MenuBarWell, MenuBarWellButtonStyle and MenuBarWellMetrics (Track D, 2026-11-15). The well's
// words (title, value, captions) stay with their screen.

/// The wells' measures: 10 pt beside the words, 9 pt above and below, at least 64 pt tall (title, value and one caption),
/// so two wells of a row line up in the 320 pt window.
enum GlintWellMetrics {
    /// Beside the words: 10 pt, a little under Space.m, for two wells a row in the 320 pt window.
    static let insetH: CGFloat = GlintTheme.Space.m - 2
    /// Above and below: 9 pt.
    static let insetV: CGFloat = GlintTheme.Space.s + 1
    /// A well is never shorter than this (title, value and one caption), so the two rows line up.
    static let minHeight: CGFloat = 64
}

/// A well that is only information: the sunken well (`.glintPanel(level: .sunken, radius: Radius.control)`) around its
/// content, one VoiceOver element read as text (`label` holds title, value and detail together). Not a label + value
/// pair: SwiftUI exposes no value on an element that is not a control, so VoiceOver would hear the title alone.
struct GlintWell<Content: View>: View {
    let label: String
    @ViewBuilder var content: Content

    var body: some View {
        content
            .glintPanel(level: .sunken, radius: GlintTheme.Radius.control)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityAddTraits(.isStaticText)
    }
}

/// A well that is a button: the sunken well, the plain wash under the pointer (an opaque surface, like
/// GlintRowButtonStyle(opaqueSurface:)), pressFill while pressed, no scale, and a focus ring on the well's shape.
/// Increase Contrast keeps the well's 1 pt edge (the sunken recipe).
struct GlintWellButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        GlintWellButton(label: configuration.label, isPressed: configuration.isPressed)
    }
}

private struct GlintWellButton<Label: View>: View {
    let label: Label
    let isPressed: Bool
    @Environment(\.glintPalette) private var p
    @Environment(\.isFocused) private var isFocused
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.glintMotionTimeScale) private var timeScale
    @State private var hovering = false

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GlintTheme.Radius.control, style: .continuous)
        let hovered = isEnabled && hovering
        let pressed = isEnabled && isPressed
        label
            // Under the content, over the well's fill: the wash never covers the numbers.
            .background {
                ZStack {
                    shape.fill(p.hoverFill).opacity(hovered && !pressed ? 1 : 0)
                    shape.fill(p.pressFill).opacity(pressed ? 1 : 0)
                }
            }
            .glintPanel(level: .sunken, radius: GlintTheme.Radius.control)
            .contentShape(shape)
            .animation(GlintTheme.Motion.press(timeScale: timeScale), value: pressed)
            .animation(GlintTheme.Motion.hover(timeScale: timeScale), value: hovered)
            .onHover { hovering = $0 }
            .glintFocusRing(shape, isFocused: isFocused)
            .focusEffectDisabled()
    }
}

extension View {
    /// The well's inset around its words (GlintWellMetrics.insetH / insetV).
    func glintWellPadding() -> some View {
        padding(.horizontal, GlintWellMetrics.insetH)
            .padding(.vertical, GlintWellMetrics.insetV)
    }
}
