import GlintCore
import SwiftUI

/// Root of the 정리 (Cleanup) module's detail column: idle → scanning → results ⇄ review → cleaning → done
/// (research/design/DESIGN.md §10.2, §10.4–10.7, §10.9–10.12, Frost v2 §17.6). Routes the phase to its screen with
/// one transition per change, presents the confirmation sheet every destructive run goes through (the run starts once
/// the sheet has left, so the sheet and the bar never move at once), publishes the screen's toolbar actions and holds a
/// finished scan's or run's screen while its ring closes; the done screen then plays the rest of the completion
/// choreography (check → count-up → the disk re-read that moves the sidebar footer). The shell draws the module's
/// action bar from `ShellBarState.cleanup(_:)` below.
struct CleanupScreen: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a
    /// The screen on display. It follows the store, except that a finished scan or run keeps its screen for
    /// `Motion.progress` so the ring is seen to close before the next screen comes in. nil until first shown.
    @State private var shown: Screen?
    /// The screen a running hold hands over to.
    @State private var heldNext: Screen?
    /// The screen `shown` replaced (the results screen slides back in from the leading edge after the review).
    @State private var previous: Screen?
    /// Highlighted rows of the review table: the toolbar's Finder / ignore-list actions and Quick Look act on them.
    @State private var tableSelection = Set<LocationKey>()

    fileprivate enum Screen: Hashable { case idle, scanning, results, review, cleaning, done }

    /// Taller than any display in points (see the body's frame).
    static let idealHeight: CGFloat = 10_000

    fileprivate static func screen(_ store: CleanupStore) -> Screen {
        switch store.phase {
        case .idle: .idle
        case .scanning: .scanning
        case .results: store.showsReview ? .review : .results
        case .cleaning: .cleaning
        case .done: .done
        }
    }

    /// The screen the bar describes: the held one while a finish hold runs (CleanupStore.heldPhase), so the bar and
    /// the screen change together; otherwise the store's.
    fileprivate static func barScreen(_ store: CleanupStore) -> Screen {
        switch store.heldPhase {
        case .scanning?: .scanning
        case .cleaning?: .cleaning
        default: screen(store)
        }
    }

    var body: some View {
        @Bindable var store = model.cleanup
        let target = Self.screen(store)
        let current = shown ?? target
        ZStack {
            switch current {
            // Opacity only: the idle screen holds the hero glass, and glass never scales (§17.1, blurReplace does).
            case .idle: CleanupIdleView().transition(.opacity)
            case .scanning: CleanupScanningView().transition(heroTransition)
            case .results:
                CleanupResultsView(onReview: { category in Self.openReview(store, category) })
                    .transition(resultsTransition)
            case .review: CleanupReviewView(tableSelection: $tableSelection).transition(reviewTransition)
            case .cleaning: CleanupCleaningView().transition(heroTransition)
            case .done: CleanupDoneView(onRetry: store.requestRetry).transition(heroTransition)
            }
        }
        // An ideal height taller than any window: the window's split view takes the detail's ideal height when that is
        // the shorter one, so a review search that leaves a few rows (or the results at the 900 × 600 minimum) left a
        // bare band of window under the whole split view. The window's size never follows it (fixed default size,
        // contentMinSize resizability).
        .frame(maxWidth: .infinity, minHeight: 0, idealHeight: Self.idealHeight, maxHeight: .infinity)
        // The screen change is the one move of the moment (§7); everything inside a screen animates on its own values.
        .animation(GlintTheme.Motion.morph(reduceMotion: a.reduceMotion), value: current)
        .onChange(of: target, initial: true) { old, new in follow(from: old, to: new, store) }
        .task(id: heldNext) { await releaseHold(store) }
        // The store holds a finished scan's or run's screen only while this screen is up to play it (Reduce Motion:
        // never); off screen, a finish switches at once.
        .onAppear { store.holdsFinishedScreens = !a.reduceMotion }
        .onChange(of: a.reduceMotion) { _, reduce in store.holdsFinishedScreens = !reduce }
        .sheet(item: $store.pending, onDismiss: {
            // The sheet has left: now the run starts and the bar morphs 정리 → 중지. The footer's free space now is the
            // done screen's "before".
            store.runConfirmed(diskFreeBefore: model.startupDisk?.usage?.free)
        }) { pending in
            CleanupConfirmSheet(plan: pending.plan, summary: store.summary(of: pending.plan)) {
                store.pending = nil
            } confirm: {
                store.acceptPending()
            }
            .environment(\.glintHaloEnabled, false)   // no aurora behind a sheet
        }
        .onChange(of: store.phase) { _, phase in
            if phase == .done { runFinished(store) }
        }
        // Haptics (Force Touch trackpads): the run ending, and selection changes of more than one item at a time
        // (똑똑하게 고르기, 모두 선택 / 해제, 큰 것부터 N개, a tile or category); nothing on single-item checks.
        .sensoryFeedback(.levelChange, trigger: store.report?.finishedAt) { _, new in new != nil }
        .sensoryFeedback(.alignment, trigger: store.selectedCount) { old, new in
            // Read live: a rescan or a finished run also changes the count, and must stay silent.
            abs(new - old) > 1 && store.phase == .results
        }
        .onChange(of: toolbarKey(current, store), initial: true) { _, _ in publishToolbar(current, store) }
        .onDisappear {
            // A sheet that left together with the screen still runs what the user confirmed in it, every time (its
            // own onDismiss may never come).
            store.runConfirmed(diskFreeBefore: model.startupDisk?.usage?.free)
            // A departing screen finishes its removal transition after the switch: if 정리 is selected again by then,
            // the new screen owns the toolbar slot, the finish hold and any dry run it started, so this late
            // disappearance touches none of them.
            guard model.selectedModule != .cleanup else { return }
            // Another module took the column: a dry run still out (or its sheet) is dropped, so no sheet opens over
            // that module or greets the user when they come back.
            store.abandonPlanning()
            model.setToolbarActions([], for: .cleanup)
            store.holdsFinishedScreens = false
            store.heldPhase = nil
        }
    }

    fileprivate static func openReview(_ store: CleanupStore, _ category: String?) {
        if let category { store.selectedCategoryID = category }
        store.showsReview = true
    }

    // MARK: Screen choreography

    /// A finished scan or run keeps its screen while the ring animates to full (`Motion.progress`), then hands over.
    /// The store marks such a finish (`heldPhase`, set with the phase change itself, so the bar keeps the held screen
    /// too). Only a change of the screen the store would show (this handler running again) cancels a running hold;
    /// other store changes do not touch it. A stopped scan, every other change and Reduce Motion switch at once.
    private func follow(from old: Screen, to new: Screen, _ store: CleanupStore) {
        if store.heldPhase != nil, old != new, shown == old, !a.reduceMotion {
            heldNext = new
        } else {
            heldNext = nil
            if store.heldPhase != nil { store.heldPhase = nil }
            if shown != new {
                previous = shown
                shown = new
            }
            if new != .review { tableSelection = [] }
        }
    }

    private func releaseHold(_ store: CleanupStore) async {
        guard let next = heldNext else { return }
        try? await Task.sleep(for: .seconds(GlintTheme.Motion.progress))
        guard !Task.isCancelled, heldNext == next else { return }
        previous = shown
        shown = next
        heldNext = nil
        store.heldPhase = nil   // the bar morphs as the next screen comes in
    }

    /// Done while this screen is up: tell VoiceOver once. The disk is re-read by the done screen when it appears
    /// (CleanupDoneView), so a run that finished while another module was shown refreshes the footer too.
    private func runFinished(_ store: CleanupStore) {
        let freed = CleanupFormat.bytes(store.report?.freedBytes ?? 0)
        AccessibilityNotification.Announcement(L("정리 완료, \(freed) 삭제 처리", "Cleanup complete. Removed \(freed)")).post()
    }

    private var heroTransition: AnyTransition {
        a.reduceMotion ? .opacity : AnyTransition(.blurReplace)
    }

    /// Results comes back from the review the way it left (from the leading edge); from a scan it resolves in place.
    private var resultsTransition: AnyTransition {
        guard !a.reduceMotion else { return .opacity }
        return .asymmetric(insertion: previous == .review ? .opacity.combined(with: .offset(x: -24)) : AnyTransition(.blurReplace),
                           removal: .opacity)
    }

    /// The review comes in from the trailing edge and leaves the same way.
    private var reviewTransition: AnyTransition {
        a.reduceMotion ? .opacity : .opacity.combined(with: .offset(x: 24))
    }

    // MARK: Toolbar (DESIGN.md §11: 정리 결과 = 다시 스캔, 정리 검토 = Finder에서 보기 · 무시 목록에 추가)

    private func toolbarKey(_ screen: Screen, _ store: CleanupStore) -> String {
        let empty = screen == .results && store.listedGroups.isEmpty
        return "\(screen)|\(empty)|\(tableSelection.count)|\(tableSelection.hashValue)"
    }

    private func publishToolbar(_ screen: Screen, _ store: CleanupStore) {
        let actions: [ModuleToolbarAction]
        switch screen {
        case .results where !store.listedGroups.isEmpty:
            // An empty result offers 다시 스캔 in its own panel; the toolbar does not repeat it.
            actions = [
                ModuleToolbarAction(title: L("다시 스캔", "Rescan"), symbol: "arrow.clockwise", help: L("정리할 항목을 다시 찾아요", "Scan again for items to clean")) {
                    store.startScan()
                },
            ]
        case .review:
            let ids = tableSelection
            actions = [
                // A snapshot row has no file to show: the button waits for a file row.
                ModuleToolbarAction(title: L("Finder에서 보기", "Show in Finder"), symbol: "folder", help: L("표에서 고른 줄을 Finder에서 보기", "Show selected rows in Finder"),
                                    isEnabled: !store.revealableItems(withIDs: ids).isEmpty) {
                    let items = store.items(withIDs: ids)
                    Task { await store.revealInFinder(items) }
                },
                ModuleToolbarAction(title: L("무시 목록에 추가", "Add to Ignore List"), symbol: "eye.slash",
                                    help: L("표에서 고른 줄을 무시 목록에 넣어 다음 스캔부터 빼요", "Ignore selected rows in future scans"), isEnabled: !ids.isEmpty) {
                    let items = store.items(withIDs: ids)
                    tableSelection.subtract(ids)
                    Task { await store.addToIgnoreList(items) }
                },
            ]
        case .idle, .scanning, .results, .cleaning, .done:
            actions = []
        }
        model.setToolbarActions(actions, for: .cleanup)
    }
}

