import SwiftUI

// GlintFeatures · GlintConfirmRowMetrics: the geometry and type of a confirmation sheet's summary row (GlintConfirmRow,
// §10.12). `.standard` is the design system's row; `.reviewRow` is the row on the sheet list's ReviewItemRow geometry
// (점검's sheet); a module with its own sheet metrics builds one from its tokens (응용 프로그램: AppsMetrics.confirmRow).
// The hairlines between rows start at `textLeading`, so a sheet's dividers and its row text always line up.

extension GlintConfirmRow {
    /// Everything a summary row's look depends on besides its words.
    struct Metrics: Equatable {
        /// Leading and trailing padding of the row.
        var inset: CGFloat
        /// Width of the symbol column.
        var symbolColumn: CGFloat
        /// Gap between the symbol column, the text and the value.
        var spacing: CGFloat
        /// The row height: exact when `fixedHeight`, otherwise the minimum.
        var height: CGFloat
        var fixedHeight: Bool
        var symbolFont: Font
        var titleFont: Font
        var valueFont: Font
        /// nil: the text wraps (no line limit).
        var titleLineLimit: Int?
        var detailLineLimit: Int?
        /// nil: the environment's truncation (the system's tail).
        var titleTruncation: Text.TruncationMode?
        var detailTruncation: Text.TruncationMode?
        /// The symbol is hidden from VoiceOver (the title already says what the row is).
        var symbolIsDecorative: Bool
        /// The detail's digits are tabular, so counts line up row to row.
        var monospacedDetailDigits: Bool
        /// The value keeps its ideal width (a long title truncates, never the size).
        var fixedValueWidth: Bool

        /// Where the title column starts: the hairlines between rows begin here.
        var textLeading: CGFloat { inset + symbolColumn + spacing }

        /// The design system's summary row: headline title, one-line caption detail, inline numeral, 44 pt minimum.
        static var standard: Metrics {
            Metrics(inset: ReviewItemRow.inset, symbolColumn: ReviewItemRow.checkboxColumn, spacing: GlintTheme.Space.m,
                    height: GlintTheme.Space.itemRowHeight, fixedHeight: false,
                    symbolFont: GlintTheme.Typography.glyphRow, titleFont: GlintTheme.Typography.headline,
                    valueFont: GlintTheme.Typography.numeralInline,
                    titleLineLimit: 1, detailLineLimit: 1, titleTruncation: nil, detailTruncation: nil,
                    symbolIsDecorative: false, monospacedDetailDigits: false, fixedValueWidth: false)
        }

        /// The sheet list's ReviewItemRow geometry (44 pt rows): inset, a 16 pt glyph column, a body title over a
        /// caption detail with tabular digits, the size in the body numeral. A decorative glyph; text that wraps.
        static var reviewRow: Metrics {
            Metrics(inset: ReviewItemRow.inset, symbolColumn: ReviewItemRow.iconColumn, spacing: ReviewItemRow.columnSpacing,
                    height: GlintTheme.Space.itemRowHeight, fixedHeight: true,
                    symbolFont: GlintTheme.Typography.glyphRow, titleFont: GlintTheme.Typography.body,
                    valueFont: GlintTheme.Typography.bodyNumeral,
                    titleLineLimit: nil, detailLineLimit: nil, titleTruncation: nil, detailTruncation: nil,
                    symbolIsDecorative: true, monospacedDetailDigits: true, fixedValueWidth: false)
        }
    }

    /// What the detail line holds: words (caption, secondary) or a file's place (path type, tertiary, cut at the head
    /// so the name's end stays readable).
    enum DetailStyle: Equatable {
        case text
        case path

        var font: Font { self == .path ? GlintTheme.Typography.path : GlintTheme.Typography.caption }
        var isTertiary: Bool { self == .path }

        /// A path always truncates at the head; words follow the row's metrics.
        func truncation(in metrics: Metrics) -> Text.TruncationMode? {
            self == .path ? .head : metrics.detailTruncation
        }
    }
}

/// Applies a line limit and a truncation mode only when given, so a row that sets neither keeps the environment's.
struct GlintOptionalTextLayout: ViewModifier {
    var lineLimit: Int?
    var truncation: Text.TruncationMode?

    func body(content: Content) -> some View {
        content
            .modifier(GlintOptionalLineLimit(lineLimit: lineLimit))
            .modifier(GlintOptionalTruncation(truncation: truncation))
    }
}

private struct GlintOptionalLineLimit: ViewModifier {
    var lineLimit: Int?

    func body(content: Content) -> some View {
        if let lineLimit { content.lineLimit(lineLimit) } else { content }
    }
}

private struct GlintOptionalTruncation: ViewModifier {
    var truncation: Text.TruncationMode?

    func body(content: Content) -> some View {
        if let truncation { content.truncationMode(truncation) } else { content }
    }
}

/// Fixes a view at its ideal size only when asked (the summary row's value).
struct GlintOptionalFixedSize: ViewModifier {
    var isFixed: Bool

    func body(content: Content) -> some View {
        if isFixed { content.fixedSize() } else { content }
    }
}

/// The row's height: exact, or a minimum the content may grow past.
struct GlintRowHeight: ViewModifier {
    var height: CGFloat
    var isFixed: Bool

    func body(content: Content) -> some View {
        if isFixed { content.frame(height: height) } else { content.frame(minHeight: height) }
    }
}
