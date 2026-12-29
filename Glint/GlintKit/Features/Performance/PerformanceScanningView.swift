import GlintCore
import SwiftUI

/// 성능 scanning: the two-arc ring (one arc per stage, from `store.progress(of:)`, so the ring and the stage list can
/// never disagree), the stage rows with their counts, and "nothing changes yet" (DESIGN.md §10.9). The engines report
/// no sub-progress, so every stage is an indeterminate arc: empty while it runs, the comet looping the whole arc of the
/// stage in progress (Reduce Motion: a still quarter arc), full once it is in. The arcs interpolate over 0.35 s, the
/// centre count rolls and the rows trade spinner for check in the same beat (ScanStageRow's own 0.18 s). A finished scan
/// holds its closed ring and "다 찾았어요" for a moment before the review (the store's `finishHold`).
/// Bar: [3초째 · 로그인 항목 찾는 중][중지] (drawn by the shell; the stage count lives in the ring alone).
struct PerformanceScanningView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    private let stages = PerformanceStore.Stage.allCases

    var body: some View {
        let store = model.performance
        let title = PerformanceCopy.scanTitle(store)
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            // VoiceOver hears the stage count, never a made-up percentage of an arc that has no total.
            ScanProgressRing(segments: stages.map { store.progress(of: $0) },
                             diameter: GlintTheme.Size.progressRing, lineWidth: GlintTheme.Size.progressRingLine, sweeping: true,
                             indeterminate: true, activeStage: store.activeStage.flatMap { stages.firstIndex(of: $0) },
                             accessibilityTitle: L("스캔 진행률", "Scan progress"),
                             accessibilityValueText: L("\(stages.count)단계 중 \(store.finishedStageCount)단계 끝남", "\(store.finishedStageCount) of \(stages.count) steps complete")) {
                VStack(spacing: GlintTheme.Space.xs) {
                    GlintNumeral(value: PerformanceCopy.count(store.finishedStageCount), unit: "/ \(stages.count)", size: .ring)
                    Text(L("단계 끝남", "Step complete")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                }
                .animation(PerformanceMotion.progress(a.reduceMotion), value: store.finishedStageCount)
            }
            VStack(alignment: .leading, spacing: 0) {
                // Secondary ink, not accentText: this column sits on the vivid sky, outside the quiet zone (§3.2).
                GlintEyebrow(ko: PerformanceCopy.eyebrow, en: "scanning")
                Text(title)
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .padding(.top, GlintTheme.Space.s)
                    .contentTransition(.opacity)
                    .animation(PerformanceMotion.state(a.reduceMotion), value: title)
                    .accessibilityAddTraits(.isHeader)
                Text(L("아직 아무것도 바꾸지 않아요. 목록을 읽기만 하고, 다 찾은 다음 보여 드릴게요.", "Read-only scan. Review results before making changes."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                    .padding(.top, GlintTheme.Space.m)
                VStack(spacing: 0) {
                    ForEach(stages) { stage in
                        let state = PerformanceCopy.stageState(stage, store.stageStates[stage])
                        ScanStageRow(title: PerformanceCopy.stageTitle(stage), state: state,
                                     activeWord: PerformanceCopy.stageActiveWord(stage))
                        if stage != stages.last {
                            GlintHairline()
                        }
                    }
                }
                .padding(.horizontal, GlintTheme.Space.l)
                .padding(.vertical, GlintTheme.Space.xs + GlintTheme.Space.xxs)
                .glintPanel()
                .padding(.top, GlintTheme.Space.xxl)
            }
            .frame(width: PerformanceLayout.progressColumn, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }
}
