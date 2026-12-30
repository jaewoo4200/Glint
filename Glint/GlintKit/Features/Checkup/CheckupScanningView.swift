import GlintCore
import SwiftUI

/// 점검 · 스캔 중 (research/design/final-renders/smartcare-scanning-*, DESIGN.md §10.9): the segmented ring (one arc
/// per stage, so the ring and the list can never disagree) with what the scan has picked to free so far ("확보 가능",
/// the results hero's words and number; "찾음" on 점검 surfaces is everything the scans found, `totalFoundBytes`), and
/// the stage list with the live path. Nothing is deleted here; the copy says so.
///
/// Every stage mark reads one store state (`CheckupStore.state(of:)`): the row, the arc's comet and the title move to
/// the next stage on the same update, the moment the stage before settles.
struct CheckupScanningView: View {
    @AppStorage("privacy.hidePaths") private var maskPaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    private var hidePaths: Bool { maskPaths || sharing }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    private let areas = CheckupStore.Area.allCases
    private let diameter = GlintTheme.Size.progressRing
    @Namespace private var stageNamespace
    @State private var focus: ScanFocus
    @Environment(\.glintMotionTime) private var frozen
    @Environment(\.appearsActive) private var active

    init(focus: ScanFocus = ScanFocus()) {
        _focus = State(initialValue: focus)
    }

