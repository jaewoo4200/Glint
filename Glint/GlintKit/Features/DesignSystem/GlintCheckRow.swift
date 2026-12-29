import SwiftUI

// GlintFeatures · GlintCheckRow: the whole-row checkbox (DESIGN.md §10.6, §17.7). Moved unchanged from the 성능
// module's PerformanceCheckRow (Track D, 2026-11-15).

/// A row whose whole width toggles one choice (a snapshot, "모두 선택", a task, a process): a real Button in
/// GlintRowButtonStyle (the frost thickens on hover, darkens on press, the focus ring follows the row; a checked row is
/// a selected row, accentSoft) with the design system's checkbox picture in its leading slot. The picture is not a
/// control (no Button, never hit-tested, focused or read), so the row is the one control: it carries the label, the
/// value and the toggle trait.
struct GlintCheckRow<Content: View>: View {
    let state: GlintCheckState
    let label: String
    var disabled = false
    var height: CGFloat = GlintCheckRowMetrics.defaultHeight
    let action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: action) {
            HStack(spacing: GlintCheckRowMetrics.markSpacing) {
                GlintCheckboxPicture(state: state, disabled: disabled, size: GlintTheme.Size.itemCheckbox)
                content
            }
            .padding(.horizontal, GlintCheckRowMetrics.inset)
            .frame(minHeight: height)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle(isSelected: state == .on && !disabled))
        .disabled(disabled)
        .accessibilityLabel(label)
        .accessibilityValue(GlintCheckRowMetrics.accessibilityValue(state))
        .accessibilityAddTraits(.isToggle)
    }
}

/// The check row's measures and its VoiceOver value (non-generic, so tests and callers reach them without a content type).
enum GlintCheckRowMetrics {
    /// A row's least height (the 성능 snapshot row's 30 pt).
    static let defaultHeight: CGFloat = 30
    /// The row's inset on each side.
    static let inset: CGFloat = GlintTheme.Space.s
    /// Between the mark and the row's content: 10 pt.
    static let markSpacing: CGFloat = GlintTheme.Space.s + GlintTheme.Space.xxs

    /// "선택됨" / "일부 선택됨" / "선택 안 됨".
    static func accessibilityValue(_ state: GlintCheckState) -> String {
        switch state {
        case .on: L("선택됨", "Selected")
        case .mixed: L("일부 선택됨", "Partly selected")
        case .off: L("선택 안 됨", "Not selected")
        }
    }
}