// MARK: - Action bar (DESIGN.md §10.10), drawn by the shell
//   scanning  [약 20초 남음 · 5단계 중 2단계 끝남] [중지 (Esc)]
//   results   [항목 3,408개 · 카테고리 7개] [모두 검토] [정리 10.7 GB (Return)]   (the tiles include / exclude by checking)
//             [정리할 정크 없음 · 방금 스캔함] [완료 (Return)]                     (nothing found)
//   review    [항목 3,408개 · 카테고리 7개] [선택 해제] [정리 10.7 GB]              (no Return: the Table's primaryAction)
//   cleaning  [정리 중 120/3,408 · 시작한 정리는 끝까지 진행해요] [중지 (disabled)]
//   done      [10.3 GB 확보 · 1개 건너뜀 · 1개 일부만 지움] [남은 항목 검토 | 기록 보기] [완료 (Return)]
// 정리 keeps its place with nothing selected (disabled, 0 B) and shows a spinner while the sheet's dry run is made.

extension ShellBarState {
    static func cleanup(_ model: AppModel) -> ShellBarState? {
        let store = model.cleanup
        switch CleanupScreen.barScreen(store) {
        case .idle:
            return nil
        case .scanning:
            return ShellBarState(lead: "", live: { now in
                let stages = L("\(store.scanStages.count)단계 중 \(store.finishedStageCount)단계 끝남", "\(store.finishedStageCount) of \(store.scanStages.count) steps complete")
                // Held for the ring's last 0.35 s after the scan ended: it is complete, not still estimating.
                guard store.phase == .scanning else { return (L("다 찾았어요", "Scan complete"), stages) }
                // 점검's formatter: seconds under 90, minutes beyond ("약 3분 남음"), so both bars read alike.
                return (CheckupCopy.remaining(store.remainingSeconds(now: now)), stages)
            }, secondary: GlintBarAction(title: L("중지", "Stop"), symbol: "stop.fill", shortcut: .cancelAction) {
                // During the hold the scan has already ended: nothing to stop.
                if store.phase == .scanning { store.cancelScan() }
            })
        case .results:
            if store.listedGroups.isEmpty {
                // Nothing to review or clean: the panel offers 다시 스캔, the bar the way out.
                return ShellBarState(lead: L("정리할 정크 없음", "No junk to clean"), tail: CleanupResultsView.scanLine(store),
                                     primary: GlintBarAction(title: L("완료", "Done"), shortcut: .defaultAction) { store.startOver() })
            }
            let picked = store.selectedCount > 0
            // A stopped scan's results never read as a full scan's, here as in the header (§12.1).
            let tail = picked ? L("카테고리 \(store.selectedCategoryCount)개", "\(store.selectedCategoryCount) categories") : L("정리할 그룹을 포함해 주세요", "Include a group to clean")
            return ShellBarState(lead: picked ? L("항목 \(CleanupFormat.count(store.selectedCount))개", "\(CleanupFormat.count(store.selectedCount)) items") : L("고른 항목 없음", "Nothing selected"),
                                 tail: store.scanWasStopped ? L("\(tail) · 스캔 중지함", "\(tail) · Scan stopped") : tail,
                                 secondary: GlintBarAction(title: L("모두 검토", "Review All")) { CleanupScreen.openReview(store, nil) },
                                 primary: cleanupRun(store, shortcut: .defaultAction))
        case .review:
            if store.selectedCount > 0 {
                return ShellBarState(lead: L("항목 \(CleanupFormat.count(store.selectedCount))개", "\(CleanupFormat.count(store.selectedCount)) items"),
                                     tail: L("카테고리 \(store.selectedCategoryCount)개", "\(store.selectedCategoryCount) categories"),
                                     secondary: GlintBarAction(title: L("선택 해제", "Deselect")) { store.selectAll(false) },
                                     primary: cleanupRun(store, shortcut: nil))
            }
            return ShellBarState(lead: L("선택한 항목 없음", "No selection"), tail: L("카테고리를 골라 주세요", "Choose categories"),
                                 secondary: GlintBarAction(title: L("똑똑하게 고르기", "Smart Select"), symbol: "sparkles") { store.applySmartSelection() },
                                 primary: cleanupRun(store, shortcut: nil))
        case .cleaning:
            let progress = store.cleaningProgress
            return ShellBarState(lead: L("정리 중 \(CleanupFormat.count(progress?.completed ?? 0))/\(CleanupFormat.count(progress?.total ?? 0))", "Cleaning \(CleanupFormat.count(progress?.completed ?? 0))/\(CleanupFormat.count(progress?.total ?? 0))"),
                                 tail: L("시작한 정리는 끝까지 진행해요", "Cleanup in progress will finish"),
                                 secondary: GlintBarAction(title: L("중지", "Stop"), symbol: "stop.fill", isEnabled: false))
        case .done:
            let skipped = store.notDisposedResults
            // Something was left undone: review it, on the first skipped item's category. Nothing was: the run's
            // record, which 점검 always offers (§10.10).
            let secondary = skipped.isEmpty
                ? GlintBarAction(title: L("기록 보기", "View History"), symbol: "list.bullet.rectangle") { model.showHistory = true }
                : GlintBarAction(title: L("남은 항목 검토", "Review remaining items")) {
                    store.reviewRemaining(category: skipped.first.flatMap { store.category(of: $0) })
                }
            // The failure rows' words (§12.2): "1개 건너뜀", "1개 일부만 지움", or both.
            return ShellBarState(lead: L("\(CleanupFormat.bytes(store.report?.freedBytes ?? 0)) 삭제 처리", "\(CleanupFormat.bytes(store.report?.freedBytes ?? 0)) removed"),
                                 tail: store.notDisposedSummary ?? L("건너뛴 항목 없음", "Nothing skipped"),
                                 secondary: secondary,
                                 primary: GlintBarAction(title: L("완료", "Done"), shortcut: .defaultAction) { store.startOver() })
        }
    }

