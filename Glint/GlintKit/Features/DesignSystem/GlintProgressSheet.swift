import SwiftUI

// GlintFeatures · GlintProgressSheet: the progress form of the confirm sheet (DESIGN.md §17.7). Moved unchanged from
// 설정's SettingsSelfRemovalProgress, which copied GlintConfirmSheet's chrome (Track D, 2026-11-15).

/// The confirm sheet's chrome, shared by GlintConfirmSheet and GlintProgressSheet: 14 pt between the parts, 24 pt
/// inset, 520 pt wide, on the opaque panel colour.
enum GlintSheetMetrics {
    static let spacing: CGFloat = 14
    static let padding: CGFloat = 24
    static let width: CGFloat = 520
    /// The destructive confirm's default VoiceOver hint.
    static let irreversibleHint = L("되돌릴 수 없어요", "Cannot be undone")
}

/// A sheet while its run goes on: the title (a header), a determinate bar (`value` of `total` steps done) and the
/// current step's words. Nothing to press: the run ends the sheet.
struct GlintProgressSheet: View {
    let title: String
    let value: Double
    let total: Double
    let detail: String
    @Environment(\.glintPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: GlintSheetMetrics.spacing) {
            Text(title).font(GlintTheme.Typography.title).foregroundStyle(p.textPrimary)
                .accessibilityAddTraits(.isHeader)
            ProgressView(value: value, total: total)
            Text(detail).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
        }
        .padding(GlintSheetMetrics.padding)
        .frame(width: GlintSheetMetrics.width)
        .background(p.panel)
    }
}
