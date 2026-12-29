// GlintFeatures · PerformanceStyle: what the 성능 screens still keep of their own on top of the Frost v2 design system
// (research/design/DESIGN.md §17): the module's few layout constants, its scoped motion curves, the reveal tokens of its
// result sets. Rings, stage rows, hairlines, wells, empty states, the reveal itself, glyph sizes, the confirm sheet, the
// whole-row checkbox row (GlintCheckRow) and the scroll fade (`.glintScrollFade()`) are the design system's. Nothing
// here draws glass or keeps hover state of its own: every control is a design-system ButtonStyle.
import GlintCore
import SwiftUI

// MARK: - Layout

/// Module-only geometry. The ring (GlintTheme.Size.progressRing / progressRingLine), the gap to its column
/// (Size.heroGap), the side column (Size.sideColumn) and the idle composition (GlintIdleLayout) are the design system's.
enum PerformanceLayout {
    /// The text column right of the progress ring (scanning and running put both in the same spot).
    static let progressColumn: CGFloat = 400
    /// The results' maintenance column below `wideResultsWidth` (the 900 pt minimum window), so the Table keeps room
    /// for its name column.
    static let narrowSideColumn: CGFloat = 256
    nonisolated static let wideResultsWidth: CGFloat = 760
    /// The done hero starts close under the toolbar (the idle one is centred): its panels need the height.
    static let doneTopBias: CGFloat = GlintTheme.Space.huge - GlintTheme.Space.s
    /// Snapshot rows sit under the task title, their checkboxes on the title's leading edge (past the row's icon well).
    static let snapshotIndent: CGFloat = GlintTheme.Size.iconWellRow + GlintTheme.Space.m
}

// MARK: - Motion (DESIGN.md §7), always scoped with .animation(_, value:)

enum PerformanceMotion {
    /// A count that changes with the selection rolls (.numericText()); Reduce Motion: replaced at once.
    static func count(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.quick)
    }

    /// Progress numerals move with the ring's arcs (Motion.progress).
    static func progress(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress)
    }

    /// A title trading one phrase for the next ("살펴보는 중" → "다 찾았어요").
    static func state(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick)
    }

    /// Phase-to-phase crossfade of the module's screens.
    static func phase(_ reduceMotion: Bool) -> Animation {
        GlintTheme.Motion.morph(reduceMotion: reduceMotion)
    }
}

// MARK: - Reveal tokens (GlintRevealLedger)

/// One token per result set, so `.glintReveal` and SummaryHero play once per scan or run: the shell rebuilds the screen on
/// every sidebar switch, and a return visit shows the set at rest. A new scan (다시 스캔) or a retry run plays again.
enum PerformanceRevealToken {
    /// The review of the scan that started at `scanStartedAt`.
    static func results(_ store: PerformanceStore) -> String? {
        store.scanStartedAt.map { "performance.results.\($0.timeIntervalSinceReferenceDate)" }
    }

    /// The done panels of the run that finished at `finishedAt` (a retry finishes again).
    static func done(_ store: PerformanceStore) -> String? {
        store.report.map { "performance.done.\($0.finishedAt.timeIntervalSinceReferenceDate)" }
    }

    /// The done hero's completion sequence (SummaryHero's playID). A token of its own, so the hero's claim and the
    /// panels' never depend on each other's timing, and the done screen can ask whether the sequence is still to play.
    static func doneHero(_ store: PerformanceStore) -> String? {
        store.report.map { "performance.done.hero.\($0.finishedAt.timeIntervalSinceReferenceDate)" }
    }
}
