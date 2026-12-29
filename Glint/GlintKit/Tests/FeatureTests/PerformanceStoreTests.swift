import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import SwiftUI
import Testing

/// PerformanceStore over the fake world: the two-stage scan, selection and default actions, plan = selection, the run
/// and its report, the rescan behind "다시 스캔", failure states and their retry, and the Frost v2 state the screens
/// animate (the indeterminate scan arcs, the closed-ring hold, the run groups and their active arc, the dry-run guard,
/// the before → after counts), the bar the shell draws (shortcuts, enabled and busy pills) and the reveal tokens.
@Suite struct PerformanceStoreTests {
    private func scanned(_ world: FakeWorld = FakeWorld()) async -> PerformanceStore {
        let store = PerformanceStore(services: .fake(timing: .instant, world: world))
        store.startScan()
        await store.awaitTask()
        return store
    }

    private func item(_ store: PerformanceStore, _ label: String) throws -> LoginItem {
        try #require(store.items.first { $0.label == label }, "no item \(label)")
    }

    @Test func scanFillsStagesTasksAndSections() async throws {
        let store = await scanned()
        #expect(store.phase == .results && store.scannedAt != nil && store.scanDuration != nil)
        #expect(store.finishedStageCount == 3 && store.scanFraction == 1)
        #expect(store.stageStates[.maintenance] == .done(count: 3) && store.stageStates[.loginItems] == .done(count: store.items.count))
        #expect(store.stageStates[.processes] == .done(count: store.processes.count))
        #expect(store.tasks.map(\.id) == MaintenanceTaskID.allCases)
        #expect(store.purgeable?.purgeable ?? 0 > 0)
        #expect(store.snapshots.count == 2 && store.snapshotsTask?.isRunnable == true)
        #expect(store.sections.map(\.id) == [.userLaunchAgent, .appService, .classicLoginItem, .localLaunchDaemon])
        #expect(store.selectedCount == 0 && store.checkedItemCount == 0)
        #expect(store.actionableItemCount == 4)      // keystone, three classic items (Spotify's agent is ignored)
        #expect(store.protectedItemCount == 1 && store.systemSettingsItemCount == 7 && store.systemScopeItemCount == 1)
        #expect(store.brokenItems.map(\.label) == ["com.sample.vpn.agent"])
        // The broken agent is VPN-protected, so it can never be removed: it is not work to do and never counts.
        #expect(store.removableBrokenItems.isEmpty && store.remainingBrokenItems.isEmpty)
        #expect(store.attentionCount == 2)           // the two snapshots
        let model = AppModel(services: .fake(timing: .instant), mode: .fake)
        #expect(model.badge(for: .performance) == nil)
        model.performance.startScan()
        await model.performance.awaitTask()
        #expect(model.badge(for: .performance) == "2개")
        #expect(model.isScanning == false)
    }

    @Test func selectionDefaultsActionsAndSearch() async throws {
        let store = await scanned()
        let keystone = try item(store, "com.google.keystone.agent")
        let vpn = try item(store, "com.sample.vpn.agent")
        let figma = try item(store, "Figma")
        #expect(store.canSelect(keystone) && !store.canSelect(vpn) && store.canSelect(figma))
        store.toggle(keystone)
        #expect(store.isChecked(keystone) && store.action(for: keystone) == .disable)
        store.setAction(keystone, .remove)
        #expect(store.action(for: keystone) == .remove)
        store.setAction(keystone, .enable)                      // not allowed for a loaded job
        #expect(store.action(for: keystone) == .remove)
        store.toggle(vpn)
        #expect(!store.isChecked(vpn))
        store.toggle(figma)
        #expect(store.action(for: figma) == .remove && store.checkedItemCount == 2)
        #expect(store.count(.remove) == 2 && store.count(.disable) == 0)
        let snapshot = try #require(store.snapshots.first)
        store.toggle(snapshot)
        #expect(store.isSelected(snapshot) && store.selectedSnapshotCount == 1 && store.selectedCount == 3)
        store.selectAllSnapshots(true)
        #expect(store.selectedSnapshotCount == 2)
        store.setChecked(keystone, false)
        #expect(!store.isChecked(keystone) && store.checkedItemCount == 1)
        #expect(store.sections.first { $0.id == .classicLoginItem }?.checkedCount == 1)
        store.clearSelection()
        #expect(store.selectedCount == 0)

        store.searchText = "spot"
        #expect(store.isSearching && store.visibleItems(of: .userLaunchAgent).map(\.label) == ["com.spotify.webhelper"])
        #expect(store.sections.first { $0.id == .userLaunchAgent }?.items.count == 1)
        store.searchText = ""
        #expect(store.visibleItems(of: .userLaunchAgent).count == 3)

        store.selectBrokenItems()                               // the broken agent is VPN-protected: nothing to check
        #expect(store.checkedItemCount == 0)
        store.highlight(keystone)
        #expect(store.highlightedItem?.id == keystone.id && store.item(id: keystone.id) == keystone)
    }

    @Test func planThenRunReportsAndRescans() async throws {
        let world = FakeWorld()
        let store = await scanned(world)
        let keystone = try item(store, "com.google.keystone.agent")
        let figma = try item(store, "Figma")
        let vpn = try item(store, "com.sample.vpn.agent")
        store.toggle(keystone)
        store.toggle(figma)
        store.toggle(store.snapshots[1])
        var plan = await store.plan()
        #expect(plan.snapshotCount == 1 && plan.disableCount == 1 && plan.unregisterCount == 1 && plan.trashCount == 0)
        #expect(plan.stepCount == 3 && !plan.isEmpty && plan.refusedCount == 0)
        #expect(plan.id == plan.loginItems?.runID)

        // A refused row (deny list) reaches the sheet as such, never as a step.
        _ = vpn
        store.setAction(keystone, .remove)
        plan = await store.plan()
        #expect(plan.trashCount == 1 && plan.disableCount == 0)

        store.run(plan)
        #expect(store.phase == .running && store.runTotal == 3)
        await store.awaitTask()
        #expect(store.phase == .done && store.runCompleted == 3 && store.runFraction == 1)
        let report = try #require(store.report)
        #expect(report.doneCount == 3 && report.notDoneCount == 0)
        #expect(report.snapshotCount == 1 && report.trashedCount == 1 && report.unregisteredCount == 1 && report.restoredCount == 0)
        #expect(world.isRemoved(world.sample.path("~/Library/LaunchAgents/com.google.keystone.agent.plist")))
        #expect(world.classicLoginItems.count == 2)
        #expect(store.attentionCount == 1)           // the deleted snapshot leaves the badge before the rescan
        #expect(store.remainingSnapshots.count == 1)
        #expect(store.deletionLogURL.lastPathComponent.hasPrefix("deletions-"))

        store.backToResults()
        await store.awaitTask()
        #expect(store.phase == .results && store.selectedCount == 0 && store.report == nil)
        #expect(store.items.allSatisfy { $0.label != "com.google.keystone.agent" })
        #expect(store.snapshots.count == 1 && store.items(of: .classicLoginItem).count == 2)
    }

