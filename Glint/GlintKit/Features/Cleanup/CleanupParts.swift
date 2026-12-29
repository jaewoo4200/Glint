import GlintCore
import SwiftUI

// GlintFeatures · CleanupParts: the small pieces the 정리 screens share that the design system does not offer.
// Everything else (reveal, hairline, icon well, empty state, ring numeral, stage row, group row, the column widths
// `Size.progressColumn` / `Size.reviewCategoryColumn`, the projection's bytes → GB) is the shared API.

/// The "›" of a link-like row: slides 2 pt toward the action while its row button is hovered or pressed
/// (not under Reduce Motion), like the tile's "검토 ›" (GlintTileReviewHint is the tile's own, private to it).
struct CleanupRowChevron: View {
    @Environment(\.glintPalette) private var p
    @Environment(\.glintRowHighlighted) private var highlighted
    @Environment(\.glintMotionTimeScale) private var timeScale
    @GlintA11yState private var a

    var body: some View {
        Image(systemName: "chevron.right")
            .font(GlintTheme.Typography.glyphInline)
            .foregroundStyle(p.accentText)
            .offset(x: highlighted && !a.reduceMotion ? 2 : 0)
            .animation(GlintTheme.Motion.hover(timeScale: timeScale), value: highlighted)
            .accessibilityHidden(true)
    }
}

/// A file path on one line, cut only at a path component: the longest of "~/…/name", "…/Logs/name", "…/name" that fits
/// (DESIGN.md §13: the meaningful tail always shows, never "....jaewoolee"). Selectable; VoiceOver reads it whole.
struct CleanupPathLine: View {
    let path: String
    @Environment(\.glintPalette) private var p

    var body: some View {
        let candidates = Self.candidates(path)
        ViewThatFits(in: .horizontal) {
            ForEach(Array(candidates.enumerated()), id: \.offset) { index, text in
                if index == candidates.count - 1 {
                    line(text).truncationMode(.head)
                } else {
                    line(text).fixedSize(horizontal: true, vertical: false)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(path)
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(GlintTheme.Typography.path)
            .foregroundStyle(p.textSecondary)
            .lineLimit(1)
            .textSelection(.enabled)
    }

    /// The whole path, then the same with leading components dropped ("…/" + the rest), down to the file name.
    static func candidates(_ path: String) -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 2 else { return [path] }
        var list = [path]
        // From the third component on: dropping only "~" (or the root's empty one) gains nothing.
        for start in 2..<parts.count {
            let rest = parts[start...].joined(separator: "/")
            guard !rest.isEmpty else { continue }
            list.append("…/" + rest)
        }
        return list
    }
}
