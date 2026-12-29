import Foundation
import GlintCore
import SwiftUI

// What the 잡동사니 screens share beyond the design system: the reveal tokens of their result sets and the few sizes
// the design system has no token for. Everything else (reveal, hairlines, icon wells, empty states, the table header,
// row geometry) is the design system's own (GlintDesign.swift, DESIGN.md §17.7).

// MARK: - Reveal tokens (DESIGN.md §7 타일 등장, §17.8)

/// One `GlintRevealLedger` token per result set: the §7 reveal plays once when a set first shows, a return visit
/// (another module, then back) shows it at rest, and a new scan or a new run plays again.
enum ClutterRevealToken {
    /// The review of one scan (the same result after ignoring or moving files, or coming back from the done screen).
    static func results(_ result: ClutterResult?) -> String? {
        result.map { "clutter.results.\($0.finishedAt.timeIntervalSinceReferenceDate)" }
    }

    /// The removing screen of one run.
    static func removing(_ runID: UUID?) -> String? {
        runID.map { "clutter.removing.\($0.uuidString)" }
    }

    /// The done screen of one run: a retry's merged report finishes later, so its done screen plays again (the hero's
    /// `playID` too).
    static func done(_ report: DisposalReport?) -> String? {
        report.map { "clutter.done.\($0.finishedAt.timeIntervalSinceReferenceDate)" }
    }
}

// MARK: - Age chips (downloads tab)

/// The downloads tab's age chips: 모두 · 1주 · 1달 · 6달 · 1년, each with how many items arrived at least that long
/// before the scan. One pick at a time; picking the chip in force goes back to 모두. The chips, their row and the
/// divider are the design system's (`GlintFilterChips`).
struct ClutterAgeChips: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let store = model.clutter
        GlintFilterChips(label: L("받은 지 얼마나 지났는지", "Time since download")) {
            GlintFilterChip(title: L("모두", "All"), count: store.downloads(olderThan: nil).count, isOn: store.downloadAge == nil,
                            label: L("모든 항목", "All items")) {
                store.downloadAge = nil
            }
            ForEach(ClutterStore.DownloadAge.allCases) { age in
                GlintFilterChip(title: ClutterCopy.ageChip(age), count: store.downloads(olderThan: age).count,
                                isOn: store.downloadAge == age, label: ClutterCopy.ageChipLabel(age)) {
                    store.downloadAge = GlintFilterChipMetrics.toggled(store.downloadAge, picking: age)
                }
            }
            // A separate filter (it combines with the age chip): shown only when there is something to narrow to.
            if store.incompleteDownloadCount > 0 || store.incompleteOnly {
                GlintFilterChipDivider()
                GlintFilterChip(title: ClutterCopy.incompleteFilterTitle, count: store.incompleteDownloadCount,
                                isOn: store.incompleteOnly, label: L("덜 받은 항목만", "Incomplete only")) {
                    store.incompleteOnly.toggle()
                }
            }
        }
    }
}

// MARK: - Layout constants

/// Sizes of the 잡동사니 screens that the design system has no token for (kept in one place). Heights, widths and
/// insets live here; the small spacings inside a stack (1–12 pt) stay at their call sites. Row and column geometry
/// comes from `ReviewItemRow`, so the lists, the sheet and the column header cannot drift apart.
enum ClutterLayout {
    // Screens
    /// The done screen starts this close to the toolbar (not `Space.heroTop`): its result list needs the height.
    static let doneTop: CGFloat = 40

    // Idle
    /// A label-only row of the criteria panel ("찾는 곳"), as tall as the picker rows beside it.
    static let criteriaRowMin: CGFloat = 28
    /// The hero column's narrowest width beside the side column (its title line and, stacked, its scopes still fit);
    /// a narrower screen puts the side panels under the hero. `idleHeroMax`: GlintIdleLayout's hero width.
    static let idleHeroMin: CGFloat = 400
    static let idleHeroMax: CGFloat = 560
    /// The keycap hint sits beside the hero capsule only from this hero width (capsule, gap, the hint's longest line).
    static let idleHintBeside: CGFloat = 460

