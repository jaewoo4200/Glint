import GlintCore
import SwiftUI

/// 성능 results: the header with the screen's number (살펴볼 만한 항목, the same count as the sidebar badge), the
/// maintenance tasks on the left (PerformanceMaintenancePanel) and on the right the login and background items in one
/// system `Table` (PerformanceLoginItemsPanel) over the heavy processes (PerformanceProcessesPanel, at most
/// `processShare` of the column's height, less in a short window so the Table keeps a few rows, its rows scrolling past
/// that). Both columns run to the same bottom edge. Header, panels and the
/// maintenance rows rise in on entry (DESIGN.md §7, `.glintReveal`, 35 ms apart), once per scan: a return visit from
/// another module shows them at rest. The Table's rows do not rise (AppKit draws them, and its panel does not blur).
/// Nothing is preselected; the bar (drawn by the shell) shows the store's counts and opens the confirmation sheet.
/// `focusReview` is PerformanceScreen's one-shot "the scan just ended" request; the login-items Table spends it.
struct PerformanceResultsView: View {
    @Binding var focusReview: Bool
    @Environment(AppModel.self) private var model
    @State private var narrow = false
    @State private var rightColumnHeight: CGFloat = 0

    /// The most of the right column the process panel may take; the login-items Table keeps the rest. A short column
    /// (the 900 x 600 window) gives the Table more of it, so it shows more than a row and a half.
    private static func processShare(_ columnHeight: CGFloat) -> CGFloat { columnHeight < 460 ? 0.34 : 0.42 }

    var body: some View {
        @Bindable var store = model.performance
        let token = PerformanceRevealToken.results(store)
        VStack(alignment: .leading, spacing: 0) {
            PerformanceResultsHeader()
                .glintReveal(index: 0, token: token)
            HStack(alignment: .top, spacing: GlintTheme.Space.gridGap) {
                PerformanceMaintenancePanel(revealFrom: 4, revealToken: token)
                    .frame(width: narrow ? PerformanceLayout.narrowSideColumn : GlintTheme.Size.sideColumn)
                    .glintReveal(index: 1, token: token)
                VStack(spacing: GlintTheme.Space.gridGap) {
                    PerformanceLoginItemsPanel(focusRequest: $focusReview, narrow: narrow)
                        .glintReveal(index: 2, token: token, blurs: false)
                    PerformanceProcessesPanel(maxHeight: rightColumnHeight == 0
                                              ? PerformanceProcessesPanel.rowHeight * 5 + 90
                                              : rightColumnHeight * Self.processShare(rightColumnHeight),
                                              narrow: narrow)
                        .glintReveal(index: 3, token: token)
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { value in
                    rightColumnHeight = value
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .padding(.top, GlintTheme.Space.xl)
            // A narrow window (900 pt minimum) gives the table's name column the room the side column gives up.
            .onGeometryChange(for: Bool.self) { proxy in
                proxy.size.width < PerformanceLayout.wideResultsWidth
            } action: { value in
                narrow = value
            }
        }
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, GlintTheme.Space.m)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .searchable(text: $store.searchText, placement: .toolbar, prompt: L("이름, 레이블 또는 경로", "Name, label or path"))
    }
}

/// Title, the no-preselection promise and the scan time on the left; on the right the screen's number: rows worth a
/// look (removable broken agents + local snapshots), counted up once per scan with the entrance (Reduce Motion, or a
/// return visit whose entrance already played: the final value).
struct PerformanceResultsHeader: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @State private var shown: Double = 0

    var body: some View {
        let store = model.performance
        let count = store.attentionCount
        let breakdown = PerformanceCopy.attentionBreakdown(broken: store.remainingBrokenItems.count,
                                                          snapshots: store.remainingSnapshots.count)
        HStack(alignment: .bottom, spacing: GlintTheme.Space.xl) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                GlintEyebrow(ko: PerformanceCopy.eyebrow, en: "review")
                Text(L("유지관리 · 로그인 항목 · 프로세스", "Maintenance · Login items · Processes"))
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: GlintTheme.Space.xs + GlintTheme.Space.xxs) {
                    Image(systemName: "hand.raised.fill").font(GlintTheme.Typography.glyphInline)
                        .foregroundStyle(p.warningText)
                        .accessibilityHidden(true)
                    Text(PerformanceCopy.noPreselection)
                }
                .font(GlintTheme.Typography.body)
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
                .padding(.top, GlintTheme.Space.xxs)
                if let scannedAt = store.scannedAt {
                    Text(L("\(PerformanceCopy.dateTime(scannedAt)) 스캔", "Scan \(PerformanceCopy.dateTime(scannedAt))") + (store.scanDuration.map { " · \(PerformanceCopy.duration($0))" } ?? ""))
                        .font(GlintTheme.Typography.captionNumeral)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: GlintTheme.Space.xxs) {
                HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
                    GlintCountingNumeral(shown: shown, target: .count(count, unit: L("개", " items")), size: .tile)
                    Text(L("살펴볼 만한 항목", "Items to review")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                }
                Text(breakdown)
                    .font(GlintTheme.Typography.callout)
                    .monospacedDigit()
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(L("살펴볼 만한 항목", "Items to review"))
            .accessibilityValue(L("\(PerformanceCopy.count(count))개, \(breakdown)", "\(PerformanceCopy.count(count)) items, \(breakdown)"))
        }
        .task(id: count) {
            // Pure view state: the count-up (DESIGN.md §7, 0.9 s). The entrance claimed the scan's token on appear, so
            // "played" here means an earlier visit already counted it.
            let played = PerformanceRevealToken.results(store).map { GlintRevealLedger.hasPlayed($0) } ?? false
            if a.reduceMotion || played {
                shown = Double(count)
            } else {
                withAnimation(.easeOut(duration: GlintTheme.Motion.countUp)) { shown = Double(count) }
            }
        }
    }
}
