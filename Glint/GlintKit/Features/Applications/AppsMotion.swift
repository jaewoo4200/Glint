// GlintFeatures · AppsMotion: the 앱 module's share of the Frost v2 choreography (DESIGN.md §7, §17.6), in one place so
// every screen of the module moves the same way. Everything here is view-side: the store mutates from its Tasks without
// transactions, and each view that changes carries its own scoped `.animation(_, value:)` on a cheap Equatable key.
// The §7 tile reveal is the design system's `.glintReveal(index:token:…)`; this file only names the module's reveal
// tokens (AppsRevealTokens), so every screen plays its entrance once per result set.
import SwiftUI

enum AppsMotion {
    /// A count or amount that follows the selection or the scan rolls its digits (`.numericText()`) over Motion.quick.
    /// Reduce Motion: the value is replaced (DESIGN.md §7 스캔 진행: 값만 교체).
    static func count(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.quick)
    }

    /// A column's content swaps (another app, another group, loading → table): a short crossfade, nothing travels, so
    /// it stays under Reduce Motion (the bar morph's own RM fallback is a crossfade too).
    static let swap: Animation = .easeOut(duration: GlintTheme.Motion.quick)

    /// A selected row's accentSoft fill moving to another row (§7 미세, kept under Reduce Motion).
    static let select: Animation = .easeOut(duration: GlintTheme.Motion.micro)

    /// A headline or a list changing with the stage (the stage sentence, a skipped app joining). Reduce Motion: none.
    static func stage(reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard)
    }

    /// The done panels arrive once the hero's ring has closed and its check is drawn (§7 완료: one thing at a time).
    static let doneRevealDelay: Double = GlintTheme.Motion.ringClose + GlintTheme.Motion.checkDraw
}

/// Sizes of the module that have no design-system token (DESIGN.md §6 sizes, §10.3 tiles), named in one place. Rings,
/// wells, gaps, spacing and glyphs use GlintTheme.Size / Space / Typography.glyph*.
enum AppsMetrics {
    /// The app icon beside a detail panel's three-line title block, and the well that stands in for it: GlintIconWell's
    /// large class (44 pt, the 22 pt glyph), so the header needs no well of its own.
    static let iconHeader: CGFloat = 44
    /// The app icon in a done row.
    static let iconResult: CGFloat = 22
    /// Two-line rows of the app and leftover lists.
    static let listRowHeight: CGFloat = 50
    /// Overview tiles: never shorter than their content, never taller than the §10.3 tile; inset like ResultTile (18).
    static let tileMinHeight: CGFloat = 122
    static let tileMaxHeight: CGFloat = 176
    static let tilePadding: CGFloat = 18
    /// One-line rows of the done panel (status glyph, app icon, name, count, size).
    static let resultRowHeight: CGFloat = 48
    /// Two-line danger rows (a skipped app, an item that stayed): the reason under the name.
    static let dangerRowHeight: CGFloat = 52
    /// Summary and refused rows of the confirmation sheet: inset, a 22 pt glyph column, a headline over a detail line.
    /// The row dividers start at the text (inset + glyph column + Space.m).
    static let sheetRowHeight: CGFloat = 56
    static let sheetRowInset: CGFloat = 14
    static let sheetGlyphColumn: CGFloat = 22
    /// The confirmation sheet's summary rows (GlintConfirmRow): the sheet row above with the scope-well glyph, a
    /// headline cut in the middle, a one-line detail cut at the tail and a size that never truncates.
    static var confirmRow: GlintConfirmRow.Metrics {
        GlintConfirmRow.Metrics(inset: sheetRowInset, symbolColumn: sheetGlyphColumn, spacing: GlintTheme.Space.m,
                                height: sheetRowHeight, fixedHeight: true,
                                symbolFont: GlintTheme.Typography.glyphScopeWell, titleFont: GlintTheme.Typography.headline,
                                valueFont: GlintTheme.Typography.numeralInline,
                                titleLineLimit: 1, detailLineLimit: 1, titleTruncation: .middle, detailTruncation: .tail,
                                symbolIsDecorative: false, monospacedDetailDigits: false, fixedValueWidth: true)
    }
}

/// Reveal tokens of the module (GlintRevealLedger: an entrance plays once per token). The shell rebuilds a module's
/// screen on every sidebar switch, so without them a return visit would replay the stagger.
enum AppsRevealTokens {
    /// The browse screen's result set: one per finished scan, so a new scan plays its entrance and a sidebar return
    /// shows the overview at rest.
    static func results(_ store: ApplicationsStore) -> String {
        "apps.results.\(store.resultSetID?.uuidString ?? "none")"
    }

    /// A part that can arrive after the entrance (another list kind's columns, the disk projection once the volume is
    /// read): a token of its own within the result set, so it plays once when it first arrives and is at rest when it
    /// comes back. Content swapped inside a part (another app, another group) crossfades and keeps the part's token.
    static func part(_ store: ApplicationsStore, _ name: String) -> String { results(store) + "." + name }

    /// The done screen of one run: a force-quit retry is a run of its own and plays again.
    static func done(_ store: ApplicationsStore) -> String { "apps.done.\(store.lastRunID?.uuidString ?? "none")" }

    /// A part's stagger slot: its place in the screen's entrance while the result set is entering, `later` once that
    /// entrance is over (a part that arrives afterwards starts at once, not after an entrance long gone).
    static func slot(_ entrance: Int, later: Int, of store: ApplicationsStore) -> Int {
        GlintRevealLedger.hasPlayed(results(store)) ? later : entrance
    }
}

extension View {
    /// A count / amount that rolls its digits when `value` changes (nil animation under Reduce Motion).
    func appsRollingCount<V: Equatable>(_ value: V, reduceMotion: Bool) -> some View {
        contentTransition(.numericText())
            .animation(AppsMotion.count(reduceMotion: reduceMotion), value: value)
    }
}