    @Test func failuresShowInTheReport() async throws {
        let world = FakeWorld()
        let store = await scanned(world)
        store.toggle(try item(store, "com.google.keystone.agent"))
        store.toggle(store.snapshots[0])
        let plan = await store.plan()
        world.setFailures(.toolFails)
        store.run(plan)
        await store.awaitTask()
        let report = try #require(store.report)
        #expect(report.doneCount == 0 && report.notDoneCount == 2)
        #expect(report.failedItems.count == 1 && report.failedSteps.count == 1)
    }

    @Test func emptyPlanDoesNotRunAndCancelFallsBack() async throws {
        let store = await scanned()
        let empty = await store.plan()
        #expect(empty.isEmpty)
        store.run(empty)
        #expect(store.phase == .results)

        let paced = PerformanceStore(services: .fake(timing: .paced(.milliseconds(200))))
        paced.startScan()
        #expect(paced.phase == .scanning && paced.stageStates[.maintenance] == .active)
        paced.cancelScan()
        #expect(paced.phase == .idle)
        paced.startOver()
        #expect(paced.phase == .idle && paced.items.isEmpty)
    }

    // MARK: Frost v2 state

    /// Waits (up to about a second) until `condition` holds; the store's tasks run on the main actor.
    private func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return condition()
    }

    @Test func startedStageFillsNothingAndIsTheActiveArc() async throws {
        let paced = PerformanceStore(services: .fake(timing: .paced(.milliseconds(200))))
        paced.startScan()
        // No made-up sliver: a stage that is still looking fills nothing; the ring loops its comet over the active arc.
        #expect(paced.activeStage == .maintenance)
        #expect(paced.progress(of: .maintenance) == 0 && paced.progress(of: .loginItems) == 0 && paced.scanFraction == 0)
        let second = await eventually { paced.stageStates[.loginItems] == .active }
        #expect(second && paced.activeStage == .loginItems)
        #expect(paced.progress(of: .maintenance) == 1 && paced.progress(of: .loginItems) == 0 && abs(paced.scanFraction - 1.0 / 3) < 1e-9)
        paced.cancelScan()
        #expect(paced.phase == .results && paced.activeStage == nil)
        paced.startScan()
        paced.cancelScan()
        #expect(paced.phase == .idle && paced.activeStage == nil)
    }

    @Test func finishedScanHoldsItsClosedRingAndStopLandsOnResults() async throws {
        let store = PerformanceStore(services: .fake(timing: .instant))
        store.finishHold = .seconds(5)
        store.startScan()
        let closed = await eventually { store.stageStates[.loginItems] == .done(count: store.items.count) && store.scannedAt != nil }
        #expect(closed)
        // The closed ring and "다 찾았어요" are on screen: still scanning, every arc full.
        #expect(store.phase == .scanning && store.scanFraction == 1 && store.finishedStageCount == 3)
        #expect(store.activeStage == nil && store.scanDuration != nil)
        #expect(store.lastSummary?.itemCount == store.items.count && store.lastSummary?.snapshotCount == 2)
        #expect(store.lastSummary?.appliedCount == nil)
        // 중지 in the hold lands on the same results, not on a half-finished state.
        store.cancelScan()
        #expect(store.phase == .results && store.stageStates[.loginItems] == .done(count: store.items.count))
        await store.awaitTask()
        #expect(store.phase == .results)
    }

    @Test func runGroupsFollowThePlan() async throws {
        let store = await scanned()
        store.toggle(try item(store, "com.google.keystone.agent"))
        store.toggle(try item(store, "Figma"))
        store.toggle(store.snapshots[0])
        let plan = await store.plan()
        store.run(plan)
        #expect(store.runGroups == [.snapshots, .loginItems])
        #expect(store.runGroupTotals[.snapshots] == 1 && store.runGroupTotals[.loginItems] == 2)
        #expect(store.runState(of: .snapshots) == .waiting && store.runProgress(of: .snapshots) == 0)
        #expect(store.runActiveIndex == nil)
        await store.awaitTask()
        #expect(store.phase == .done && store.runActiveGroup == nil && store.runActiveIndex == nil)
        #expect(store.runState(of: .snapshots) == .done(count: 1) && store.runState(of: .loginItems) == .done(count: 2))
        #expect(store.runProgress(of: .snapshots) == 1 && store.runProgress(of: .loginItems) == 1)
        #expect(store.runCompleted == store.runTotal && store.lastSummary?.appliedCount == 3)

        // A plan of login items only has one arc.
        store.startOver()
        #expect(store.phase == .idle && store.runGroups.isEmpty && store.lastSummary != nil)
        store.startScan()
        await store.awaitTask()
        // Figma was unregistered by the first run; any classic item left will do.
        store.toggle(try #require(store.items(of: .classicLoginItem).first { store.canSelect($0) }))
        store.run(await store.plan())
        #expect(store.runGroups == [.loginItems])
        await store.awaitTask()
    }

    @Test func switchedOnCountsBeforeAndAfter() async throws {
        let store = await scanned()
        let keystone = try item(store, "com.google.keystone.agent")
        let figma = try item(store, "Figma")
        let before = store.switchedOnCount
        #expect(before > 0 && store.switchedOnAfterRun == nil)
        store.toggle(keystone)
        store.setAction(keystone, .remove)
        store.toggle(figma)
        store.run(await store.plan())
        await store.awaitTask()
        let switchedOn: Set<LoginItemState> = [.running, .loaded]
        let on = [keystone, figma].filter { switchedOn.contains($0.state) }.count
        #expect(store.switchedOnAfterRun == before - on)
    }

    @Test func requestPlanIgnoresTapsWhileTheDryRunIsInFlight() async throws {
        let store = await scanned()
        store.requestPlan()
        #expect(!store.isPlanning && store.pending == nil)       // nothing selected: nothing to plan
        store.toggle(try item(store, "Figma"))
        store.requestPlan()
        #expect(store.isPlanning)
        store.requestPlan()                                      // a second tap starts nothing
        let landed = await eventually { store.pending != nil }
        #expect(landed && !store.isPlanning && store.pending?.unregisterCount == 1)
        store.requestPlan()                                      // the sheet is up
        #expect(!store.isPlanning)
        let plan = try #require(store.pending)
        store.confirm(plan)
        #expect(store.pending == nil && store.phase == .running)
        await store.awaitTask()
        #expect(store.phase == .done)
    }

    @Test func retryRunsTheFailedRowsAgainAndMergesTheReport() async throws {
        let world = FakeWorld()
        let store = await scanned(world)
        store.toggle(try item(store, "com.google.keystone.agent"))
        store.toggle(store.snapshots[0])
        let plan = await store.plan()
        world.setFailures(.toolFails)
        store.run(plan)
        await store.awaitTask()
        let failed = try #require(store.report)
        #expect(failed.notDoneCount == 2 && failed.doneCount == 0)

        world.setFailures([])
        // One row: only that row is planned again.
        let one = await store.retryPlan(failed, only: failed.failedSteps[0].step.id)
        #expect(one.isRetry && one.snapshotCount == 1 && one.stepCount == 1)
        // "모두 다시 시도": into the sheet, then the run replaces the failed rows in place.
        store.requestRetry()
        let landed = await eventually { store.pending != nil }
        #expect(landed)
        let retry = try #require(store.pending)
        #expect(retry.isRetry && retry.stepCount == 2)
        store.confirm(retry)
        await store.awaitTask()
        let merged = try #require(store.report)
        #expect(store.phase == .done && merged.doneCount == 2 && merged.notDoneCount == 0)
        #expect(merged.items.count == 1 && merged.maintenance.count == 1)
        #expect(merged.duration >= failed.duration)
        #expect(store.remainingSnapshots.count == 1 && store.attentionCount == 1)
    }

    // MARK: Review round

    @Test func retryKeepsTheFirstReportWhileItRuns() async throws {
        let world = FakeWorld()
        let store = await scanned(world)
        store.toggle(try item(store, "com.google.keystone.agent"))
        store.toggle(store.snapshots[0])
        store.toggle(store.snapshots[1])
        let first = await store.plan()
        world.setFailures(.toolFails)
        store.run(first)
        await store.awaitTask()
        let failed = try #require(store.report)
        let attention = store.attentionCount
        let remaining = store.remainingSnapshots
        world.setFailures([])
        store.run(await store.retryPlan(failed))
        // In flight: the sidebar badge and the remaining lists still count from the first run's report.
        #expect(store.phase == .running && store.report == failed)
        #expect(store.attentionCount == attention && store.remainingSnapshots == remaining)
        await store.awaitTask()
        let merged = try #require(store.report)
        #expect(merged.notDoneCount == 0 && merged.doneCount == failed.maintenance.count + failed.items.count)
        #expect(store.remainingSnapshots.isEmpty && store.attentionCount == 0)
    }

    @Test func brokenItemsButtonOffersOnlyWhatIsLeftToPick() async throws {
        var sample = SampleData.standard
        sample.launchdPlists = sample.launchdPlists.map { job in
            var job = job
            if job.label == "com.google.keystone.agent" { job.programExists = false }
            return job
        }
        let store = await scanned(FakeWorld(sample: sample))
        let keystone = try item(store, "com.google.keystone.agent")
        #expect(store.removableBrokenItems.map(\.id) == [keystone.id])
        #expect(store.unpickedBrokenItems.map(\.id) == [keystone.id])
        store.toggle(keystone)                                  // checked on its default action: not 제거 yet
        #expect(store.action(for: keystone) != .remove && store.unpickedBrokenItems.count == 1)
        store.selectBrokenItems()
        #expect(store.action(for: keystone) == .remove && store.unpickedBrokenItems.isEmpty)
        store.clearSelection()
        #expect(store.unpickedBrokenItems.count == 1)
    }

    @Test func stoppedScanSaysSoAndTheBarCountsTime() async throws {
        let paced = PerformanceStore(services: .fake(timing: .paced(.milliseconds(50))))
        #expect(paced.scanStartedAt == nil && paced.scanElapsed(now: Date()) == nil)
        paced.startScan()
        let start = try #require(paced.scanStartedAt)
        #expect(paced.scanElapsed(now: start.addingTimeInterval(3)) == 3)
        #expect(PerformanceCopy.barScanLead(paced, now: start) == "방금 시작")
        #expect(PerformanceCopy.barScanLead(paced, now: start.addingTimeInterval(3.4)) == "3초째")
        #expect(PerformanceCopy.barScanLead(paced, now: start.addingTimeInterval(65)) == "1분 5초째")
        let secondStage = await eventually { paced.stageStates[.loginItems] == .active }
        #expect(secondStage)
        paced.cancelScan()
        #expect(paced.phase == .results && paced.scanStopped && paced.loginItems == nil)
        #expect(paced.stageStates[.loginItems] == .failed("멈춤"))
        #expect(paced.scanElapsed(now: Date()) == nil)          // not scanning any more
        #expect(PerformanceCopy.resultsAnnouncement(paced).hasPrefix("스캔을 멈췄어요"))
        #expect(PerformanceCopy.loginItemsEmpty(paced).text.hasPrefix("스캔을 멈춰서"))
        paced.startScan()
        #expect(!paced.scanStopped)
        paced.startOver()
        #expect(paced.scanStartedAt == nil && !paced.scanStopped)

        // A finished scan in its closed-ring hold says how long it took, and is not "stopped".
        let held = PerformanceStore(services: .fake(timing: .instant))
        held.finishHold = .seconds(5)
        held.startScan()
        let closed = await eventually { held.scanDuration != nil }
        #expect(closed && PerformanceCopy.barScanLead(held, now: Date()).hasSuffix("만에"))
        held.cancelScan()
        #expect(held.phase == .results && !held.scanStopped)
        #expect(PerformanceCopy.resultsAnnouncement(held).hasPrefix("스캔이 끝났어요"))
    }

    @Test func confirmSheetNamesItsResult() async throws {
        let store = await scanned()
        let empty = await store.plan()
        #expect(PerformanceCopy.confirmButton(empty) == "닫기")
        store.toggle(store.snapshots[0])
        var plan = await store.plan()
        #expect(PerformanceCopy.confirmButton(plan) == "영구 삭제")
        store.toggle(try item(store, "Figma"))
        plan = await store.plan()
        #expect(PerformanceCopy.confirmButton(plan) == "영구 삭제하고 적용")
        plan.isRetry = true
        #expect(PerformanceCopy.confirmButton(plan) == "영구 삭제하고 다시 시도")

        store.clearSelection()
        let keystone = try item(store, "com.google.keystone.agent")
        store.toggle(keystone)
        store.setAction(keystone, .remove)
        plan = await store.plan()
        #expect(plan.trashCount == 1 && PerformanceCopy.confirmButton(plan) == "휴지통으로 옮기기")

        // Spotify's agent is on the ignore list: the review locks it, and should a choice of it still reach the dry
        // run (a rule added after the scan), the engine refuses it and the title counts it out.
        store.clearSelection()
        let spotify = try item(store, "com.spotify.webhelper")
        let figma = try item(store, "Figma")
        plan = await store.plan(for: PerformanceStore.Selection(snapshots: [], chosen: [spotify.id: .disable, figma.id: .remove]))
        #expect(plan.refusedCount == 1 && plan.stepCount == 1)
        #expect(PerformanceCopy.confirmButton(plan) == "적용")
        #expect(PerformanceCopy.confirmTitle(plan) == "2개 중 1개를 적용할까요?")
        plan.isRetry = true
        #expect(PerformanceCopy.confirmButton(plan) == "다시 시도")
        #expect(PerformanceCopy.confirmTitle(plan) == "2개 중 1개를 다시 시도할까요?")
    }

    // MARK: Second review round

    @Test func rescanAndStartOverDropADryRunInFlight() async throws {
        let store = await scanned()
        store.toggle(try item(store, "Figma"))
        store.requestPlan()
        #expect(store.isPlanning)
        // 다시 스캔 before the dry run lands: that plan was made from the old choices and never reaches the sheet,
        // even though the new scan is back on the review long before the old task would have finished.
        store.startScan()
        #expect(!store.isPlanning && store.pending == nil)
        await store.awaitTask()
        #expect(store.phase == .results && store.selectedCount == 0)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.pending == nil && !store.isPlanning)
        // The new review plans as usual.
        store.toggle(try item(store, "Figma"))
        store.requestPlan()
        let landed = await eventually { store.pending != nil }
        #expect(landed && store.pending?.unregisterCount == 1 && !store.isPlanning)

        // 처음으로 drops one too.
        store.pending = nil
        store.requestPlan()
        #expect(store.isPlanning)
        store.startOver()
        #expect(store.phase == .idle && !store.isPlanning && store.pending == nil)
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.pending == nil && !store.isPlanning)
    }

    /// A store whose snapshot dry run waits for `gate` (the scan and the login-item dry run pass straight through).
    private func scannedWithHeldPlan(_ gate: RunGate) async -> PerformanceStore {
        var services = Services.fake(timing: .instant)
        services.maintenance = HeldPlanMaintenance(base: services.maintenance, gate: gate)
        let store = PerformanceStore(services: services)
        store.startScan()
        await store.awaitTask()
        return store
    }

    @Test func dryRunPlansTheSelectionTheSheetOpensOn() async throws {
        // The review stays live while 적용 plans: a snapshot unchecked and a row checked meanwhile are planned again,
        // so the sheet never lists a deletion the user took back.
        let gate = RunGate()
        let store = await scannedWithHeldPlan(gate)
        let figma = try item(store, "Figma")
        let keystone = try item(store, "com.google.keystone.agent")
        store.toggle(figma)
        store.toggle(store.snapshots[0])
        store.requestPlan()
        #expect(store.isPlanning)
        store.toggle(store.snapshots[0])
        store.toggle(keystone)
        gate.open()
        let landed = await eventually { store.pending != nil }
        let plan = try #require(store.pending)
        #expect(landed && !store.isPlanning)
        #expect(plan.snapshotCount == 0 && plan.maintenance == nil)
        #expect(plan.unregisterCount == 1 && plan.disableCount == 1 && plan.stepCount == 2)

        // Both engines plan from one copy of the choices, taken when it was asked for.
        let copy = PerformanceStore.Selection(snapshots: [store.snapshots[1].id], chosen: [figma.id: .remove])
        let fromCopy = await store.plan(for: copy)
        #expect(fromCopy.snapshotCount == 1 && fromCopy.unregisterCount == 1 && fromCopy.disableCount == 0)
    }

    @Test func selectionEmptiedWhileItPlansOpensNoSheet() async throws {
        let gate = RunGate()
        let store = await scannedWithHeldPlan(gate)
        store.toggle(store.snapshots[0])
        store.requestPlan()
        store.clearSelection()                                   // 선택 해제 while the dry run works
        gate.open()
        let settled = await eventually { !store.isPlanning }
        try? await Task.sleep(for: .milliseconds(20))
        #expect(settled && store.pending == nil)
        // Nothing is stuck: the next 적용 plans as usual.
        store.toggle(try item(store, "Figma"))
        store.requestPlan()
        let landed = await eventually { store.pending != nil }
        #expect(landed && store.pending?.unregisterCount == 1)
    }

    @Test func leavingTheModuleAbandonsTheDryRun() async throws {
        // Another module took the column while 적용 planned: the plan never lands, so no sheet opens there or greets
        // the user when 성능 is shown again.
        let gate = RunGate()
        let store = await scannedWithHeldPlan(gate)
        store.toggle(store.snapshots[0])
        store.requestPlan()
        #expect(store.isPlanning)
        store.abandonPlanning()
        #expect(!store.isPlanning && store.pending == nil)
        gate.open()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(store.pending == nil && !store.isPlanning && store.selectedSnapshotCount == 1)

        // A plan already waiting for its sheet goes too.
        store.requestPlan()
        let landed = await eventually { store.pending != nil }
        #expect(landed)
        store.abandonPlanning()
        #expect(store.pending == nil)

        // The done screen's 다시 시도 as well.
        let world = FakeWorld()
        let done = await scanned(world)
        done.toggle(try item(done, "com.google.keystone.agent"))
        let plan = await done.plan()
        world.setFailures(.toolFails)
        done.run(plan)
        await done.awaitTask()
        world.setFailures([])
        done.requestRetry()
        #expect(done.isPlanning)
        done.abandonPlanning()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(done.phase == .done && done.pending == nil && !done.isPlanning)
    }

    @Test func retryButtonNamesItsRow() {
        // VoiceOver's button list tells the rows apart; the hint needs no particle after "끄기" or a time like "9:30".
        #expect(PerformanceCopy.retryLabel("Figma · 등록 해제") == "Figma · 등록 해제 다시 시도")
        #expect(!PerformanceCopy.retryHint.contains("을") && !PerformanceCopy.retryHint.contains("를"))
    }

    @Test func reviewCopyReadsRight() async throws {
        let store = await scanned()
        store.searchText = "없는이름"
        #expect(store.isSearching && PerformanceCopy.loginItemsEmpty(store).text == "‘없는이름’ 검색 결과가 없어요.")
        // The quotes hold what was searched for, never the field's stray spaces.
        store.searchText = "  없는이름 "
        #expect(store.searchNeedle == "없는이름" && PerformanceCopy.loginItemsEmpty(store).text == "‘없는이름’ 검색 결과가 없어요.")
        store.searchText = "   "
        #expect(!store.isSearching && store.sections.map(\.items.count) == store.sections.map { store.items(of: $0.id).count })
        store.searchText = ""
        // The "모두 선택" row's VoiceOver label starts with the words it shows (Voice Control, WCAG 2.5.3).
        #expect(PerformanceCopy.selectAllSnapshotsLabel(store.snapshots.count) == "로컬 스냅샷 모두 선택, 2개")
        // The review rows' "시스템 설정" badge carries the module's System Settings glyph, not the shell's gearshape.
        let service = try #require(store.items(of: .appService).first)
        let badge = try #require(PerformanceCopy.badges(service).first { $0.text == "시스템 설정" })
        #expect(badge.symbol == PerformanceCopy.settingsSymbol && badge.symbol != "gearshape")
    }

    // MARK: Visual review (2026-11-03)

    @Test func ignoredRowsAreLockedInTheReview() async throws {
        let store = await scanned()
        let spotify = try item(store, "com.spotify.webhelper")
        #expect(store.isIgnored(spotify) && !store.canSelect(spotify) && !spotify.availableActions.isEmpty)
        store.toggle(spotify)
        store.setAction(spotify, .remove)
        #expect(!store.isChecked(spotify) && store.selectedCount == 0)
        #expect(PerformanceCopy.badges(spotify, ignored: true).contains(PerformanceCopy.ignoredBadge))
        #expect(PerformanceCopy.lockReason(spotify, ignored: true) == PerformanceCopy.ignoredReason)
        // The section and the panel header count only rows that can be checked.
        #expect(store.sections.first { $0.id == .userLaunchAgent }?.actionableCount == 1)
        #expect(store.lastSummary?.actionableCount == store.actionableItemCount)
        // A new scan reads the list again; 처음으로 forgets it.
        store.startOver()
        #expect(store.ignoredItemIDs.isEmpty)
    }

    @Test func searchThatHidesTheHighlightedRowDropsIt() async throws {
        let store = await scanned()
        let keystone = try item(store, "com.google.keystone.agent")
        let figma = try item(store, "Figma")
        store.highlight(keystone)
        // A search that still shows the row keeps it highlighted.
        store.searchText = "keystone"
        #expect(store.highlightedItemID == keystone.id)
        // One that hides it drops the highlight (the toolbar's Finder target goes with it), and clearing the search
        // does not bring it back: the rows return at the top with nothing highlighted.
        store.searchText = "없는이름"
        #expect(store.highlightedItemID == nil && store.highlightedItem == nil)
        store.searchText = ""
        #expect(store.highlightedItemID == nil)
        // A checked row stays checked whatever the search hides.
        store.toggle(figma)
        store.searchText = "없는이름"
        #expect(store.isChecked(figma))
    }

    @Test func barTailKeepsTwoKindsAndCountsTheRest() async throws {
        let store = await scanned()
        store.toggle(try item(store, "Figma"))
        store.toggle(try item(store, "com.google.keystone.agent"))
        store.toggle(try #require(store.snapshots.first))
        store.toggle(try process(store, "Google Chrome"))
        #expect(PerformanceCopy.selectionBreakdown(store) == "로그인 항목 2개 · 스냅샷 1개 외 1가지")
        store.toggle(try process(store, "node"))
        store.toggle(MaintenanceTaskID.purgeableSpace)
        // Ties keep screen order: 로그인 항목 2, 프로세스 종료 2 (스냅샷 1 and 유지관리 작업 1 are the rest).
        #expect(PerformanceCopy.selectionBreakdown(store) == "로그인 항목 2개 · 프로세스 종료 2개 외 2가지")
        store.clearSelection()
        store.toggle(try #require(store.snapshots.first))
        #expect(PerformanceCopy.selectionBreakdown(store) == "스냅샷만")
    }

    @Test func helperCopyFollowsTheHelperAsItIsNow() {
        #expect(PerformanceCopy.helperTail(.notRegistered).text == PerformanceCopy.needsHelper)
        #expect(PerformanceCopy.helperTail(.notRegistered).action == .openSettings)
        #expect(PerformanceCopy.helperTail(.requiresApproval).action == .openApproval)
        #expect(PerformanceCopy.helperTail(.requiresApproval).text.hasPrefix("승인 필요"))
        // No helper in this build: a fact, nothing to press.
        #expect(PerformanceCopy.helperTail(.unavailable(reason: "unsigned")).action == .badge)
        #expect(PerformanceCopy.taskTail(.needsHelper, helper: .unavailable(reason: "x")) == "이 Glint에서는 쓸 수 없음")
        // The idle limits panel never says admin work comes "later", and says what it does once the helper is on.
        for status in [HelperStatus.notRegistered, .requiresApproval, .enabled, .unavailable(reason: "x")] {
            #expect(!PerformanceCopy.limitsAdminRow(status).title.contains("나중에"))
        }
        #expect(PerformanceCopy.limitsAdminRow(.enabled).detail.contains("관리자 헬퍼로 바꿔요"))
        #expect(PerformanceCopy.idleScope(.processes).title == PerformanceCopy.processesTitle)
        #expect(PerformanceStore.Stage.allCases.map { PerformanceCopy.idleScope($0).title } == ["유지관리 작업", "로그인 항목", "무거운 프로세스"])
    }

    @Test func purgeableSpaceHasOneNameAndSnapshotsDropTheYear() throws {
        #expect(PerformanceCopy.taskTitle(.purgeableSpace) == "정리 가능 공간")
        #expect(PerformanceCopy.taskConfirm(.purgeableSpace).title.hasPrefix(PerformanceCopy.taskTitle(.purgeableSpace)))
        let date = try #require(LocalSnapshot.date(fromSnapshotDate: "2026-10-21-093012"))
        #expect(PerformanceCopy.shortDateTime(date) == "10. 21. 오전 9:30")
        #expect(PerformanceCopy.snapshotTitle(date: "localSnapshots.2026-10-21-093012") == "10. 21. 오전 9:30")
        #expect(PerformanceCopy.stepName("localSnapshots.2026-10-21-093012") == "스냅샷 10. 21. 오전 9:30")
    }

    // MARK: Phase 2 (design-system adoption)

    @Test func runningGroupIsTheActiveArcWithoutASliver() async throws {
        // Both engines are held at their gates, so every check below sees the same state on every timing.
        let snapshotsGate = RunGate(), itemsGate = RunGate()
        var services = Services.fake(timing: .instant)
        services.maintenance = HeldMaintenance(base: services.maintenance, gate: snapshotsGate)
        services.loginItems = HeldLoginItems(base: services.loginItems, gate: itemsGate)
        let store = PerformanceStore(services: services)
        store.startScan()
        await store.awaitTask()
        store.toggle(store.snapshots[0])
        store.toggle(try item(store, "Figma"))
        store.run(await store.plan())
        // The snapshot group runs and nothing has reported: its arc is the ring's active one, drawn indeterminate (the
        // comet runs its whole length; Reduce Motion: the still quarter arc), and it fills nothing (no 0.12 sliver).
        let first = await eventually { store.runActiveGroup == .snapshots }
        #expect(first && store.runActiveIndex == 0 && store.runUnreportedArcs == [0])
        #expect(store.runGroupCompleted[.snapshots] == nil && store.runProgress(of: .snapshots) == 0)
        #expect(store.runState(of: .snapshots) == .active && store.runState(of: .loginItems) == .waiting)
        snapshotsGate.open()
        // The snapshots are in (a full arc, determinate again); the login items run and have reported nothing yet.
        let second = await eventually { store.runActiveGroup == .loginItems }
        #expect(second && store.runActiveIndex == 1 && store.runUnreportedArcs == [1])
        #expect(store.runProgress(of: .snapshots) == 1 && store.runProgress(of: .loginItems) == 0)
        itemsGate.open()
        await store.awaitTask()
        #expect(store.runActiveIndex == nil && store.runUnreportedArcs.isEmpty && store.runProgress(of: .loginItems) == 1)
    }

    @Test func barPillsCarryTheirShortcutsAndStates() async throws {
        let model = AppModel(services: .fake(timing: .instant), mode: .fake)
        model.selectedModule = .performance                                 // the shell draws the highlighted module's bar
        let store = model.performance
        #expect(ShellBarState.performance(model) == nil)                   // idle: the hero, no bar

        // Scanning: 중지 answers Esc.
        store.startScan()
        let scanning = try #require(ShellBarState.performance(model))
        #expect(scanning.primary == nil && scanning.live != nil)
        #expect(scanning.secondary?.title == "중지" && scanning.secondary?.shortcut == .cancelAction)
        await store.awaitTask()

        // Review: nothing chosen, both pills stand down (the bar itself stays live); 적용 answers ⌘↩.
        var bar = try #require(ShellBarState.performance(model))
        #expect(!bar.isDisabled && bar.primary?.isEnabled == false && bar.secondary?.isEnabled == false)
        #expect(bar.primary?.shortcut == KeyboardShortcut(.return, modifiers: .command) && bar.secondary?.shortcut == nil)
        store.toggle(try item(store, "Figma"))
        bar = try #require(ShellBarState.performance(model))
        #expect(bar.primary?.isEnabled == true && bar.secondary?.isEnabled == true)
        #expect(bar.primary?.amount == "1개" && bar.primary?.isBusy == false)

        // The dry run: 적용 is busy until the sheet takes over.
        store.requestPlan()
        bar = try #require(ShellBarState.performance(model))
        #expect(bar.primary?.isBusy == true && bar.primary?.isEnabled == true)
        let landed = await eventually { store.pending != nil }
        bar = try #require(ShellBarState.performance(model))
        #expect(landed && bar.primary?.isBusy == false)
        store.confirm(try #require(store.pending))
        #expect(ShellBarState.performance(model)?.primary == nil)          // running: status only
        await store.awaitTask()

        // Done: 완료 answers Return, and stands down while any sheet is up: a retry's confirm, or 기록.
        bar = try #require(ShellBarState.performance(model))
        #expect(bar.primary?.title == "완료" && bar.primary?.shortcut == .defaultAction && bar.primary?.isEnabled == true)
        #expect(bar.secondary?.title == "다시 스캔")
        store.requestRetry()
        let sheet = await eventually { store.pending != nil }
        bar = try #require(ShellBarState.performance(model))
        #expect(sheet && bar.primary?.isEnabled == false)
        store.pending = nil
        #expect(ShellBarState.performance(model)?.primary?.isEnabled == true)
        model.showHistory = true
        #expect(ShellBarState.performance(model)?.primary?.isEnabled == false)
        model.showHistory = false
        #expect(ShellBarState.performance(model)?.primary?.isEnabled == true)
    }

    // MARK: Heavy processes (D7-3a)

    private func process(_ store: PerformanceStore, _ name: String) throws -> ProcessLoad {
        try #require(store.processes.first { $0.name == name }, "no process \(name)")
    }

    @Test func scanIncludesTheHeavyProcessesAsInformation() async throws {
        let store = await scanned()
        // Busiest first; Dropbox, Xcode and Chrome's renderer are not running in the sample, Glint and launchd are light.
        #expect(store.processes.map(\.name) == ["swift-frontend", "Google Chrome", "node", "WindowServer", "Slack"])
        #expect(store.stageStates[.processes] == .done(count: 5) && store.protectedProcessCount == 1)
        #expect(store.processScan?.processes.count == 7)
        // Information, not work to do: the badge still counts only the two snapshots.
        #expect(store.attentionCount == 2 && store.checkedProcessCount == 0 && store.selectedCount == 0)
        #expect(PerformanceCopy.stageState(.processes, store.stageStates[.processes]) == .done("무거운 항목 5개"))
        #expect(PerformanceCopy.resultsAnnouncement(store).contains("무거운 프로세스 5개"))
    }

    @Test func protectedProcessRowsCannotBeChosen() async throws {
        let world = FakeWorld()
        let store = await scanned(world)
        let windowServer = try process(store, "WindowServer")
        let chrome = try process(store, "Google Chrome")
        #expect(!store.canSelect(windowServer) && store.canSelect(chrome))
        store.toggle(windowServer)
        #expect(!store.isChecked(windowServer) && store.checkedProcessCount == 0)
        store.toggle(chrome)
        #expect(store.isChecked(chrome) && store.selectedCount == 1 && store.selection.processes == [chrome.pid])
        #expect(PerformanceCopy.selectionBreakdown(store) == "프로세스 종료만")
        // A process the panel does not show (Glint itself, too light to list) can never be checked either.
        let glint = try #require(world.processes.first { $0.protection == .glint })
        store.toggle(glint)
        #expect(!store.isChecked(glint))
        store.toggle(chrome)
        #expect(!store.isChecked(chrome))
        store.toggle(chrome)
        store.clearSelection()
        #expect(store.checkedProcessCount == 0 && store.selection.isEmpty)
    }

    @Test func planSplitsAppsFromHelpers() async throws {
        let store = await scanned()
        store.toggle(try process(store, "Google Chrome"))
        store.toggle(try process(store, "swift-frontend"))
        store.toggle(try process(store, "node"))
        let plan = await store.plan()
        #expect(plan.appQuitCount == 1 && plan.helperCount == 2 && plan.processStepCount == 3 && plan.stepCount == 3)
        #expect(plan.processes?.apps.map(\.name) == ["Google Chrome"])
        #expect(plan.processes?.helpers.map(\.name) == ["swift-frontend", "node"])
        #expect(plan.refusedCount == 0 && !plan.forceQuitUnresponsive)
        #expect(PerformanceCopy.processPlanTitle(plan) == "앱 종료 1개 · 헬퍼 2개")
        #expect(PerformanceCopy.confirmButton(plan) == "종료" && PerformanceCopy.confirmTitle(plan) == "항목 3개를 적용할까요?")
        // With a login item in the plan the button says the bar's 적용.
        store.toggle(try item(store, "Figma"))
        let mixed = await store.plan()
        #expect(mixed.stepCount == 4 && mixed.loginItemStepCount == 1 && PerformanceCopy.confirmButton(mixed) == "적용")
    }

    @Test func quitAppLeavesTheNextScanAndHelpersGetTheirSignal() async throws {
        let world = FakeWorld()
        let store = await scanned(world)
        store.toggle(try process(store, "Google Chrome"))
        store.toggle(try process(store, "node"))
        store.run(await store.plan())
        #expect(store.runGroups == [.processes] && store.runGroupTotals[.processes] == 2)
        await store.awaitTask()
        let report = try #require(store.report)
        #expect(report.processes.map(\.outcome) == [.quit, .signalled])
        #expect(report.doneCount == 2 && report.notDoneCount == 0 && report.quitAppCount == 1 && report.signalledHelperCount == 1)
        #expect(store.runState(of: .processes) == .done(count: 2) && store.attentionCount == 2)
        #expect(!world.runningApps.contains { $0.bundleID == "com.google.Chrome" })
        store.backToResults()
        await store.awaitTask()
        #expect(store.phase == .results && !store.processes.contains { $0.name == "Google Chrome" })
        #expect(store.processes.contains { $0.name == "node" })
    }

    @Test func unresponsiveAppIsReportedNotForceQuit() async throws {
        let world = FakeWorld(failures: .appWillNotQuit)
        let store = await scanned(world)
        store.toggle(try process(store, "Google Chrome"))
        store.run(await store.plan())
        await store.awaitTask()
        let report = try #require(store.report)
        let row = try #require(report.processes.first)
        #expect(row.outcome == .timedOut && report.timedOutCount == 1 && report.notDoneCount == 1)
        // Nothing to retry here: the quit that timed out is the user's call in Activity Monitor.
        #expect(report.retryableCount == 0)
        #expect(PerformanceCopy.processFailure(row) == "응답 없음 · 강제 종료는 활성 상태 보기에서")
        #expect(world.runningApps.contains { $0.bundleID == "com.google.Chrome" })
    }

    @Test func forceQuitOnlyWithTheSheetsBox() async throws {
        let world = FakeWorld(failures: .appWillNotQuit)
        let store = await scanned(world)
        store.toggle(try process(store, "Google Chrome"))
        store.requestPlan()
        let landed = await eventually { store.pending != nil }
        var plan = try #require(store.pending)
        #expect(landed && !plan.forceQuitUnresponsive)
        plan.forceQuitUnresponsive = true                        // the sheet's "강제 종료" box
        store.confirm(plan)
        await store.awaitTask()
        let row = try #require(store.report?.processes.first)
        #expect(row.outcome == .forceQuit && store.report?.forceQuitCount == 1 && store.report?.doneCount == 1)
        #expect(PerformanceCopy.processDoneBadge(row) == "강제 종료")
        #expect(!world.runningApps.contains { $0.bundleID == "com.google.Chrome" })
    }

    @Test func processesGoneBeforeTheRunAreSkipped() async throws {
        let world = FakeWorld()
        let store = await scanned(world)
        let chrome = try process(store, "Google Chrome")
        let node = try process(store, "node")
        // Gone before the dry run: refused in the sheet, nothing to run.
        store.toggle(chrome)
        world.quit(bundleID: "com.google.Chrome")
        let refused = await store.plan()
        #expect(refused.isEmpty && refused.refusedProcesses.map(\.pid) == [chrome.pid] && refused.refusedCount == 1)
        // A pid now running another program is not the process the user checked.
        store.clearSelection()
        store.toggle(node)
        world.setProcesses(world.processes.map { row in
            var row = row
            if row.pid == node.pid { row.name = "python3"; row.executablePath = "/usr/bin/python3" }
            return row
        })
        #expect(await store.plan().refusedProcesses.map(\.pid) == [node.pid])
        // Gone between the dry run and the run: skipped, never signalled.
        world.setProcesses(ProcessLoad.sampleProcesses(uid: world.sample.uid, home: world.sample.home))
        let plan = await store.plan()
        #expect(plan.helperCount == 1)
        world.setProcesses(world.processes.filter { $0.pid != node.pid })
        store.run(plan)
        await store.awaitTask()
        #expect(store.report?.processes.map(\.outcome) == [.vanished] && store.report?.notDoneCount == 1)
    }

    @Test func revealTokensFollowTheResultSet() async throws {
        let store = await scanned()
        let first = try #require(PerformanceRevealToken.results(store))
        #expect(PerformanceRevealToken.done(store) == nil && PerformanceRevealToken.doneHero(store) == nil)
        // A rescan is a new result set: its entrance plays again.
        try? await Task.sleep(for: .milliseconds(5))
        store.startScan()
        await store.awaitTask()
        let second = try #require(PerformanceRevealToken.results(store))
        #expect(second != first)

        store.toggle(try item(store, "Figma"))
        store.run(await store.plan())
        await store.awaitTask()
        let done = try #require(PerformanceRevealToken.done(store))
        let hero = try #require(PerformanceRevealToken.doneHero(store))
        #expect(done != hero && done.hasPrefix("performance.done.") && hero.hasPrefix("performance.done.hero."))
        store.startOver()
        #expect(PerformanceRevealToken.results(store) == nil && PerformanceRevealToken.done(store) == nil)
    }
}

// MARK: - Held engines

/// A gate a test opens once: every stream held behind it starts only then.
nonisolated private struct RunGate: Sendable {
    private let signal: AsyncStream<Void>
    private let opener: AsyncStream<Void>.Continuation

    init() { (signal, opener) = AsyncStream<Void>.makeStream() }

    func open() { opener.finish() }

    /// Returns once the gate is open (at once after that).
    func wait() async { for await _ in signal {} }

    /// `upstream`'s events, from the moment the gate opens.
    func hold<Event: Sendable>(_ upstream: AsyncStream<Event>) -> AsyncStream<Event> {
        let signal = signal
        return AsyncStream { continuation in
            let task = Task {
                for await _ in signal {}
                for await event in upstream { continuation.yield(event) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The fake maintenance engine whose run waits for its gate (scan and dry run pass straight through).
nonisolated private struct HeldMaintenance: MaintenanceScanning {
    let base: any MaintenanceScanning
    let gate: RunGate
    func scan() async -> MaintenanceScan { await base.scan() }
    func plan(_ selection: MaintenanceSelection) async -> MaintenancePlan { await base.plan(selection) }
    func execute(_ plan: MaintenancePlan) -> AsyncStream<MaintenanceEvent> { gate.hold(base.execute(plan)) }
}

/// The fake maintenance engine whose dry run waits for its gate (scan and run pass straight through).
nonisolated private struct HeldPlanMaintenance: MaintenanceScanning {
    let base: any MaintenanceScanning
    let gate: RunGate
    func scan() async -> MaintenanceScan { await base.scan() }
    func plan(_ selection: MaintenanceSelection) async -> MaintenancePlan {
        await gate.wait()
        return await base.plan(selection)
    }
    func execute(_ plan: MaintenancePlan) -> AsyncStream<MaintenanceEvent> { base.execute(plan) }
}

/// The fake login-items engine whose run waits for its gate (scan and dry run pass straight through).
nonisolated private struct HeldLoginItems: LoginItemsManaging {
    let base: any LoginItemsManaging
    let gate: RunGate
    func scan() async -> LoginItemsScan { await base.scan() }
    func plan(_ requests: [LoginItemRequest]) async -> LoginItemsPlan { await base.plan(requests) }
    func execute(_ plan: LoginItemsPlan) -> AsyncStream<LoginItemsEvent> { gate.hold(base.execute(plan)) }
}