    // Review
    /// Review tab tiles: icon + title row, the tile numeral and one detail line.
    static let tabTileHeight: CGFloat = 124
    /// Below this tile width (five tiles in the 900 pt window are about 107 wide, in the default window about 163) a
    /// tile drops its icon well and the current tile's "보는 중" takes its caption line: the wide anatomy needs the
    /// icon, the longest caption ("12개월 넘게 안 씀") and, on the numeral row, a three-digit numeral beside the badge.
    static let tabTileCompactWidth: CGFloat = 180
    /// A compact tile's inset (the full tile keeps `Space.l`): with it the 900 pt window's tile keeps about 83 pt.
    static let tabTileCompactInset: CGFloat = GlintTheme.Space.m
    /// The longest tile title ("오래된 파일", "유사 이미지": five 14 pt glyphs and a space) needs this much, whole.
    static let tabTileTitleMin: CGFloat = 76
    /// How far a tile's numeral may shrink before it would be cut ("12.4 GB" in an 83 pt tile).
    static let tabTileNumeralScale: CGFloat = 0.7
    /// Panel header band above a list (title + summary, then the reason line): its bottom inset.
    static let panelHeaderBottom: CGFloat = 10
    /// The reason line under a panel's title wraps to this many lines in a narrow panel instead of being cut.
    static let panelReasonLines = 2
    /// Heights the projection's room check adds up: the screen header until it is measured (eyebrow, title, safety
    /// line beside the selected-bytes hero numeral), the panel's header band and the projection panel itself (the
    /// column-title band over its list is `ReviewTableHeader.height`).
    static let reviewHeaderHeight: CGFloat = 90
    static let panelHeaderHeight: CGFloat = 62
    static let projectionHeight: CGFloat = 110

    // Similar images
    /// A similar group's band and card, in list rows, for the projection's room check.
    static let similarGroupRows = 4
    /// A picture card: its width range (the grid fits as many as the panel holds, three in the 900 pt window), the
    /// thumbnail's height, and the corner of the thumbnail well.
    static let similarCardMin: CGFloat = 150
    static let similarCardMax: CGFloat = 220
    static let similarThumbHeight: CGFloat = 104
    static let similarThumbRadius: CGFloat = 8
    static let similarCardInset: CGFloat = 10

    // Duplicates list
    /// Group header glyph column: the members' checkbox and icon columns together, so the group's name starts where
    /// its members' names do (`ReviewItemRow.nameLeading`).
    static var groupGlyphColumn: CGFloat {
        ReviewItemRow.checkboxColumn + ReviewItemRow.columnSpacing + ReviewItemRow.iconColumn
    }

    // Scanning
    /// The files-seen numeral keeps this far inside the ring on each side together (it shrinks before it would touch).
    static let scanNumeralInset: CGFloat = 56
    static let scanColumn: CGFloat = 420
    static let scanColumnMin: CGFloat = 320

    // Removing
    /// The removal ring is the done hero's (`Size.doneRing` / `doneRingLine`); this is its gap to the text beside it,
    /// as in SummaryHero.
    static let runRingSpacing: CGFloat = 28
    static let runColumn: CGFloat = 340
    static let runText: CGFloat = 340
    /// Rows of the removal's live list, its row height, and the state glyph column.
    static let liveRows = 6
    static let liveRow: CGFloat = 36
    static let liveGlyph: CGFloat = 20

    // Done
    /// Result panel: a kind row ("큰 파일 · 3개"), a moved file under it, a row that stayed behind.
    static let resultKindRow: CGFloat = 48
    static let resultFileRow: CGFloat = 40
    static let resultFailedRow: CGFloat = 50
    /// A failed row's name and reason: never narrower than this on one line, and the width the row asks for there.
    /// A panel that cannot give it beside the size, "다시 시도" and the status folds the row onto two lines.
    static let resultFailedNameMin: CGFloat = 120
    static let resultFailedNameIdeal: CGFloat = 160
    /// The undo note beside "휴지통에서 보기": below this width the note goes above the button instead.
    static let resultFooterTextIdeal: CGFloat = 260
    /// The result panel keeps at least this width beside the next steps at their side-column width; a narrower
    /// column narrows the next steps to `doneNextNarrow` (a detail that does not fit there wraps, never cut).
    static let resultPanelMin: CGFloat = 380
    static let doneNextNarrow: CGFloat = 256
    /// The kind / failed rows' glyph column (16 pt glyph) and their size column.
    static let resultGlyph: CGFloat = 24
    static let resultSize: CGFloat = 80
    /// Moved files sit under their kind's title: the panel inset, the glyph column and its spacing.
    static let resultChildInset: CGFloat = GlintTheme.Space.xl + resultGlyph + GlintTheme.Space.m
    /// The undo note under the list.
    static let resultFooterVertical: CGFloat = 14
    /// A next-step row of "다음에 해 볼 만한 것".
    static let nextRowMin: CGFloat = 48
    /// The disk bar of "휴지통을 비우면" in the next-steps panel.
    static let trashBarHeight: CGFloat = 6

    // Confirm sheet
    /// Sheet rows have no checkbox: the icon sits at the row inset and the name (and the hairline between rows)
    /// starts one icon column later.
    static var sheetNameLeading: CGFloat { ReviewItemRow.inset + ReviewItemRow.iconColumn + ReviewItemRow.columnSpacing }
}