    /// 정리 on the results and the review: the selected amount (its digits roll with the selection), a spinner while
    /// the sheet's dry run is made, and disabled with nothing selected (the pill keeps its glass and its place; the bar
    /// still re-keys its morph, since isEnabled and the amount are part of the morph key).
    /// `shortcut`: Return on the results only (§17.8). The review passes nil: there Return belongs to the Table's
    /// primaryAction and the toolbar search field, and a window default button would answer it first, so Return on a
    /// highlighted row or in the search field would start the dry run and open the confirm sheet. The review's 정리
    /// stays a click (or Tab and Space).
    private static func cleanupRun(_ store: CleanupStore, shortcut: KeyboardShortcut?) -> GlintBarAction {
        GlintBarAction(title: L("정리", "Cleanup"), amount: CleanupFormat.bytes(store.selectedBytes), symbol: "bubbles.and.sparkles",
                       shortcut: shortcut, isEnabled: store.selectedCount > 0, isBusy: store.isPlanning) {
            store.requestSelectionPlan()
        }
    }
}

/// A confirmed-to-be plan waiting in the sheet (`merging`: a retry from the done screen).
struct CleanupPendingPlan: Identifiable {
    let id = UUID()
    let plan: DisposalPlan
    let merging: Bool
}

/// One way to print sizes, counts and dates on every Cleanup screen (DESIGN.md §12).
enum CleanupFormat {
    static func bytes(_ value: ByteCount) -> String { ByteCountText.text(value) }

