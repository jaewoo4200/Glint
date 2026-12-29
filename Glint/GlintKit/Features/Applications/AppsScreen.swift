// GlintFeatures · AppsScreen: the 앱 module's root view. Routes the store's phase to its screen, presents the
// confirmation sheet that every removal goes through, and publishes the module's toolbar actions (its own slot,
// `model.setToolbarActions(_:for: .applications)`). The shell draws the module's action bar from `ShellBarState.apps(_:)`
// below, keyboard shortcuts included (the pills answer them).
import GlintCore
import SwiftUI

public struct AppsScreen: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a

    public init() {}

    public var body: some View {
        @Bindable var store = model.applications
        // One ZStack, so the outgoing and the incoming screen overlap while they crossfade; the phase animation is
        // scoped to it (the sheet, the toolbar publishing and the capture task sit outside).
        ZStack(alignment: .topLeading) {
            switch store.phase {
            case .idle: AppsIdleView().transition(.opacity)
            case .scanning: AppsScanningView().transition(.opacity)
            case .browsing: AppsBrowseView(onAppAction: store.requestPlan(for:mode:)).transition(.opacity)
            case .removing: AppsRemovingView().transition(.opacity)
            case .done: AppsDoneView(onRetry: store.requestRetry(for:)).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(GlintTheme.Motion.morph(reduceMotion: a.reduceMotion), value: store.phase)
        // A run that lands on the done screen (Force Touch trackpads only; no cost at idle).
        .sensoryFeedback(.levelChange, trigger: store.phase) { _, phase in phase == .done }
        .sheet(item: $store.pending) { item in
            // A sheet has no aurora behind it: none of its surfaces draws a halo.
            AppsConfirmSheet(pending: item, cancel: { store.pending = nil }, confirm: { store.confirm(item) })
                .environment(\.glintHaloEnabled, false)
        }
        .onChange(of: toolbarKey(store), initial: true) { _, _ in publishToolbar(store) }
        .onDisappear {
            model.setToolbarActions([], for: .applications)
            // Another module took the column: a dry run still out (or a plan not yet shown) is dropped, so no sheet
            // opens over that module or greets the user when they come back.
            store.abandonPlanning()
        }
        #if DEBUG
        .task {
            // Fake data only: `-GlintAppsCapture <step>` for captures without Accessibility (AppsCaptureHook.swift).
            guard model.mode == .fake, let step = AppsCaptureHook.step() else { return }
            await AppsCaptureHook.run(step, store: store, present: { store.pending = $0 }, confirm: { store.confirm($0) })
        }
        #endif
    }

    // MARK: Toolbar

    private func toolbarKey(_ store: ApplicationsStore) -> String {
        "\(store.phase)|\(store.highlightedAppID ?? "")|\(store.highlightedLeftoverID ?? "")|\(store.selectionKind)"
            + "|\(store.selectedInstallerRowIDs.sorted().joined(separator: ","))|\(store.checkedInstallers.count)"
    }

    /// Browsing: reveal the highlighted app (or leftover group, or the installers table's selected rows, else its
    /// checked files) and scan again; nothing on the other screens.
    private func publishToolbar(_ store: ApplicationsStore) {
        guard store.phase == .browsing else {
            model.setToolbarActions([], for: .applications)
            return
        }
        let urls: [URL] = if let app = store.highlightedApp, store.selectionKind == .apps {
            [app.url]
        } else if let group = store.highlightedLeftover, store.selectionKind == .leftovers {
            group.resources.map(\.url)
        } else if store.selectionKind == .installers {
            store.installerURLsToReveal
        } else {
            []
        }
        model.setToolbarActions([
            ModuleToolbarAction(title: L("Finder에서 보기", "Show in Finder"), symbol: "folder", isEnabled: !urls.isEmpty) {
                Task { await store.revealInFinder(urls) }
            },
            ModuleToolbarAction(title: L("다시 스캔", "Rescan"), symbol: "arrow.clockwise", help: L("앱 목록과 잔여 파일을 다시 찾아요", "Rescan apps and leftovers")) {
                store.scan()
            },
        ], for: .applications)
    }
}

// MARK: - Action bar (DESIGN.md §10.10), drawn by the shell

extension ShellBarState {
    /// Esc stops the scan (§9), ⌘⌫ asks to move the selection to the Trash (always into the sheet; not while the search
    /// field is editing), Return closes the done screen. The pills answer their own shortcuts, so a disabled or busy
    /// pill ignores its key too.
    static func apps(_ model: AppModel) -> ShellBarState? {
        let store = model.applications
        switch store.phase {
        case .idle:
            return nil
        case .scanning:
            // This scan's apps only (a rescan starts at 0, as the ring's centre and the stage rows do), counted as
            // browse's 전체 counts them (system apps only under 출처별), so the next screen says the same number.
            return ShellBarState(lead: L("앱 \(AppsCopy.count(store.countedAppsThisScan.count))개", "\(AppsCopy.count(store.countedAppsThisScan.count)) apps"),
                                 tail: L("\(AppsScanStage.all.count)단계 중 \(AppsScanStage.doneCount(store))단계 끝남", "\(AppsScanStage.doneCount(store)) of \(AppsScanStage.all.count) steps complete"),
                                 secondary: GlintBarAction(title: L("중지", "Stop"), symbol: "stop.fill", shortcut: .cancelAction) {
                                     store.cancelScan()
                                 })
        case .browsing:
            // Nothing selected: both pills stay in the bar, disabled, and the primary keeps its amount at "0 B" (the
            // tail says "직접 골라 주세요"), so the first checkbox only changes the number, never the bar's shape, as
            // 잡동사니 ("0 B"), 공간 지도 and 성능 ("0개") show their zero. A dry run that takes a moment spins on the
            // primary.
            let count = store.barCount
            let amount = AppsCopy.bytes(store.barBytes)
            let apps = store.selectionKind == .apps
            let leftovers = store.selectionKind == .leftovers
            // ⌘⌫ (§17.8), except while the search field is editing: there it deletes to the start of the line.
            let trash: KeyboardShortcut? = store.isEditingSearch ? nil : KeyboardShortcut(.delete, modifiers: .command)
            let primary = apps
                ? GlintBarAction(title: L("삭제", "Remove"), amount: amount, symbol: "trash", shortcut: trash, isEnabled: count > 0,
                                 isBusy: store.showsPlanning) { store.requestUninstall() }
                : GlintBarAction(title: L("휴지통으로 옮기기", "Move to Trash"), amount: amount, symbol: "trash", shortcut: trash,
                                 isEnabled: count > 0, isBusy: store.showsPlanning) {
                    leftovers ? store.requestLeftovers() : store.requestInstallers()
                }
            return ShellBarState(lead: apps ? L("앱 \(AppsCopy.count(count))개 선택", "\(AppsCopy.count(count)) apps selected") : L("항목 \(AppsCopy.count(count))개 선택", "\(AppsCopy.count(count)) items selected"),
                                 tail: count > 0 ? amount : L("직접 골라 주세요", "Choose manually"),
                                 secondary: GlintBarAction(title: L("선택 해제", "Deselect"), isEnabled: count > 0) { store.clearSelection() },
                                 primary: primary)
        case .removing:
            // The counter leads (the summary's numeral lead), the stage follows. No pill: a run cannot stop half way
            // (every item is logged, then moved), as in 잡동사니, 공간 지도 and 성능. The total is what the sheet
            // promised (administrator-owned items included: they go to the Trash too), so it ends where the sheet said.
            let counts = store.removingItemCounts
            return ShellBarState(lead: L("항목 \(AppsCopy.count(counts.total))개 중 \(AppsCopy.count(counts.completed))개 옮김", "Moved \(AppsCopy.count(counts.completed)) of \(AppsCopy.count(counts.total)) items"),
                                 tail: AppsCopy.stageSentence(store.stage))
        case .done:
            let skipped = store.doneSkipped.count + store.failedItems.count
            // Where the items went, from the results: an item deleted for good is never "in the Trash".
            return ShellBarState(lead: AppsDoneCopy.barLead(store.doneBytes, moved: store.doneItemCount,
                                                            removed: store.doneRemovedCount),
                                 tail: skipped > 0 ? L("\(AppsCopy.count(skipped))개 건너뜀", "\(AppsCopy.count(skipped)) skipped")
                                     : AppsDoneCopy.barTail(moved: store.doneItemCount, removed: store.doneRemovedCount),
                                 secondary: GlintBarAction(title: L("목록으로", "Back to List")) { store.backToBrowsing() },
                                 // Back to idle at once: a 목록으로 pressed while a disk read was out would otherwise
                                 // land on the list and then jump to idle. The done view already schedules its own
                                 // re-read (after the completion sequence); this one only freshens the idle screen.
                                 primary: GlintBarAction(title: L("완료", "Done"), shortcut: .defaultAction) {
                                     store.startOver()
                                     Task { await model.refreshDisk() }
                                 })
        }
    }
}

/// A plan waiting for the confirmation sheet.
struct AppsPendingPlan: Identifiable {
    enum Kind {
        case uninstall(UninstallPlan, forceQuit: Bool)
        case installers(DisposalPlan)
    }
    let kind: Kind
    var id: UUID {
        switch kind {
        case .uninstall(let plan, _): plan.runID
        case .installers(let plan): plan.runID
        }
    }
}
