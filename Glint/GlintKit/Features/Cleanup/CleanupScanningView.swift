import GlintCore
import SwiftUI

/// 정리 scanning (DESIGN.md §10.9, render smartcare-scanning-*): one ring arc per catalog group, the found-so-far
/// numeral in the ring, the live path (secondary on the vivid sky, head-truncated), the promise copy and one stage
/// row per group. Ring and rows read the same `scanStages`, so they cannot disagree. The arcs interpolate over
/// `Motion.progress` (the ring's own animation) and the numerals roll with them; the comet runs on the scan clock.
struct CleanupScanningView: View {
    @AppStorage("privacy.hidePaths") private var maskPaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    private var hidePaths: Bool { maskPaths || sharing }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.cleanup
        let stages = store.scanStages
        // Floored, as 점검's ring: never 100 % before the last category is in.
        let percent = Int((store.scanFraction * 100).rounded(.down))
        let found = ByteCountText.split(store.foundSoFarBytes)
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            ScanProgressRing(segments: stages.map(\.fraction), diameter: GlintTheme.Size.progressRing,
                             lineWidth: GlintTheme.Size.progressRingLine, sweeping: true,
                             accessibilityValueText: L("\(percent)%, \(CleanupFormat.bytes(store.foundSoFarBytes)) 찾음", "\(percent)%, \(CleanupFormat.bytes(store.foundSoFarBytes)) found")) {
                VStack(spacing: 4) {
                    GlintNumeral(value: found.value, unit: found.unit, size: .ring)
                    Text(L("지금까지 찾음", "Found so far")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    Text("\(percent)%")
                        .font(GlintTheme.Typography.numeralInline)
                        .foregroundStyle(p.textSecondary)
                        .contentTransition(.numericText(value: Double(percent)))
                }
                // The numbers roll with the arcs (same 0.35 s); Reduce Motion: they change in place.
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress), value: store.foundSoFarBytes)
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress), value: percent)
            }
            VStack(alignment: .leading, spacing: 0) {
                // Secondary ink: the column sits outside the backdrop's quiet zone, where accentText and tertiary
                // fall below 4.5:1 on the vivid sky (DESIGN.md §3.2); the ring's percent likewise.
                GlintEyebrow(ko: L("스캔 중", "Scanning"), en: "scanning")
                Text(title(store))
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, GlintTheme.Space.s)
                Text(hidePaths ? L("경로 가림", "Hidden path") : store.progress?.currentPath.map(CleanupFormat.path) ?? " ")
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.top, GlintTheme.Space.s)
                    .accessibilityLabel(L("지금 보는 위치", "Current location"))
                    .accessibilityValue(hidePaths ? L("경로 가림", "Hidden path") : store.progress?.currentPath ?? "")
                Text(L("아직 아무것도 지우지 않아요. 다 찾은 다음 보여 드릴게요.", "Nothing has been deleted. Results will appear after the scan."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .padding(.top, GlintTheme.Space.m)
                // Each row cross-fades its mark and rolls its value when its group turns active or done (0.18 s,
                // ScanStageRow's own animation; Reduce Motion: replaced at once).
                VStack(spacing: 0) {
                    ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                        if index > 0 { GlintHairline() }
                        ScanStageRow(title: store.title(forGroup: stage.id), state: Self.stageState(stage.state))
                    }
                }
                .padding(.horizontal, GlintTheme.Space.l)
                .padding(.vertical, GlintTheme.Space.xs)
                .glintPanel()
                .padding(.top, GlintTheme.Space.xl)
            }
            // Narrower than its 400 pt only when the window is (900 pt): a fixed column made the detail wider than the
            // window there, and the split view pushed the sidebar out to fit it (§11).
            .frame(minWidth: Self.minColumn, maxWidth: GlintTheme.Size.progressColumn, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }

    /// The text column's narrowest (the ring keeps its size beside it).
    static let minColumn: CGFloat = 280

    private func title(_ store: CleanupStore) -> String {
        // Held for the ring's last 0.35 s after the scan ended (CleanupScreen): say it is complete.
        if store.phase != .scanning || store.scanFraction >= 1 { return L("다 찾았어요", "Scan complete") }
        guard let group = store.activeGroup else { return L("정크를 찾는 중", "Finding junk") }
        let name = store.title(forGroup: group)
        return L("\(name)\(CleanupCopy.josa(name, "을", "를")) 살펴보는 중", "Checking \(name)")
    }

    /// A stage's state in ScanStageRow's terms (the scan and the run lists share it).
    static func stageState(_ state: CleanupStore.StageState) -> GlintStageState {
        switch state {
        case .done(let bytes): .done(CleanupFormat.bytes(bytes))
        case .active(let bytes): .active(CleanupFormat.bytes(bytes))
        case .waiting: .waiting
        }
    }
}

