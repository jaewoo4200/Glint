import SwiftUI

// GlintFeatures · GlintScrollFade: the soft bottom edge of a scroll view inside a panel (DESIGN.md §10.4, §11, §17.7).
// Moved unchanged from the 성능 and 정리 modules' copies (PerformanceScrollFade, CleanupScrollFade; Track D, 2026-11-15).

/// A panel's inner scroll view fades its last `height` points while more is below (and only then), so a list that
/// scrolls inside its panel reads as scrolled away, not cut off, where no bar sits on its edge for the system's soft
/// scroll edge to draw under. The scroller itself stays (§11). At the end of the list, or when everything fits,
/// nothing fades.
struct GlintScrollFade: ViewModifier {
    var height: CGFloat = GlintTheme.Space.xxl
    @State private var moreBelow = false

    /// Content within this many points of the end counts as the end (rounding of the scroll offset).
    static let endTolerance: CGFloat = 1

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.visibleRect.maxY < geometry.contentSize.height - Self.endTolerance
            } action: { _, more in
                moreBelow = more
            }
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, moreBelow ? .clear : .black], startPoint: .top, endPoint: .bottom)
                        .frame(height: height)
                }
            }
    }
}

extension View {
    /// Fades the scroll view's last `height` points while more of its content waits below. See GlintScrollFade.
    func glintScrollFade(height: CGFloat = GlintTheme.Space.xxl) -> some View {
        modifier(GlintScrollFade(height: height))
    }
}
