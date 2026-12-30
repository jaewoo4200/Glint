// GlintFeatures · PerformanceScreen: the 성능 module's root view. Routes the store's phase to its screen (one ZStack,
// each screen crossfading in and out on the phase), presents the confirmation sheet every run goes through
// (plan() → sheet → run(plan), never a run without the sheet), publishes the module's toolbar actions (results only)
// and announces the phase changes to VoiceOver with a trackpad tick. The shell draws the module's action bar from
// `ShellBarState.performance(_:)` below; its pills carry the keyboard shortcuts themselves.
import GlintCore
import SwiftUI

struct PerformanceScreen: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a
    /// Raised only when a scan the user is watching hands over to the review (the phase change below fires only
    /// while this screen is on screen), spent by the login-items Table. Screen state on purpose: ShellView re-creates
    /// the screen on every module switch, so arriving on 성능 from the sidebar never raises it.
    @State private var focusReview = false

    private func page(_ store: PerformanceStore) -> some View {
        ZStack(alignment: .topLeading) {
            switch store.phase {
            case .idle: PerformanceIdleView().transition(.opacity)
            case .scanning: PerformanceScanningView().transition(.opacity)
            case .results: PerformanceResultsView(focusReview: $focusReview).transition(.opacity)
            case .running: PerformanceRunningView().transition(.opacity)
            case .done: PerformanceDoneView().transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Scoped to the phase: only the screens' insertion and removal animate, never the store's other changes.
        .animation(PerformanceMotion.phase(a.reduceMotion), value: store.phase)
    }

    private var presentedPage: some View {
        @Bindable var store = model.performance
        return page(store)
        .sheet(item: $store.pending) { plan in
            PerformanceConfirmSheet(plan: plan, cancel: { store.pending = nil }, confirm: { store.confirm($0) })
        }
    }

    private func observedPage(_ store: PerformanceStore) -> some View {
        presentedPage
        .sensoryFeedback(.levelChange, trigger: store.phase) { _, new in
            new == PerformanceStore.Phase.results || new == PerformanceStore.Phase.done
        }
        .onChange(of: store.phase) { old, new in
            focusReview = old == .scanning && new == .results
            announce(new, store)
        }
        // The closed ring holds for a beat before the next screen (DESIGN.md §7); Reduce Motion: the final state at once.
        .onChange(of: a.reduceMotion, initial: true) { _, reduce in
            store.finishHold = reduce ? .zero : .milliseconds(450)
        }
    }

    var body: some View {
        let store = model.performance
        observedPage(store)
        .onChange(of: toolbarKey(store), initial: true) { _, _ in publishToolbar(store) }
        // 기록 opened while 적용 / 다시 시도 is still planning: that plan would land as a second sheet over 기록, so it
        // is dropped (the pill stops its spinner; pressing it again plans afresh).
        .onChange(of: model.showHistory) { _, showing in
            if showing, store.isPlanning { store.abandonPlanning() }
        }
        .onDisappear {
            // A departing screen finishes its removal transition after the switch: if 성능 is selected again by then,
            // the new screen owns the toolbar slot and any dry run or sheet it started, so this one leaves them be.
            guard model.showAutomation || model.selectedModule != .performance else { return }
            model.setToolbarActions([], for: .performance)
            // Leaving while 적용 is busy (or with a plan not yet shown): no sheet opens over the next module or greets
            // the user when they come back.
            store.abandonPlanning()
        }
        #if DEBUG
        .task {
            // Fake data only: `-GlintPerformanceCapture <step>` for captures without Accessibility. The hook stops as
            // soon as this task is cancelled (the screen went away).
            await runCaptureIfRequested(store)
        }
        #endif
    }

    #if DEBUG
    private func runCaptureIfRequested(_ store: PerformanceStore) async {
        guard model.mode == .fake, let step = PerformanceCaptureHook.step() else { return }
        PerformanceCaptureHook.applyAppearance()
        let present: (PerformanceStore.Plan) -> Void = { store.pending = $0 }
        let confirm: (PerformanceStore.Plan) -> Void = { store.confirm($0) }
        await PerformanceCaptureHook.run(step, store: store, present: present, confirm: confirm)
    }
    #endif

    /// The whole screen swaps on a phase change, so VoiceOver hears what the new one says.
    private func announce(_ phase: PerformanceStore.Phase, _ store: PerformanceStore) {
        let text: String
        switch phase {
        case .results:
            text = PerformanceCopy.resultsAnnouncement(store)
        case .done:
            let r = store.report
            text = L("적용이 끝났어요. \(PerformanceCopy.count(r?.doneCount ?? 0))개 처리", "Finished. \(PerformanceCopy.count(r?.doneCount ?? 0)) processed")
                + ((r?.notDoneCount ?? 0) > 0 ? L(", \(PerformanceCopy.count(r?.notDoneCount ?? 0))개 건너뜀.", ", \(PerformanceCopy.count(r?.notDoneCount ?? 0)) skipped.") : ".")
        default:
            return
        }
        AccessibilityNotification.Announcement(text).post()
    }

    // MARK: Toolbar

    private func toolbarKey(_ store: PerformanceStore) -> String {
        "\(store.phase)|\(store.highlightedItemID ?? "")"
    }

    /// Results: scan again, open System Settings' login items, reveal the highlighted row; nothing elsewhere. Written
    /// to the module's own slot, so a screen that is leaving can never show or wipe the next module's actions.
    private func publishToolbar(_ store: PerformanceStore) {
        guard store.phase == .results else {
            model.setToolbarActions([], for: .performance)
            return
        }
        let revealable = store.highlightedItem.map { $0.plistURL != nil || $0.ownerAppURL != nil } ?? false
        model.setToolbarActions([
            ModuleToolbarAction(title: L("다시 스캔", "Rescan"), symbol: "arrow.clockwise", help: L("유지관리 작업과 로그인 항목, 무거운 프로세스를 다시 살펴봐요", "Recheck maintenance, login items and demanding processes")) {
                store.startScan()
            },
            ModuleToolbarAction(title: PerformanceCopy.openSettings, symbol: PerformanceCopy.settingsSymbol,
                                help: L("\(PerformanceCopy.settingsPath)을 열어요", "Open \(PerformanceCopy.settingsPath)")) {
                Task { _ = await store.openLoginItemsSettings() }
            },
            ModuleToolbarAction(title: L("Finder에서 보기", "Show in Finder"), symbol: "folder", isEnabled: revealable) {
                if let item = store.highlightedItem { Task { await store.revealInFinder(item) } }
            },
        ], for: .performance)
    }
}

// MARK: - Action bar (DESIGN.md §10.10), drawn by the shell

extension ShellBarState {
    /// The bar's pills carry the module's shortcuts (the pill is the visible, focusable control that answers the key):
    /// 중지 = Esc while scanning, 적용 = ⌘↩ on the review, 완료 = ↩ on the done screen.
    static func performance(_ model: AppModel) -> ShellBarState? {
        let store = model.performance
        switch store.phase {
        case .idle:
            return nil
        case .scanning:
            // Lead: the time the scan has taken (the ring's centre and its VoiceOver value carry the stage count);
            // tail: the stage being looked at (the screen body already says nothing changes). Ticks with the bar.
            return ShellBarState(lead: "", live: { now in
                (PerformanceCopy.barScanLead(store, now: now), PerformanceCopy.barScanTail(store))
            }, secondary: GlintBarAction(title: L("중지", "Stop"), symbol: "stop.fill", shortcut: .cancelAction) { store.cancelScan() })
        case .results:
            let count = store.selectedCount
            // The lead is the whole selection (what "적용" runs); the tail splits it by kind.
            let tail = count == 0 ? L("직접 골라 주세요", "Choose manually") : PerformanceCopy.selectionBreakdown(store)
            // Nothing chosen: both pills stand down (clearing an empty selection does nothing either). While the dry
            // run is in flight 적용 shows its spinner and ignores presses; the sheet then takes over.
            return ShellBarState(lead: L("\(PerformanceCopy.count(count))개 선택", "\(PerformanceCopy.count(count)) selected"), tail: tail,
                                 secondary: GlintBarAction(title: L("선택 해제", "Deselect"), isEnabled: count > 0) { store.clearSelection() },
                                 primary: GlintBarAction(title: L("적용", "Apply"), amount: L("\(PerformanceCopy.count(count))개", "\(PerformanceCopy.count(count))"), symbol: "checkmark",
                                                         shortcut: KeyboardShortcut(.return, modifiers: .command),
                                                         isEnabled: count > 0, isBusy: store.isPlanning) {
                                     store.requestPlan()
                                 })
        case .running:
            return ShellBarState(lead: L("\(PerformanceCopy.count(store.runTotal))개 중 \(PerformanceCopy.count(store.runCompleted))개 처리", "\(PerformanceCopy.count(store.runCompleted)) of \(PerformanceCopy.count(store.runTotal)) processed"),
                                 tail: PerformanceCopy.barRunTail(store))
        case .done:
            let done = store.report?.doneCount ?? 0
            let notDone = store.report?.notDoneCount ?? 0
            // "다시 스캔": the review comes back over a fresh scan (jobs and plists changed). 완료 returns at once; the
            // done screen's disk refresh runs in a task of its own, so leaving early never cancels it. While any sheet
            // is up on the window (a retry's confirm, or 기록: AppModel.isShowingSheet, the switch the module commands
            // use), 완료 stands down: a Return the sheet leaves unhandled (a destructive confirm is never the default
            // button; 기록 answers only Esc) must never reach 완료 behind it and leave the screen. Whether AppKit hands
            // such a Return to the parent window at all has not been checked in the running app; the guard holds either
            // way.
            return ShellBarState(lead: L("\(PerformanceCopy.count(done))개 처리", "\(PerformanceCopy.count(done)) processed"),
                                 tail: notDone > 0 ? L("\(PerformanceCopy.count(notDone))개 건너뜀", "\(PerformanceCopy.count(notDone)) skipped") : L("모두 끝났어요", "All done"),
                                 secondary: GlintBarAction(title: L("다시 스캔", "Rescan"), symbol: "arrow.clockwise") { store.backToResults() },
                                 primary: GlintBarAction(title: L("완료", "Done"), shortcut: .defaultAction, isEnabled: !model.isShowingSheet) {
                                     store.startOver()
                                 })
        }
    }
}