    var body: some View {
        let store = model.checkup
        let reclaimable = store.reclaimableBytes
        let numeral = ByteCountText.split(reclaimable)
        let segments = areas.map { store.progress(of: $0) }
        // The 잡동사니 walk has no total while it runs (files seen, then duplicate hashing): its arc is drawn without a
        // fill and the comet loops the whole arc (§10.9: an arc never shows unfinished work as nearly done). The percent
        // counts what the ring fills, so the two never disagree.
        let walking: Set<Int> = Set(areas.indices.filter { areas[$0].reviewOnly && store.state(of: areas[$0]) == .scanning })
        let filled = segments.indices.reduce(0.0) { $0 + (walking.contains($1) ? 0 : segments[$1]) }
        let percent = Int((filled / Double(max(segments.count, 1)) * 100).rounded(.down))
        let title = title(store)
        let index = store.scanningArea.flatMap { areas.firstIndex(of: $0) }
        let percentFirst = focus.showsPercent
        let valueText = L("\(percent)%, \(CheckupCopy.bytes(reclaimable)) 확보 가능", "\(percent)%, \(CheckupCopy.bytes(reclaimable)) reclaimable")
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            // One arc per stage, filled from the store's real per-stage progress (interpolated 0.35 s by the ring); the
            // comet sweeps the active arc on the scan clock (off under Reduce Motion, paused in an inactive window). The
            // active stage is the store's (the row beside it says "찾는 중" on the same update), so an arc whose turn it
            // is gets the comet before it reports anything.
            Button {
                focus.swap(at: frozen ?? ProcessInfo.processInfo.systemUptime)
            } label: {
                ScanProgressRing(segments: segments, diameter: diameter - 28,
                                 lineWidth: 5, sweeping: true, decorative: true,
                                 indeterminateStages: walking, activeStage: index, scanFocus: focus) {
                    VStack(spacing: GlintTheme.Space.xs) {
                        GlintNumeral(value: percentFirst ? String(percent) : numeral.value,
                                     unit: percentFirst ? "%" : numeral.unit, size: .ring)
                            .lineLimit(1)
                            .minimumScaleFactor(0.65)
                            .frame(maxWidth: 148)
                        Text(percentFirst ? L("점검 진행률", "Scan progress") : L("확보 가능", "Reclaimable"))
                            .font(GlintTheme.Typography.callout)
                            .foregroundStyle(p.textSecondary)
                        Text(percentFirst ? L("\(CheckupCopy.bytes(reclaimable)) 확보 가능", "\(CheckupCopy.bytes(reclaimable)) reclaimable") : "\(percent)%")
                            .font(GlintTheme.Typography.callout.weight(.semibold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.78)
                            .frame(maxWidth: 130)
                            .monospacedDigit()
                            .foregroundStyle(p.textSecondary)
                            .contentTransition(.numericText())
                    }
                    .id(percentFirst)
                    .transition(a.reduceMotion ? .identity : .scale(scale: 0.85).combined(with: .opacity))
                    .animation(rolling, value: reclaimable)
                    .animation(rolling, value: percent)
                }
                .frame(width: diameter, height: diameter)
                .contentShape(Circle())
                .modifier(ScanGlass())
                .animation(a.reduceMotion ? nil : .spring(duration: 0.44, bounce: 0.24), value: percentFirst)
            }
            .buttonStyle(ScanLensButtonStyle())
            .onContinuousHover { phase in
                guard active else { return }
                switch phase {
                case .active(let location):
                    focus.hover(location, diameter: diameter, count: areas.count)
                case .ended: focus.clear()
                }
            }
            .accessibilityLabel(L("점검 진행률", "Scan progress"))
            .accessibilityValue(valueText)
            .accessibilityHint(switchHint)
            .help(switchHint)
            .accessibilityAddTraits(.updatesFrequently)
            VStack(alignment: .leading, spacing: 0) {
                // Secondary ink: the column beside the ring sits outside the backdrop's quiet zone, where accentText
                // and tertiary fall below 4.5:1 on the vivid sky (DESIGN.md §3.2).
                GlintEyebrow(ko: L("점검 중", "Checking"), en: "scanning")
                // One fade-through per stage change (the old title out, then the new one in), so no frame ever
                // shows two titles printed over each other. Reduce Motion: swapped.
                ZStack(alignment: .leading) {
                    Text(title)
                        .font(GlintTheme.Typography.titleLarge)
                        .foregroundStyle(p.textPrimary)
                        .lineLimit(1)
                        .id(title)
                        .transition(titleTransition)
                }
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: title)
                .padding(.top, GlintTheme.Space.s)
                Text(hidePaths ? L("경로 가림", "Hidden path") : CheckupCopy.path(store.currentPath))
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.top, GlintTheme.Space.s)
                    .accessibilityLabel(L("지금 살펴보는 위치", "Current location"))
                    .accessibilityValue(hidePaths ? L("경로 가림", "Hidden path") : store.currentPath ?? "")
                Text(L("아직 아무것도 지우지 않아요. 다 찾은 다음 보여 드릴게요.", "Nothing has been deleted. Results will appear after the scan."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .padding(.top, GlintTheme.Space.m)
                VStack(spacing: 0) {
                    ForEach(areas.indices, id: \.self) { i in
                        let area = areas[i]
                        ScanStageRow(title: area.title, state: stage(area, store),
                                     scanNamespace: stageNamespace, highlighted: focus.highlighted == i)
                            .contentShape(Rectangle())
                            .onHover { focus.hoverRow(i, count: areas.count, inside: $0 && active) }
                        if area != areas.last { GlintHairline() }
                    }
                }
                .animation(a.reduceMotion ? nil : .spring(duration: 0.46, bounce: 0.14), value: index)
                .padding(.horizontal, GlintTheme.Space.l)
                .padding(.vertical, GlintTheme.Space.xs)
                .glintPanel()
                .padding(.top, GlintTheme.Space.xxl)
            }
            .frame(width: GlintTheme.Size.progressColumn, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .onChange(of: active) { _, isActive in if !isActive { focus.clear() } }
    }

    private var switchHint: String {
        focus.showsPercent
            ? L("확보 가능한 용량을 크게 보기", "Show reclaimable space in large type")
            : L("점검 진행률을 크게 보기", "Show percentage in large type")
    }

    /// The scanning numerals' roll: the ring's progress duration, nil under Reduce Motion.
    private var rolling: Animation? { a.reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.progress) }

    /// The title's fade-through: the outgoing title fades in the first half of `Motion.standard`, the incoming one in
    /// the second half. Reduce Motion: no transition.
    private var titleTransition: AnyTransition {
        guard !a.reduceMotion else { return .identity }
        let half = GlintTheme.Motion.standard / 2
        return .asymmetric(insertion: .opacity.animation(.easeOut(duration: half).delay(half)),
                           removal: .opacity.animation(.easeOut(duration: half)))
    }

    /// The stage underway names the screen (the store moves it to the next stage on the update that settles the one
    /// before, so a stage change is one fade-through, never A -> a fallback -> B, §7). A stage waiting for a disposal
    /// started on a module's screen names the wait. With no stage underway: every stage done, or 정리 still reading
    /// categories no stage shows after the last of its stages (시스템 캐시 · 로그, when switched on), or the scan just
    /// starting (only until the first stage begins, which is at once).
    private func title(_ store: CheckupStore) -> String {
        if let module = store.waitingFor { return CheckupCopy.waiting(for: module) }
        if store.scanningArea == .clutter {
            switch model.clutter.progress?.phase {
            case .hashing: return L("중복 파일을 대조하는 중", "Checking duplicates")
            case .comparingImages: return L("비슷한 사진을 비교하는 중", "Comparing photos")
            case .walking, nil: return model.clutter.lastScanFocused ? L("주요 폴더를 살펴보는 중", "Checking common folders") : L("홈 폴더를 살펴보는 중", "Checking home folder")
            case .done: return L("파일 목록을 정리하는 중", "Preparing results")
            }
        }
        if let area = store.scanningArea { return area.scanTitle }
        let finished = store.finishedStageCount
        if finished == areas.count { return L("다 찾았어요", "Scan complete") }
        return finished > 0 ? L("정리 스캔을 마무리하는 중", "Finishing Cleanup scan") : L("살펴볼 준비를 하는 중", "Preparing scan")
    }

    private func clutterDetail(_ store: CheckupStore) -> String {
        if let progress = model.clutter.progress {
            switch progress.phase {
            case .hashing: return ClutterScanStage.duplicateDetail(progress)
            case .comparingImages: return "\(progress.imagesCompared.formatted()) / \(progress.imageCandidates.formatted())"
            case .walking, .done: break
            }
        }
        let count = L("파일 \(CheckupCopy.count(store.clutterFilesSeen))개", "\(CheckupCopy.count(store.clutterFilesSeen)) files")
        return count + (model.clutter.liveRate.map { " · " + $0 } ?? "")
    }

    /// Shape + words for each stage: done = check + value, active = spinner + "찾는 중 · 0.6 GB", waiting = dashed
    /// circle + "대기". Never a check for work that has not finished.
    private func stage(_ area: CheckupStore.Area, _ store: CheckupStore) -> GlintStageState {
        switch store.state(of: area) {
        case .found(let bytes, let count): .done(area == .performance ? L("\(CheckupCopy.count(count))개", "\(CheckupCopy.count(count))") : CheckupCopy.bytes(bytes))
        case .clean: .done(L("없음", "None"))
        case .scanning:
            if area == .clutter {
                .active(clutterDetail(store))
            } else if area == .applications || area == .performance {
                .active(L("살펴보는 중", "Checking"))
            } else {
                .active(CheckupCopy.bytes(store.bytes(area)))
            }
        case .waiting, .stopped, .failed: .waiting
        }
    }
}