/// 정리 cleaning: one ring arc per catalog group of the plan (the scan's "ring = stages" rule), the freed-so-far
/// numeral in it, the item count and the path being disposed, what happens to it, and one stage row per group.
/// The disposal cannot be stopped half way (the bar shows 중지 disabled).
struct CleanupCleaningView: View {
    @AppStorage("privacy.hidePaths") private var maskPaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    private var hidePaths: Bool { maskPaths || sharing }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.cleanup
        let progress = store.cleaningProgress
        let completed = progress?.completed ?? 0
        let total = max(progress?.total ?? 0, 1)
        let fraction = min(1, Double(completed) / Double(total))
        let percent = Int((fraction * 100).rounded(.down))
        let stages = store.cleaningStages
        // Freed bytes, the number the done hero then counts up to (a Trash move frees nothing yet; the rows count it,
        // as the done rows do).
        let freed = progress?.freedBytes ?? 0
        let freedParts = ByteCountText.split(freed)
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            ScanProgressRing(segments: stages.isEmpty ? [fraction] : stages.map(\.fraction),
                             diameter: GlintTheme.Size.progressRing, lineWidth: GlintTheme.Size.progressRingLine,
                             sweeping: fraction < 1, accessibilityTitle: L("정리 진행률", "Cleanup progress"),
                             accessibilityValueText: fraction >= 1 ? L("완료, \(CleanupFormat.bytes(freed)) 확보", "Complete, \(CleanupFormat.bytes(freed)) removed")
                                 : L("\(percent)%, \(CleanupFormat.bytes(freed)) 확보", "\(percent)%, \(CleanupFormat.bytes(freed)) removed")) {
                VStack(spacing: 4) {
                    GlintNumeral(value: freedParts.value, unit: freedParts.unit, size: .ring)
                    Text(L("지금까지 확보", "Removed so far")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    Text("\(percent)%")
                        .font(GlintTheme.Typography.numeralInline)
                        .foregroundStyle(p.textSecondary)
                        .contentTransition(.numericText(value: Double(percent)))
                }
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress), value: freed)
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress), value: percent)
            }
            VStack(alignment: .leading, spacing: 0) {
                // The scanning screen's ink (the calm sky would allow accentText; one look for both ring screens).
                GlintEyebrow(ko: L("정리 중", "Cleaning"), en: "cleaning")
                Text(L("항목 \(CleanupFormat.count(completed))개 / \(CleanupFormat.count(progress?.total ?? 0))개", "\(CleanupFormat.count(completed)) / \(CleanupFormat.count(progress?.total ?? 0)) items"))
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .monospacedDigit()
                    .contentTransition(.numericText(value: Double(completed)))
                    .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: completed)
                    .padding(.top, GlintTheme.Space.s)
                Text(hidePaths ? L("경로 가림", "Hidden path") : progress?.currentPath.map(CleanupFormat.path) ?? " ")
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.top, GlintTheme.Space.s)
                    .accessibilityLabel(L("지금 정리하는 위치", "Cleaning now"))
                    .accessibilityValue(hidePaths ? L("경로 가림", "Hidden path") : progress?.currentPath ?? "")
                Text(L("확인한 항목만 지우고, 지우기 직전에 한 번 더 확인해요. 그사이 바뀐 파일이나 실행 중인 앱의 파일은 건너뛰어요.", "Glint rechecks confirmed items before removal and skips files that changed or belong to running apps."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, GlintTheme.Space.m)
                if !stages.isEmpty {
                    // The scan list's shapes with the run's verb: done = check + bytes, running = spinner +
                    // "정리하는 중 · bytes", waiting = dashed circle + "대기"; never a check for work not done yet.
                    VStack(spacing: 0) {
                        ForEach(Array(stages.enumerated()), id: \.element.id) { index, stage in
                            if index > 0 { GlintHairline() }
                            ScanStageRow(title: store.title(forGroup: stage.id),
                                         state: CleanupScanningView.stageState(stage.state), activeWord: L("정리하는 중", "Cleaning"))
                        }
                    }
                    .padding(.horizontal, GlintTheme.Space.l)
                    .padding(.vertical, GlintTheme.Space.xs)
                    .glintPanel()
                    .padding(.top, GlintTheme.Space.xl)
                }
                if let trashed = progress?.trashedBytes, trashed > 0 {
                    Label(L("휴지통으로 옮김 \(CleanupFormat.bytes(trashed))", "Moved to Trash \(CleanupFormat.bytes(trashed))"), systemImage: "trash")
                        .font(GlintTheme.Typography.callout)
                        .foregroundStyle(p.textSecondary)
                        .padding(.top, GlintTheme.Space.m)
                }
            }
            .frame(minWidth: CleanupScanningView.minColumn, maxWidth: GlintTheme.Size.progressColumn, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }
}