    /// A disk quantity spelt exactly as the sidebar footer spells it (it is handed decimal GB): the done screen's
    /// "여유 공간 A → B" and its disk panel read the same digits as the footer beside them (§12.2).
    static func disk(_ value: ByteCount) -> String { ByteCountText.gigabytes(Double(value) / 1_000_000_000) }

    static func count(_ value: Int) -> String { value.formatted(.number.locale(GlintLanguage.locale)) }

    /// "2026. 10. 21."
    static func date(_ date: Date?) -> String {
        guard let date else { return "–" }
        return date.formatted(.dateTime.year().month(.defaultDigits).day().locale(GlintLanguage.locale))
    }

    /// "10. 21.": a date in the size column's width (a snapshot row shows its date there instead of a size).
    static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.month(.defaultDigits).day().locale(GlintLanguage.locale))
    }

    /// "10. 21. 오전 9:30", as 성능 names a snapshot (one wording for one snapshot on every screen).
    static func dateTime(_ date: Date) -> String { PerformanceCopy.shortDateTime(date) }

    /// "3일 전"
    static func relative(_ date: Date, now: Date = Date()) -> String {
        date.formatted(.relative(presentation: .named).locale(GlintLanguage.locale))
    }

    /// "/Users/jaewoo/Library/…" → "~/Library/…" for the sample and the live home alike.
    static func path(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        if let range = path.range(of: #"^/Users/[^/]+"#, options: .regularExpression) {
            return "~" + path[range.upperBound...]
        }
        return path
    }
}
