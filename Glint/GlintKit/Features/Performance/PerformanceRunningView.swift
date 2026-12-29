import GlintCore
import SwiftUI

/// Applying the plan, in the scanning screen's layout so the run's ring sits where the scan's was (DESIGN.md §10.9):
/// one arc per group of the plan (snapshot deletions, then login items, the order the run takes them) at 232 / 6, the
/// finished count in the centre, and on the right the group rows (ScanStageRow with the run's verb: check when its
/// engine finished, spinner + "적용하는 중 · 1 / 3" while it runs, dashed "대기" before), the step that just finished
/// and what can be undone. Each arc fills with its group's finished share and nothing more; the running group is the
/// ring's active arc, so its comet loops the whole arc until the first step reports. Until then the arc is drawn as an
/// indeterminate one (`runUnreportedArcs`), so Reduce Motion, which has no comet, shows the ring's still quarter arc
/// there instead of an empty track. The arcs interpolate (0.35 s, the ring's own motion), the count rolls with them.
/// What can be undone is said once, in the note under the title.
/// Bar: [N개 중 M개 처리 · 로그인 항목 바꾸는 중] (drawn by the shell).
struct PerformanceRunningView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.performance
        let groups = store.runGroups
        let title = PerformanceCopy.runTitle(store)
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            ScanProgressRing(segments: groups.map { store.runProgress(of: $0) },
                             diameter: GlintTheme.Size.progressRing, lineWidth: GlintTheme.Size.progressRingLine, sweeping: true,
                             indeterminateStages: store.runUnreportedArcs,
                             activeStage: store.runActiveIndex, accessibilityTitle: L("적용 진행률", "Progress"),
                             accessibilityValueText: L("\(PerformanceCopy.count(store.runTotal))개 중 \(PerformanceCopy.count(store.runCompleted))개 처리", "\(PerformanceCopy.count(store.runCompleted)) of \(PerformanceCopy.count(store.runTotal)) processed")) {
                VStack(spacing: GlintTheme.Space.xs) {
                    GlintNumeral(value: PerformanceCopy.count(store.runCompleted), unit: "/ \(PerformanceCopy.count(store.runTotal))",
                                 size: .ring)
                    Text(L("처리함", "Processed")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                }
                .animation(PerformanceMotion.progress(a.reduceMotion), value: store.runCompleted)
            }
            VStack(alignment: .leading, spacing: 0) {
                // Secondary ink, not accentText: this column sits on the vivid sky, outside the quiet zone (§3.2).
                GlintEyebrow(ko: L("적용 중", "Applying"), en: "applying")
                Text(title)
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .padding(.top, GlintTheme.Space.s)
                    .contentTransition(.opacity)
                    .animation(PerformanceMotion.state(a.reduceMotion), value: title)
                    .accessibilityAddTraits(.isHeader)
                Text(PerformanceCopy.runNote(store.activePlan))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                    .padding(.top, GlintTheme.Space.m)
                VStack(spacing: 0) {
                    ForEach(groups) { group in
                        ScanStageRow(title: PerformanceCopy.runGroupTitle(group), state: PerformanceCopy.runGroupState(group, store),
                                     activeWord: L("적용하는 중", "Applying changes"))
                        if group != groups.last {
                            GlintHairline()
                        }
                    }
                }
                .padding(.horizontal, GlintTheme.Space.l)
                .padding(.vertical, GlintTheme.Space.xs + GlintTheme.Space.xxs)
                .glintPanel()
                .padding(.top, GlintTheme.Space.xxl)
                Text(PerformanceCopy.runStepLine(store))
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.top, GlintTheme.Space.m)
            }
            .frame(width: PerformanceLayout.progressColumn, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }
}
