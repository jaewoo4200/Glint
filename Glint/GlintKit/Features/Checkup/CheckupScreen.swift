import GlintCore
import SwiftUI

/// 점검 (Checkup): the one-scan overview (research/design/final-renders/shell-smartcare-idle-*, smartcare-scanning-*,
/// smartcare-results-*, cleanup-done-*). Routes the phase to its screen and presents the confirmation sheet every run
/// goes through; the shell draws the module's action bar from `ShellBarState.checkup(_:)` below.
struct CheckupScreen: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a

    var body: some View {
        @Bindable var store = model.checkup
        Group {
            switch store.phase {
            case .idle: CheckupIdleView()
            case .scanning: CheckupScanningView()
            case .results, .running:
                CheckupResultsView().safeAreaInset(edge: .top) {
                    if store.phase == .results { CoverageNotice(coverage: store.coverage) }
                }
            case .done: CheckupDoneView(onRetry: store.requestRetry)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Phases cross-fade (opacity only: the idle screen holds the hero glass, and glass never scales, §17.1).
        // Everything else animates in its own scope: tiles, numerals, rings and stage rows key on their own values.
        .animation(GlintTheme.Motion.morph(reduceMotion: a.reduceMotion), value: store.phase)
        .sheet(item: $store.pendingPlan) { plan in
            // No halos inside: GlintConfirmSheet turns them off for its well, the only panel the sheet draws (§17.8).
            CheckupConfirmSheet(plan: plan, cancel: { store.pendingPlan = nil }, confirm: {
                store.pendingPlan = nil
                store.run(plan, diskFreeBefore: model.startupDisk?.usage?.free)
            })
        }
        // 다시 스캔 waits while a 정리 or 잡동사니 disposal is underway (a rescan would cancel it half way): keyed on the
        // running module too, so the action comes back on this screen the moment that run ends.
        .onChange(of: ToolbarKey(phase: store.phase, running: store.runningModule), initial: true) { _, key in
            model.setToolbarActions(key.phase == .results ? [rescanAction(store, running: key.running)] : [], for: .checkup)
        }
        // Not `initial`: coming back to a finished screen is not news; a scan or run ending while it is up is.
        .onChange(of: store.phase) { _, phase in announce(phase, store) }
        .onDisappear {
            // A departing screen finishes its removal transition after the switch: if 점검 is selected again by then,
            // the new screen owns the toolbar slot and any dry run or sheet it started, so this one leaves them be.
            // (Leaving 점검 already dropped its toolbar slot at the switch; a tile's "검토" and "모두 검토" abandon
            // the dry run themselves.)
            guard model.selectedModule != .checkup else { return }
            model.setToolbarActions([], for: .checkup)
            // Leaving while "준비 중" or with the sheet up: the selection may change elsewhere, so no sheet comes back.
            store.abandonPlanning()
        }
    }

    private struct ToolbarKey: Equatable {
        var phase: CheckupStore.Phase
        var running: Module?
    }

    private func rescanAction(_ store: CheckupStore, running: Module?) -> ModuleToolbarAction {
        ModuleToolbarAction(title: L("다시 스캔", "Rescan"), symbol: "arrow.clockwise",
                            help: running.map { CheckupCopy.waitsFor($0, then: L("다시 스캔할", "rescan")) },
                            isEnabled: running == nil) { store.scan() }
    }

    /// VoiceOver hears what the eye sees when the screen changes on its own (DESIGN.md §9).
    private func announce(_ phase: CheckupStore.Phase, _ store: CheckupStore) {
        let text: String? = switch phase {
        case .results:
            CheckupCopy.resultsAnnouncement(runnable: store.runnableBytes,
                                            stopped: store.tiles.contains { $0.state == .stopped }, itemCount: store.runnableCount)
        case .done: store.report.map { CheckupCopy.doneAnnouncement(cleaned: $0.cleanedBytes, skipped: $0.skippedCount, itemCount: $0.cleanedCount) }
        case .idle, .scanning, .running: nil
        }
        if let text { AccessibilityNotification.Announcement(text).post() }
    }
}

// MARK: - Action bar (DESIGN.md §10.10), drawn by the shell
//   scanning  [약 40초 남음 · 4단계 중 1단계 끝남] [중지 (Esc)]
//   results   [항목 32개 · 영역 3개] [모두 검토] [실행 31.0 GB (Return)]   ([◌ 준비 중 31.0 GB] busy during the dry
//             run; [실행 0 B] disabled when nothing is selected; disabled with "정리가 끝나면 실행할 수 있어요" while a
//             정리 or 잡동사니 disposal is underway)
//   running   [정리 중 · 항목 12/32 끝남] [중지 (disabled)]   ("잡동사니 옮기기를 기다리는 중" in the summary while a
//             stage waits for a disposal started on that module's screen; the scanning bar says it in place of the time)
//   done      [31.0 GB 확보 · 건너뛴 항목 없음] [기록 보기] [완료 (Return)]   ("다시 시도 준비 중" in the summary
//             while a retry's dry run is out)
extension ShellBarState {
    static func checkup(_ model: AppModel) -> ShellBarState? {
        let store = model.checkup
        switch store.phase {
        case .idle:
            return nil
        case .scanning:
            let stages = CheckupStore.Area.allCases.count
            // A stage waiting for a disposal started on a module's screen says so instead of a time it cannot know.
            return ShellBarState(lead: "", live: { now in
                (store.waitingFor.map { CheckupCopy.waiting(for: $0) } ?? (store.scanningArea == .clutter ? model.clutter.walkLabel : CheckupCopy.remaining(store.secondsRemaining(now: now))),
                 L("\(stages)단계 중 \(store.finishedStageCount)단계 끝남", "\(store.finishedStageCount) of \(stages) steps complete"))
            }, secondary: GlintBarAction(title: L("중지", "Stop"), symbol: "stop.fill", shortcut: .cancelAction) { store.stop() },
               primary: store.scanningArea == .clutter && model.clutter.phase == .scanning ? model.clutter.scanPauseAction : nil)
        case .results:
            let runnable = store.runnableCount > 0
            let tail = store.runningModule.map { CheckupCopy.waitsFor($0, then: L("실행할", "run")) }
                ?? (runnable ? L("영역 \(store.includedAreaCount)개", "\(store.includedAreaCount) areas") : L("포함할 영역을 골라 주세요", "Choose areas to include"))
            return ShellBarState(lead: runnable ? L("항목 \(CheckupCopy.count(store.runnableCount))개", "\(CheckupCopy.count(store.runnableCount)) items") : L("실행할 항목이 없어요", "Nothing to run"),
                                 tail: tail,
                                 secondary: GlintBarAction(title: L("모두 검토", "Review All")) { model.selectedModule = store.openFullReview() },
                                 primary: runAction(store, runnable: runnable))
        case .running:
            // A run cannot stop half way (each item is logged, then disposed): the stop pill stays, disabled.
            let progress = store.runningProgress
            let counts = L("항목 \(CheckupCopy.count(progress?.completed ?? 0))/\(CheckupCopy.count(progress?.total ?? 0)) 끝남", "\(CheckupCopy.count(progress?.completed ?? 0))/\(CheckupCopy.count(progress?.total ?? 0)) items complete")
            return ShellBarState(lead: L("정리 중", "Cleaning"),
                                 tail: store.waitingFor.map { CheckupCopy.waiting(for: $0) } ?? counts,
                                 secondary: GlintBarAction(title: L("중지", "Stop"), symbol: "stop.fill", isEnabled: false))
        case .done:
            let report = store.report
            let skipped = report?.skippedCount ?? 0
            // A failure row's "다시 시도" plans first: the summary says so while it does (the row shows the spinner).
            let tail = store.isPlanning ? L("다시 시도 준비 중", "Preparing retry") : (skipped > 0 ? L("\(CheckupCopy.count(skipped))개 건너뜀", "\(CheckupCopy.count(skipped)) skipped") : L("건너뛴 항목 없음", "Nothing skipped"))
            let amount = (report?.cleanedBytes ?? 0) > 0
                ? L("\(CheckupCopy.bytes(report?.cleanedBytes ?? 0)) 정리", "\(CheckupCopy.bytes(report?.cleanedBytes ?? 0)) cleaned")
                : L("작업 \(CheckupCopy.count(report?.cleanedCount ?? 0))개 완료", "\(CheckupCopy.count(report?.cleanedCount ?? 0)) tasks complete")
            return ShellBarState(lead: amount, tail: tail,
                                 secondary: GlintBarAction(title: L("기록 보기", "View History"), symbol: "list.bullet.rectangle") { model.showHistory = true },
                                 primary: GlintBarAction(title: L("완료", "Done"), shortcut: .defaultAction) { store.startOver() })
        }
    }

    /// "실행 31.0 GB"; disabled with nothing selected (the pill stays, so including an area brings it back in place)
    /// or while a 정리 / 잡동사니 disposal is underway (the run would cancel it half way); "준비 중" with a spinner while
    /// the dry run for the sheet is underway (busy: presses are ignored, so a double click never starts a second plan,
    /// while "모두 검토" stays live). Return answers 실행, as it answers 정리's results primary: nothing on this screen
    /// consumes Return (no Table, no search field), and the press only plans: the sheet confirms.
    private static func runAction(_ store: CheckupStore, runnable: Bool) -> GlintBarAction {
        let amount = store.runnableBytes == 0 && store.runnableCount > 0
            ? L("\(CheckupCopy.count(store.runnableCount))개", "\(CheckupCopy.count(store.runnableCount))") : CheckupCopy.bytes(store.runnableBytes)
        return store.isPlanning
            ? GlintBarAction(title: L("준비 중", "Preparing"), amount: amount, symbol: "play.fill", isBusy: true)
            : GlintBarAction(title: L("실행", "Run"), amount: amount, symbol: "play.fill", shortcut: .defaultAction,
                             isEnabled: runnable && store.runningModule == nil) { store.requestPlan() }
    }
}

/// Idle: the scan's real scope (one line per stage it runs), the hero, and what the last checkup found. The
/// composition is centred in the window (there is no bar on this screen), the panel's top on the display title's.
/// Not `GlintIdleLayout`: that layout centres the side panel on the hero column, and this screen keeps the panel's
/// top on the display title (the custom `checkupTitle` guide), which the shared layout has no slot for.
struct CheckupIdleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    private let areas = CheckupStore.Area.allCases

    var body: some View {
        GeometryReader { geometry in
            ScrollView {
                content(stacked: geometry.size.width < 860).frame(minHeight: geometry.size.height)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func content(stacked: Bool) -> some View {
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: GlintTheme.Space.xxxl))
            : AnyLayout(HStackLayout(alignment: .checkupTitle, spacing: GlintTheme.Space.xxxl))
        return layout {
            VStack(alignment: .leading, spacing: 0) {
                GlintEyebrow(ko: L("점검", "Checkup"), en: "checkup")
                Text(L("한 번의 스캔으로\nMac을 가볍게", "A lighter Mac\nin one scan"))
                    .font(GlintTheme.Typography.display)
                    .foregroundStyle(p.textPrimary)
                    .lineSpacing(4)
                    .alignmentGuide(.checkupTitle) { $0[.top] }
                    .padding(.top, GlintTheme.Space.m)
                Text(L("\(CheckupCopy.scopeList) 영역을 한꺼번에 살펴보고\n다시 만들어지는 안전한 항목만 미리 골라 둬요.", "Check \(CheckupCopy.scopeList) together.\nOnly safe, regenerable items are preselected."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                    .padding(.top, GlintTheme.Space.l)
                LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                          alignment: .leading, spacing: GlintTheme.Space.l) {
                    ForEach(areas) { area in
                        HStack(alignment: .top, spacing: GlintTheme.Space.m) {
                            // Straight on the aurora: the raised chip (a sunken well all but vanishes on the sky).
                            GlintIconWell(symbol: area.symbol, size: GlintTheme.Size.iconWell, onSky: true)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(area.title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                                Text(area.scopeDetail).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
                .padding(.top, GlintTheme.Space.xxl)
                HStack(spacing: GlintTheme.Space.xl) {
                    // A 정리 or 잡동사니 disposal underway (started on that module's screen): a checkup would reset its
                    // store and cancel it half way, so the hero is disabled (§10.2: no tint, textDisabled) and says why
                    // in place of the keycap hint. The store refuses the scan as well (the menu bar's 점검 시작).
                    let running = model.checkup.runningModule
                    HeroScanButton(title: L("스캔 시작", "Start Scan"), detail: model.clutter.focusCommonFolders ? L("빠른 검사", "Quick scan") : L("전체 검사", "Full scan"), scopeCount: areas.count,
                                   hint: running.map { CheckupCopy.waitsFor($0, then: L("점검을 시작할", "start Checkup")) } ?? CheckupCopy.heroHint) {
                        model.checkup.scan()
                    }
                    .disabled(running != nil)
                    if let running {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CheckupCopy.waitsFor(running, then: L("점검을 시작할", "start Checkup")))
                                .font(GlintTheme.Typography.callout.weight(.semibold)).foregroundStyle(p.textPrimary)
                            Text(L("시작한 작업은 끝까지 진행해요", "Actions in progress will finish")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                        }
                    } else {
                        ClutterScopePicker(store: model.clutter)
                    }
                }
                .padding(.top, GlintTheme.Space.xxxl)
            }
            .frame(maxWidth: 560, alignment: .leading)
            if !stacked { Spacer(minLength: 0) }
            LastCheckupPanel()
                .frame(width: stacked ? nil : GlintTheme.Size.sideColumn)
                .alignmentGuide(.checkupTitle) { $0[.top] }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.vertical, GlintTheme.Space.huge)
    }
}

private extension VerticalAlignment {
    /// The top of the idle screen's display title, shared by the "지난 점검" panel beside it.
    enum CheckupTitle: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { context[.top] }
    }

    static let checkupTitle = VerticalAlignment(CheckupTitle.self)
}

/// "지난 점검": the last checkup's found bytes and, when there are several summaries, a tiny bar history of the most
/// recent scans. Numbers come from the last-scans document.
struct LastCheckupPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let scans = model.checkup.lastScans.sorted { $0.finishedAt > $1.finishedAt }
        // The disk map summary is the disk's size, not something found to free: it stays out of this panel.
        let found = scans.filter { $0.module != .spaceMap }
        let last = found.first { $0.module == .checkup } ?? found.first
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            HStack {
                Text(L("지난 점검", "Last checkup")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let last {
                    Text(CheckupCopy.relative(last.finishedAt))
                        .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                }
            }
            if let last {
                let parts = ByteCountText.split(last.totalBytes)
                GlintNumeral(value: parts.value, unit: parts.unit, size: .tile)
                Text(L("찾음 · \(CheckupCopy.dateTime(last.finishedAt)) · 항목 \(CheckupCopy.count(last.itemCount))개", "Found · \(CheckupCopy.dateTime(last.finishedAt)) · \(CheckupCopy.count(last.itemCount)) items"))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                if found.count > 1 {
                    GlintHairline().padding(.vertical, GlintTheme.Space.xs)
                    LastScansHistory(scans: Array(found.prefix(4).reversed()), latest: last)
                }
            } else {
                Text(L("아직 점검한 적이 없어요.", "No checkups yet.")).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                Text(L("파일이 많으면 빠른 검사로 시작해 보세요. 확인하기 전에는 아무것도 지우지 않아요.", "Try Quick scan if you have many files. Nothing is removed until you confirm."))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
            }
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}

/// Up to four bars, oldest to newest, height proportional to the bytes found; the summary shown above is the accent
/// bar, the others are control-strength grey (>= 3:1, the bars carry data). Each bar says its module and date (they are
/// different scans). The bars grow from the baseline on the tile-reveal stagger the first time a history is shown;
/// coming back to the idle screen with the same scans shows them grown (§7 wants this screen still), a new scan grows
/// them again: one GlintRevealLedger token per history. The growth is a vertical scale from the baseline on the bar
/// alone (neither of `glintReveal`'s styles), so the panel's layout never moves. Reduce Motion: drawn grown.
private struct LastScansHistory: View {
    let scans: [ModuleScanSummary]
    let latest: ModuleScanSummary
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @State private var grown: Bool
    private let token: String
    private static let barHeight: CGFloat = 56

    init(scans: [ModuleScanSummary], latest: ModuleScanSummary) {
        self.scans = scans
        self.latest = latest
        token = Self.token(scans)
        _grown = State(initialValue: GlintRevealLedger.hasPlayed(token))
    }

    /// "checkup.history.<module>@<finishedAt>,…": a new scan in any module is a new history.
    private static func token(_ scans: [ModuleScanSummary]) -> String {
        "checkup.history." + scans.map { "\($0.module.rawValue)@\($0.finishedAt.timeIntervalSinceReferenceDate)" }
            .joined(separator: ",")
    }

    /// "10. 21." (DESIGN.md §12.1 date style, without the year).
    static func shortDate(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.month, .day], from: date)
        return "\(c.month ?? 0). \(c.day ?? 0)."
    }

    var body: some View {
        let peak = max(scans.map(\.totalBytes).max() ?? 1, 1)
        let up = grown || a.reduceMotion
        VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
            Text(L("최근 스캔 \(scans.count)회 · 찾은 용량", "Last \(scans.count) scans · Space found")).font(GlintTheme.Typography.captionNumeral).foregroundStyle(p.textSecondary)
            HStack(alignment: .bottom, spacing: GlintTheme.Space.m) {
                ForEach(Array(scans.enumerated()), id: \.element) { index, scan in
                    let isLatest = scan == latest
                    VStack(spacing: GlintTheme.Space.xs) {
                        Text(CheckupCopy.bytes(scan.totalBytes))
                            .font(GlintTheme.Typography.captionNumeral.weight(isLatest ? .semibold : .regular))
                            .foregroundStyle(isLatest ? p.textPrimary : p.textSecondary)
                            .lineLimit(1)
                            .fixedSize()
                            .opacity(up ? 1 : 0)
                        RoundedRectangle(cornerRadius: GlintTheme.Radius.bar, style: .continuous)
                            .fill(isLatest ? p.accentFill : p.controlStroke)
                            .frame(width: 30, height: max(4, Self.barHeight * CGFloat(Double(scan.totalBytes) / Double(peak))))
                            .scaleEffect(x: 1, y: up ? 1 : 0.08, anchor: .bottom)
                        VStack(spacing: 0) {
                            Text(scan.module.plainTitle)
                            Text(Self.shortDate(scan.finishedAt))
                        }
                        .font(GlintTheme.Typography.captionNumeral)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                        .fixedSize()
                    }
                    .frame(width: 58)
                    .animation(a.reduceMotion ? nil : GlintTheme.Motion.tileReveal(index: index, reduceMotion: false), value: grown)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L("\(scan.module.plainTitle), \(CheckupCopy.date(scan.finishedAt)), \(CheckupCopy.bytes(scan.totalBytes)) 찾음", "\(scan.module.plainTitle), \(CheckupCopy.date(scan.finishedAt)), \(CheckupCopy.bytes(scan.totalBytes)) found"))
                }
            }
        }
        .onAppear {
            // First sight of this history claims its token (the bars grow, scoped to `grown`); within the ledger's
            // window a re-created panel still belongs to the same entrance, after it the bars start grown.
            GlintRevealLedger.claim(token)
            grown = true
        }
        // A history that changes while the panel is up is seen grown: a later visit must not grow it again.
        .onChange(of: token) { _, now in GlintRevealLedger.claim(now) }
    }
}
