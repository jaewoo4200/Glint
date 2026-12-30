import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Observation
import Testing

/// CleanupStore over the fake sample Mac: selection math (tri-state categories and groups), search and sort,
/// plan totals, done-screen numbers, retry, ignore list and Finder side effects, the sheet's plan lifecycle, the
/// finish hold and the shell bar the module describes.
@Suite struct CleanupStoreTests {
    private func makeStore(world: FakeWorld = FakeWorld(sample: .standard)) -> CleanupStore {
        let defaults = TestDefaults.advanced("cleanup")
        return CleanupStore(services: .fake(timing: .instant, world: world), defaults: defaults)
    }

    private func makeModel(world: FakeWorld = FakeWorld(sample: .standard)) -> AppModel {
        AppModel(services: .fake(timing: .instant, world: world), mode: .fake, defaults: TestDefaults.advanced("cleanup"))
    }

    /// Waits (bounded) for the dry run the store started for the sheet.
    private func pendingPlan(_ store: CleanupStore) async throws -> CleanupPendingPlan {
        for _ in 0..<200 where store.pending == nil { try await Task.sleep(for: .milliseconds(5)) }
        return try #require(store.pending)
    }

    private func scanned(world: FakeWorld = FakeWorld(sample: .standard)) async -> CleanupStore {
        let store = makeStore(world: world)
        store.startScan()
        await store.awaitTask()
        return store
    }

    @Test func scanEndsOnTheSmartSelectionAndTotalsAgree() async {
        let store = await scanned()
        #expect(store.phase == .results)
        #expect(store.totalItems > 0)
        #expect(store.selectedBytes == store.smartSelectedBytes)
        #expect(store.selectedCount == store.smartSelectedCount)
        #expect(store.isSmartSelection)
        #expect(store.selectedCategoryCount == store.smartSelectedCategoryCount)
        // Groups add up to the totals (the results list and the hero say the same number).
        #expect(store.groupRows.reduce(0) { $0 + $1.totalBytes } == store.totalBytes)
        #expect(store.groupRows.reduce(0) { $0 + $1.smartSelectedBytes } == store.smartSelectedBytes)
        #expect(store.groupRows.reduce(0) { $0 + $1.itemCount } == store.totalItems)
        // Every ring arc is closed and the stage list says done for each group.
        #expect(store.scanStages.count == store.groups.count)
        #expect(store.scanStages.allSatisfy { $0.fraction == 1 })
        #expect(store.scanFraction == 1)
        #expect(store.lastScan?.module == .cleanup)
        #expect(store.lastScan?.totalBytes == store.totalBytes)
        #expect(store.foundSoFarBytes == store.totalBytes)
    }

    @Test func categoryCheckboxIsTriState() async throws {
        let store = await scanned()
        let row = try #require(store.visibleRows.first { $0.itemCount > 2 })
        store.setCategory(row.id, selected: true)
        #expect(store.row(row.id)?.selection == .all)
        #expect(store.subtitle(for: try #require(store.row(row.id))) == nil)

        store.toggle(store.items(in: row.id)[0])
        let partial = try #require(store.row(row.id))
        #expect(partial.selection == .some)
        #expect(partial.selectedCount == row.itemCount - 1)
        #expect(partial.selectedBytes == row.totalBytes - store.items(in: row.id)[0].allocatedBytes)
        #expect(store.subtitle(for: partial) == "\(row.itemCount)개 중 \(row.itemCount - 1)개 선택")

        store.toggleCategory(row.id)          // anything selected → clear all
        #expect(store.row(row.id)?.selection == SelectionState.none)
        #expect(store.row(row.id)?.selectedBytes == 0)
        store.toggleCategory(row.id)          // nothing selected → select all
        #expect(store.row(row.id)?.selection == .all)
        #expect(store.row(row.id)?.selectedBytes == row.totalBytes)
    }

    @Test func groupCheckboxFollowsItsCategories() async throws {
        let store = await scanned()
        let group = try #require(store.groupRows.first { $0.categories.filter { $0.itemCount > 0 }.count > 1 })
        store.selectAll(false)
        #expect(store.groupRows.first { $0.id == group.id }?.selection == SelectionState.none)
        store.toggleGroup(group.id)
        let all = try #require(store.groupRows.first { $0.id == group.id })
        #expect(all.selection == .all)
        #expect(all.selectedBytes == all.totalBytes)
        #expect(store.selectedBytes == all.totalBytes)
        let one = try #require(all.categories.first { $0.itemCount > 0 })
        store.setCategory(one.id, selected: false)
        #expect(store.groupRows.first { $0.id == group.id }?.selection == .some)
        store.toggleGroup(group.id)           // partial → clear the whole group
        #expect(store.groupRows.first { $0.id == group.id }?.selectedCount == 0)
    }

    @Test func resultsTilesIncludeAndExcludeThroughTheSelection() async throws {
        let store = await scanned()
        // A group Glint preselects in: excluding clears it, including brings back exactly its smart selection.
        let picked = try #require(store.groupRows.first { $0.smartSelectedCount > 0 })
        #expect(store.isGroupIncluded(picked.id))
        let before = store.selectedBytes
        store.setGroupIncluded(picked.id, false)
        #expect(!store.isGroupIncluded(picked.id))
        #expect(store.groupRows.first { $0.id == picked.id }?.selectedCount == 0)
        #expect(store.selectedBytes == before - picked.smartSelectedBytes)
        store.setGroupIncluded(picked.id, true)
        let back = try #require(store.groupRows.first { $0.id == picked.id })
        #expect(back.selectedBytes == picked.smartSelectedBytes)
        #expect(back.selectedCount == picked.smartSelectedCount)
        #expect(store.selectedBytes == before)
        #expect(store.isSmartSelection)

        // A group Glint never picks on its own (iOS backups, the Trash): the include toggle has nothing to take (the
        // tile says "직접 골라 주세요" and opens the review instead), so it never sweeps in a whole Trash.
        let manual = try #require(store.groupRows.first { $0.smartSelectedCount == 0 && $0.itemCount > 0 })
        #expect(!store.isGroupIncluded(manual.id))
        store.setGroupIncluded(manual.id, true)
        #expect(!store.isGroupIncluded(manual.id))
        #expect(store.selectedBytes == before)
        // Checked in the review, it is the user's say-so: all of it, and the results run plans exactly that.
        store.toggleGroup(manual.id)
        let all = try #require(store.groupRows.first { $0.id == manual.id })
        #expect(all.selection == .all)
        #expect(all.selectedBytes == all.totalBytes)
        #expect(store.isGroupIncluded(manual.id))
        let plan = await store.plan()
        #expect(plan.estimatedBytes == store.selectedBytes)
        // Excluding it from the tile clears it again.
        store.setGroupIncluded(manual.id, false)
        #expect(store.groupRows.first { $0.id == manual.id }?.selectedCount == 0)
    }

    @Test func aSecondPlanRequestWhilePlanningIsIgnoredAndConfirmRunsIt() async throws {
        let store = await scanned()
        store.requestSelectionPlan()
        #expect(store.isPlanning)
        store.requestSelectionPlan()          // ignored: one plan at a time for the sheet
        let pending = try await pendingPlan(store)
        #expect(!store.isPlanning)
        #expect(pending.plan.estimatedBytes == store.selectedBytes)
        #expect(!pending.merging)
        store.requestSelectionPlan()          // ignored while the sheet shows the plan
        #expect(!store.isPlanning && store.pending?.id == pending.id)

        // Confirm takes the plan off the sheet; the run waits for the sheet to leave.
        store.acceptPending()
        #expect(store.pending == nil && store.confirmedPlan?.id == pending.id)
        #expect(store.phase == .results)
        // A press of 정리 during the sheet's exit is ignored: no second plan can cancel the run that is about to start.
        store.requestSelectionPlan()
        #expect(!store.isPlanning && store.pending == nil)
        // The sheet's onDismiss runs it, once.
        store.runConfirmed()
        #expect(store.phase == .cleaning && store.confirmedPlan == nil)
        store.runConfirmed()
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.report?.results.count == pending.plan.items.count)
    }

    @Test func cancellingTheSheetRunsNothing() async throws {
        let store = await scanned()
        store.requestSelectionPlan()
        _ = try await pendingPlan(store)
        store.pending = nil                   // 취소 / Esc
        store.runConfirmed()                  // the sheet's onDismiss
        #expect(store.phase == .results && store.report == nil)
        // Nothing selected: 정리 (disabled in the bar) never opens a sheet.
        store.selectAll(false)
        store.requestSelectionPlan()
        #expect(!store.isPlanning && store.pending == nil)
    }

    @Test func aFinishedScanOrRunIsHeldOnlyWhileTheScreenPlaysIt() async throws {
        // Off screen (or Reduce Motion): a finish switches at once.
        let quiet = await scanned()
        #expect(quiet.phase == .results && quiet.heldPhase == nil)

        let store = makeStore()
        store.holdsFinishedScreens = true
        store.startScan()
        #expect(store.heldPhase == nil)
        await store.awaitTask()
        // Marked with the phase change itself, so the bar and the screen change together.
        #expect(store.phase == .results && store.heldPhase == .scanning)
        store.heldPhase = nil                 // the screen's hold ended
        store.clean(await store.plan())
        #expect(store.heldPhase == nil)
        await store.awaitTask()
        #expect(store.phase == .done && store.heldPhase == .cleaning)
        // A new start never inherits a hold.
        store.startOver()
        #expect(store.heldPhase == nil && store.phase == .idle)
        // A stopped scan is not a finish.
        store.startScan()
        store.cancelScan()
        #expect(store.heldPhase == nil)
    }

    @Test func theBarFollowsTheHeldScreenAndCarriesShortcuts() async throws {
        let model = makeModel()
        let store = model.cleanup
        #expect(ShellBarState.cleanup(model) == nil)   // idle: the hero, no bar
        store.startScan()
        let scanning = try #require(ShellBarState.cleanup(model))
        #expect(scanning.live != nil)
        // The remaining time is written by 점검's formatter (minutes beyond 90 s), so both bars read alike.
        let now = Date()
        #expect(scanning.live?(now).lead == CheckupCopy.remaining(store.remainingSeconds(now: now)))
        #expect(scanning.secondary?.title == "중지" && scanning.secondary?.shortcut == .cancelAction)
        #expect(scanning.primary == nil)
        await store.awaitTask()

        // Results: 정리 is Return, its amount is the selection, and it keeps its place (disabled) at 0.
        let results = try #require(ShellBarState.cleanup(model))
        let run = try #require(results.primary)
        #expect(run.title == "정리" && run.shortcut == .defaultAction && run.isEnabled && !run.isBusy)
        #expect(run.amount == CleanupFormat.bytes(store.selectedBytes))
        #expect(results.secondary?.title == "모두 검토")
        store.selectAll(false)
        let none = try #require(ShellBarState.cleanup(model)?.primary)
        #expect(none.title == "정리" && !none.isEnabled && none.amount == CleanupFormat.bytes(0))
        store.applySmartSelection()

        // The dry run for the sheet: a spinner on the pill.
        store.requestSelectionPlan()
        #expect(ShellBarState.cleanup(model)?.primary?.isBusy == true)
        _ = try await pendingPlan(store)
        #expect(ShellBarState.cleanup(model)?.primary?.isBusy == false)
        store.pending = nil

        // While the screen holds the finished scan, the bar still describes it (and says it is complete).
        store.heldPhase = .scanning
        let held = try #require(ShellBarState.cleanup(model))
        #expect(held.secondary?.title == "중지" && held.primary == nil)
        #expect(held.live?(Date()).lead == "다 찾았어요")
        held.secondary?.action()              // the scan already ended: nothing to stop
        #expect(store.phase == .results)
        store.heldPhase = nil

        // Review with nothing selected: 똑똑하게 고르기 beside a disabled 정리. In the review Return belongs to the
        // Table's primaryAction and the search field, so 정리 carries no shortcut there (with or without a selection).
        store.showsReview = true
        store.selectAll(false)
        let review = try #require(ShellBarState.cleanup(model))
        #expect(review.secondary?.title == "똑똑하게 고르기" && review.primary?.isEnabled == false)
        #expect(review.primary?.title == "정리" && review.primary?.shortcut == nil)
        store.applySmartSelection()
        let picked = try #require(ShellBarState.cleanup(model))
        #expect(picked.secondary?.title == "선택 해제")
        #expect(picked.primary?.isEnabled == true && picked.primary?.shortcut == nil)
        #expect(picked.primary?.amount == CleanupFormat.bytes(store.selectedBytes))

        // Back on the results, 정리 is Return again.
        store.showsReview = false
        #expect(ShellBarState.cleanup(model)?.primary?.shortcut == .defaultAction)
    }

    @Test func theDoneBarOffersTheRecordUnlessSomethingWasLeft() async throws {
        let world = FakeWorld(sample: .standard)
        let model = makeModel(world: world)
        let store = model.cleanup
        store.startScan()
        await store.awaitTask()
        // A run that disposes everything it planned: the record, even though unpicked items are still in the results.
        let clean = try #require(store.items(in: "userLogs").first)
        store.selectAll(false)
        store.setSelected(clean, true)
        store.clean(await store.plan())
        await store.awaitTask()
        #expect(store.notDisposedResults.isEmpty && store.totalItems > 0)
        let done = try #require(ShellBarState.cleanup(model))
        #expect(done.secondary?.title == "기록 보기")
        #expect(done.primary?.title == "완료" && done.primary?.shortcut == .defaultAction)
        #expect(done.tail == "건너뛴 항목 없음")

        // A run that skipped an item: review what is left, on that item's category.
        store.startScan()
        await store.awaitTask()
        let busy = try #require(store.items(in: "userCaches").first { $0.uncheckedReason == .ownerRunning })
        store.selectAll(false)
        store.setSelected(busy, true)
        store.clean(await store.plan())
        await store.awaitTask()
        let skipped = try #require(ShellBarState.cleanup(model))
        #expect(skipped.secondary?.title == "남은 항목 검토" && skipped.tail == "1개 건너뜀")
        skipped.secondary?.action()
        #expect(store.phase == .results && store.showsReview && store.currentCategoryID == "userCaches")
    }

    @Test func anEmptyResultOffersDoneInsteadOfAnEmptyReview() async throws {
        let model = makeModel()
        let store = model.cleanup
        store.disabledCategories = Set(GlintJunkCatalog.catalog.map(\.id))
        store.startScan()
        await store.awaitTask()
        #expect(store.phase == .results && store.listedGroups.isEmpty)
        let bar = try #require(ShellBarState.cleanup(model))
        #expect(bar.lead == "정리할 정크 없음" && bar.secondary == nil)
        #expect(bar.primary?.title == "완료" && bar.primary?.shortcut == .defaultAction)
        bar.primary?.action()
        #expect(store.phase == .idle)
    }

    @Test func cleaningStagesFollowThePlanGroupsAndAddUp() async throws {
        let store = await scanned()
        let plan = await store.plan()
        let planGroups = Set(plan.items.compactMap { item -> String? in
            guard case .junk(let category) = item.candidate.origin else { return nil }
            return store.definition(category)?.group
        })
        store.clean(plan)
        // Before any result: one waiting (or running) arc per group of the plan, in catalog order.
        #expect(Set(store.cleaningStages.map(\.id)) == planGroups)
        #expect(store.cleaningStages.map(\.id) == store.groups.filter(planGroups.contains))
        #expect(store.cleaningStages.reduce(0) { $0 + $1.total } == plan.items.count)
        await store.awaitTask()
        let stages = store.cleaningStages
        #expect(stages.allSatisfy { $0.fraction == 1 })
        #expect(stages.allSatisfy { if case .done = $0.state { true } else { false } })
        #expect(stages.reduce(0) { $0 + $1.completed } == plan.items.count)
        // The stage list and the done rows count the same bytes (freed + moved to the Trash).
        #expect(stages.reduce(0) { $0 + $1.bytes } == store.doneRows.reduce(0) { $0 + $1.bytes })
        store.startOver()
        #expect(store.cleaningStages.isEmpty)
    }

    @Test func quickLookGoesThroughTheWorkspace() async throws {
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world: world)
        let items = Array(store.items(in: "userCaches").prefix(2))
        #expect(items.count == 2)
        await store.quickLook(items)
        #expect(world.calls.contains(.quickLook(items.map { URL(filePath: $0.candidate.path) })))
        await store.quickLook([])
        #expect(world.calls.filter { if case .quickLook = $0 { true } else { false } }.count == 1)
    }

    @Test func neverAutoSelectedCategoriesSaySo() async throws {
        let store = await scanned()
        let backups = try #require(store.row("iosBackups"))
        #expect(backups.itemCount > 0)
        #expect(backups.selection == SelectionState.none)
        #expect(store.subtitle(for: backups) == "자동 선택 안 함")
        let archives = try #require(store.row("xcodeArchives"))
        #expect(archives.selectedCount == 0)
    }

    @Test func searchFiltersByNameOrPathAndScopesTheSelectMenu() async throws {
        let store = await scanned()
        let caches = store.items(in: "userCaches")
        #expect(caches.count > 3)
        store.searchText = "slack"
        let byName = store.visibleItems(in: "userCaches")
        #expect(!byName.isEmpty)
        #expect(byName.allSatisfy { $0.displayName.localizedStandardContains("slack") || $0.candidate.path.localizedStandardContains("slack") })
        #expect(store.matchCount(in: "userCaches") == byName.count)
        #expect(store.subtitle(for: try #require(store.row("userCaches"))) == "검색 결과 \(byName.count)개")

        store.searchText = "Library/Caches/Google"   // path, not name
        let byPath = store.visibleItems(in: "browserChrome")
        #expect(byPath.count == 1)
        #expect(byPath.first?.displayName == "Cache")

        // "모두 해제" while searching touches only the listed items.
        store.searchText = ""
        store.selectAll(true, in: "userCaches")
        store.searchText = "slack"
        store.selectAll(false, in: "userCaches")
        store.searchText = ""
        let row = try #require(store.row("userCaches"))
        #expect(row.selectedCount == caches.count - byName.count)
    }

    @Test func sortKeysOrderTheTable() async {
        let store = await scanned()
        let id = "userCaches"
        store.setSort(.size)
        let bySize = store.visibleItems(in: id).map(\.allocatedBytes)
        #expect(bySize == bySize.sorted(by: >))
        store.setSort(.name)
        let names = store.visibleItems(in: id).map(\.displayName)
        #expect(names == names.sorted { $0.localizedStandardCompare($1) == .orderedAscending })
        store.setSort(.date)
        let dates = store.visibleItems(in: id).map { $0.modifiedAt ?? .distantPast }
        #expect(dates == dates.sorted(by: >))
    }

    @Test func selectLargestPicksTheBiggestOnly() async throws {
        let store = await scanned()
        let id = try #require(store.visibleRows.first { $0.itemCount > 3 }?.id)
        store.selectLargest(2, in: id)
        let picked = store.items(in: id).filter(store.isSelected)
        #expect(picked.count == 2)
        let top = store.items(in: id).sorted { $0.allocatedBytes > $1.allocatedBytes }.prefix(2).map(\.id)
        #expect(Set(picked.map(\.id)) == Set(top))
        store.applySmartSelection(in: id)
        #expect(store.items(in: id).allSatisfy { store.isSelected($0) == $0.isSmartSelected })
    }

    @Test func planTotalsEqualSelectedBytes() async {
        let store = await scanned()
        store.setCategory("iosBackups", selected: true)   // adds Trash-bound items to the permanent ones
        let plan = await store.plan()
        #expect(plan.estimatedBytes == store.selectedBytes)
        #expect(plan.items.count == store.selectedCount)
        let summary = store.summary(of: plan)
        #expect(summary.bytes == store.selectedBytes)
        #expect(summary.itemCount == store.selectedCount)
        #expect(summary.trashBytes + summary.permanentBytes == summary.bytes)
        #expect(summary.trashCount + summary.permanentCount == summary.itemCount)
        #expect(summary.trashCount > 0)
        #expect(summary.categories.reduce(0) { $0 + $1.bytes } == summary.bytes)
        #expect(summary.categories.reduce(0) { $0 + $1.count } == summary.itemCount)

        let smart = await store.planSmartSelection()
        #expect(smart.estimatedBytes == store.smartSelectedBytes)
    }

    @Test func doneRemovesDisposedItemsAndTheNumbersAddUp() async throws {
        let store = await scanned()
        let totalBefore = store.totalBytes
        let plan = await store.plan()
        store.clean(plan)
        await store.awaitTask()
        #expect(store.phase == .done)
        let report = try #require(store.report)
        let disposed = report.results.filter { $0.outcome == .removed || $0.outcome == .trashed }
        let gone = Set(disposed.map(\.id))
        #expect(!gone.isEmpty)
        #expect(store.results.values.allSatisfy { r in r.items.allSatisfy { !gone.contains($0.id) } })
        #expect(store.selected.isDisjoint(with: gone))
        let goneBytes = plan.items.filter { gone.contains($0.id) }.reduce(0) { $0 + $1.candidate.allocatedBytes }
        #expect(store.totalBytes == totalBefore - goneBytes)
        // Done rows add up to freed + moved to the Trash; every planned item is either disposed or named.
        #expect(store.doneRows.reduce(0) { $0 + $1.bytes } == report.freedBytes + report.trashedBytes)
        #expect(store.disposedCount + store.notDisposedResults.count == plan.items.count)
        #expect(store.doneRows.reduce(0) { $0 + $1.count } == store.disposedCount)
        // What is left and never auto-picked is suggested next (iOS backups, archives …).
        #expect(store.suggestions.contains { $0.id == "iosBackups" })
        store.reviewRemaining(category: "iosBackups")
        #expect(store.phase == .results)
        #expect(store.showsReview)
        #expect(store.currentCategoryID == "iosBackups")
    }

    @Test func skippedItemIsNamedAndRetriedIntoTheSameReport() async throws {
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world: world)
        let busy = try #require(store.items(in: "userCaches").first { $0.uncheckedReason == .ownerRunning })
        store.selectAll(false)
        store.setSelected(busy, true)
        let other = try #require(store.items(in: "userLogs").first)
        store.setSelected(other, true)
        store.clean(await store.plan())
        await store.awaitTask()
        let skipped = store.notDisposedResults
        #expect(skipped.count == 1)
        let result = try #require(skipped.first)
        #expect(result.id == busy.id)
        #expect(store.failureText(result).contains("쓰고 있어서 건너뛰었어요"))
        #expect(store.canRetry(result))
        #expect(store.items(in: "userCaches").contains(busy))   // still offered for review

        // Retry after the owner quit: same report, the row turns into a disposed one.
        for app in world.runningApps where app.bundleID != AppPaths.bundleID { world.quit(bundleID: app.bundleID) }
        let retry = try #require(await store.planRetry(result))
        #expect(retry.items.map(\.id) == [busy.id])
        store.clean(retry, merging: true)
        await store.awaitTask()
        let report = try #require(store.report)
        #expect(report.results.count == 2)
        #expect(store.notDisposedResults.isEmpty)
        #expect(store.doneRows.reduce(0) { $0 + $1.bytes } == report.freedBytes + report.trashedBytes)
    }

    @Test func ignoreListAndFinderGoThroughServices() async throws {
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world: world)
        let item = try #require(store.items(in: "userCaches").first)
        let total = store.totalBytes
        await store.revealInFinder([item])
        #expect(world.calls.contains(.revealInFinder([URL(filePath: item.candidate.path)])))
        await store.addToIgnoreList([item])
        #expect(world.ignoreRules.contains { $0.target == .path(item.id) && $0.addedFrom == .cleanup })
        #expect(!store.items(in: "userCaches").contains(item))
        #expect(store.totalBytes == total - item.allocatedBytes)
        #expect(!store.selected.contains(item.id))
        #expect(await store.openFullDiskAccessSettings())
        #expect(world.calls.contains(.openFullDiskAccessSettings))
    }

    @Test func withoutFullDiskAccessTheBlockedCategoriesSayWhy() async throws {
        let world = FakeWorld(sample: .standard, failures: .fullDiskAccessDenied)
        let store = await scanned(world: world)
        #expect(store.fullDiskAccess == .denied)
        #expect(!store.categoriesNeedingFullDiskAccess.isEmpty)
        let trash = try #require(store.row("userTrash"))
        #expect(trash.isBlocked)
        #expect(store.visibleRows.contains { $0.id == "userTrash" })
        #expect(store.subtitle(for: trash) == "전체 디스크 접근 권한 필요")
    }

    @Test func aDryRunOutWhenItsListGoesAwayOpensNoSheet() async throws {
        let store = await scanned()
        // A new scan (the menu bar's 점검) while the dry run is out: no sheet for the old scan.
        store.requestSelectionPlan()
        #expect(store.isPlanning)
        store.startScan()
        #expect(!store.isPlanning && store.pending == nil)
        await store.awaitTask()
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.pending == nil && !store.isPlanning)

        // A sheet already up when a new scan starts goes too.
        store.requestSelectionPlan()
        _ = try await pendingPlan(store)
        store.startScan()
        #expect(store.pending == nil)
        await store.awaitTask()

        // The screen leaving (another module took the column) drops it; the next press plans again.
        store.requestSelectionPlan()
        store.abandonPlanning()
        #expect(!store.isPlanning && store.canRequestPlan)
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.pending == nil && !store.isPlanning)
        store.requestSelectionPlan()
        let fresh = try await pendingPlan(store)
        #expect(fresh.plan.estimatedBytes == store.selectedBytes)
        store.pending = nil

        // 처음으로 while it is out.
        store.requestSelectionPlan()
        store.startOver()
        try await Task.sleep(for: .milliseconds(100))
        #expect(store.pending == nil && !store.isPlanning && store.phase == .idle)

        // A stopped scan.
        store.startScan()
        store.cancelScan()
        #expect(store.pending == nil && !store.isPlanning)
    }

    @Test func theSheetListsTheSelectionAsItIsWhenThePlanLands() async throws {
        let store = await scanned()
        // A dry run that takes a while (the fakes answer at once): it reads the selection, then waits.
        var slow = true
        let waitingDryRun: (CleanupStore) async -> DisposalPlan? = { s in
            let plan = await s.plan()
            if slow {
                slow = false
                try? await Task.sleep(for: .milliseconds(150))
            }
            return plan
        }
        // Checked while it works (the tiles and the checkboxes stay live): planned again, the sheet lists the new
        // selection.
        store.requestPlan(merging: false, followsSelection: true, waitingDryRun)
        try await Task.sleep(for: .milliseconds(40))
        #expect(store.isPlanning && store.pending == nil)
        let extra = try #require(store.items(in: "iosBackups").first)
        store.setSelected(extra, true)
        let pending = try await pendingPlan(store)
        #expect(pending.plan.items.contains { $0.id == extra.id })
        #expect(pending.plan.estimatedBytes == store.selectedBytes)
        #expect(pending.plan.items.count == store.selectedCount)
        store.pending = nil

        // Emptied meanwhile: no sheet at all.
        slow = true
        store.requestPlan(merging: false, followsSelection: true, waitingDryRun)
        try await Task.sleep(for: .milliseconds(40))
        store.selectAll(false)
        for _ in 0..<200 where store.isPlanning { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!store.isPlanning && store.pending == nil)

        // Left while it works (a new scan, 처음으로, another module): dropped when it lands.
        store.applySmartSelection()
        slow = true
        store.requestPlan(merging: false, followsSelection: true, waitingDryRun)
        try await Task.sleep(for: .milliseconds(40))
        store.abandonPlanning()
        try await Task.sleep(for: .milliseconds(200))
        #expect(!store.isPlanning && store.pending == nil)
    }

    @Test func actualFreeSpaceIsFreshAndNeverSubstitutesTheFooter() async throws {
        let store = await scanned()
        var samples: [ByteCount?] = [9000, 7000, 8000, nil]
        var measurements: [Int64] = []
        store.didMeasure = { measurements.append($1 - $0) }
        store.sampleFree = { samples.removeFirst() }
        store.requestSelectionPlan()
        _ = try await pendingPlan(store)
        store.acceptPending()
        store.runConfirmed(diskFreeBefore: 100_000_000_000)
        await store.awaitTask()
        #expect(store.diskFreeBefore == 9000)
        #expect(store.diskFreeAfter == 7000)
        #expect(SpaceReading.delta(before: store.diskFreeBefore, after: store.diskFreeAfter) == -2000)
        store.clean(await store.plan(for: []), merging: true)
        await store.awaitTask()
        #expect(store.diskFreeBefore == 9000 && store.diskFreeAfter == nil)
        #expect(measurements == [-2000])
        #expect(samples.isEmpty)
    }

    @Test func theDoneScreensFreeSpaceIsTheFootersBeforeAndAfter() async throws {
        let store = await scanned()
        store.requestSelectionPlan()
        _ = try await pendingPlan(store)
        store.acceptPending()
        // The sheet's exit starts the run with the footer's free space as "before"; "after" waits for the re-read.
        store.runConfirmed(diskFreeBefore: 100_000_000_000)
        #expect(store.diskFreeBefore == 100_000_000_000 && store.diskFreeAfter == nil)
        await store.awaitTask()
        #expect(store.phase == .done && store.diskFreeAfter == nil)
        store.recordDiskFreeAfter(103_400_000_000)
        #expect(store.diskFreeAfter == 103_400_000_000)

        // A retry merges into the same run: it keeps the first "before" and reads "after" again.
        store.clean(await store.plan(for: []), merging: true, diskFreeBefore: 1)
        #expect(store.diskFreeBefore == 100_000_000_000 && store.diskFreeAfter == nil)
        await store.awaitTask()

        // A run 점검 drives records no "before" (its own done screen says it); 처음으로 forgets both.
        store.clean(await store.plan(for: []))
        #expect(store.diskFreeBefore == nil)
        await store.awaitTask()
        store.recordDiskFreeAfter(5)
        store.startOver()
        #expect(store.diskFreeBefore == nil && store.diskFreeAfter == nil)
    }

    @Test func theDoneDiskPanelAddsUpToTheDiskAndSpellsLikeTheFooter() throws {
        // 500 GB disk: 120 GB available for important usage, 103 GB of it plain free (the footer's number).
        let usage = VolumeUsage(total: 500_000_000_000, available: 103_400_000_000, availableImportant: 120_000_000_000,
                                availableOpportunistic: 0)
        let landed = try #require(CleanupSpacePanel.Numbers(before: 100_000_000_000, after: usage.free, usage: usage))
        #expect(landed.gained == 3_400_000_000)
        #expect(landed.used + landed.purgeable + landed.free == usage.total)
        #expect(landed.free == usage.free)
        let waiting = try #require(CleanupSpacePanel.Numbers(before: 100_000_000_000, after: nil, usage: usage))
        #expect(waiting.gained == 0)
        // No "before" (점검 drove the run) or no disk yet: no panel.
        #expect(CleanupSpacePanel.Numbers(before: nil, after: nil, usage: usage) == nil)
        #expect(CleanupSpacePanel.Numbers(before: 1, after: nil, usage: nil) == nil)
        // The footer is handed decimal GB and spells them with ByteCountText.gigabytes: the same digits.
        #expect(CleanupFormat.disk(usage.free) == ByteCountText.gigabytes(Double(usage.free) / 1_000_000_000))
        #expect(CleanupFormat.disk(usage.free) == "103 GB")
    }

    @Test func theDeletionLogIsNamedByTheWritersGregorianMonth() async throws {
        // Mid-month noon, so no time zone moves it across a month boundary.
        var parts = DateComponents(year: 2026, month: 10, day: 15, hour: 12)
        parts.timeZone = .current
        let date = try #require(Calendar(identifier: .gregorian).date(from: parts))
        #expect(CleanupStore.deletionLogURL(for: date) == AppPaths.deletionLog(year: 2026, month: 10))
        #expect(CleanupStore.deletionLogURL(for: date).lastPathComponent == "deletions-2026-10.jsonl")
        // The same instant is 2569 in a Buddhist calendar: the user's calendar never names the file.
        #expect(Calendar(identifier: .buddhist).component(.year, from: date) == 2569)
        // After a run: the run's month.
        let store = await scanned()
        store.clean(await store.plan())
        await store.awaitTask()
        let report = try #require(store.report)
        #expect(store.deletionLogURL == CleanupStore.deletionLogURL(for: report.finishedAt))
    }

    @Test func resultsKeepTheirScanScopeWhenSettingsSwitchesACategoryOff() async throws {
        let defaults = TestDefaults.advanced("cleanup")
        let services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        let store = CleanupStore(services: services, defaults: defaults)
        store.startScan()
        await store.awaitTask()
        let row = try #require(store.rows.first { $0.selectedCount > 0 })
        let bytes = store.selectedBytes
        // Settings › 스캔 범위 switches it off while the results are up (it writes UserDefaults).
        let settings = SettingsStore(services: services, defaults: defaults, cleanup: store)
        settings.setEnabled(row.id, false)
        #expect(store.disabledCategories.contains(row.id))
        // The results still list it, and the rows, the groups, the hero and the plan count one selection.
        #expect(store.rows.contains { $0.id == row.id })
        #expect(store.visibleRows.contains { $0.id == row.id })
        #expect(store.selectedBytes == bytes)
        #expect(store.rows.reduce(0) { $0 + $1.selectedBytes } == store.selectedBytes)
        #expect(store.listedGroups.reduce(0) { $0 + $1.selectedBytes } == store.selectedBytes)
        let plan = await store.plan()
        #expect(plan.estimatedBytes == store.selectedBytes)
        // The idle screen and the next scan follow Settings.
        store.startOver()
        #expect(!store.rows.contains { $0.id == row.id })
        store.startScan()
        await store.awaitTask()
        #expect(store.results[row.id] == nil && !store.rows.contains { $0.id == row.id })
    }

    @Test func aSettingsChangeRedrawsTheIdleScope() async throws {
        let defaults = TestDefaults.advanced("cleanup")
        let services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        let store = CleanupStore(services: services, defaults: defaults)
        let group = GlintJunkCatalog.Group.devCaches
        #expect(store.groups.contains(group))
        let flag = CleanupObservationFlag()
        withObservationTracking { _ = store.groups } onChange: { flag.fire() }
        // SettingsStore writes the set straight to UserDefaults; the idle screen still has to see it.
        SettingsStore(services: services, defaults: defaults).setEnabled(group: group, false)
        for _ in 0..<200 where !flag.fired { try await Task.sleep(for: .milliseconds(5)) }
        #expect(flag.fired)
        #expect(!store.groups.contains(group))
    }

    @Test func theReviewTableKeepsItsRowsAndFollowsChecks() async throws {
        let store = await scanned()
        let id = "userCaches"
        let first = store.tableRows(in: id)
        #expect(first.map(\.id) == store.visibleItems(in: id).map(\.id))
        #expect(first.allSatisfy { $0.checked == store.isSelected($0.item) })
        let item = try #require(first.first?.item)
        store.toggle(item)
        let toggled = store.tableRows(in: id)
        #expect(toggled.first?.checked == store.isSelected(item) && toggled.first?.checked != first.first?.checked)
        #expect(toggled.first?.sizeText == first.first?.sizeText)
        // Another order reorders the kept rows; a search narrows them; an ignored item leaves them.
        store.setSort(.name)
        #expect(store.tableRows(in: id).map(\.name) == store.visibleItems(in: id).map(\.displayName))
        store.searchText = "slack"
        #expect(store.tableRows(in: id).map(\.id) == store.visibleItems(in: id).map(\.id))
        #expect(store.tableRows(in: id).count < first.count)
        store.searchText = ""
        await store.addToIgnoreList([item])
        #expect(!store.tableRows(in: id).contains { $0.id == item.id })
        #expect(!store.visibleItems(in: id).contains(item))
        #expect(store.tableRows(in: id).count == first.count - 1)
    }

    @Test func everyCatalogCategoryHasKoreanCopy() {
        let store = makeStore()
        for def in GlintJunkCatalog.catalog {
            #expect(store.title(forCategory: def.id) != def.id || def.id == "DerivedData")
            #expect(!store.description(forCategory: def.id).isEmpty)
            #expect(store.title(forGroup: def.group) != def.group)
        }
        #expect(CleanupCopy.josa("휴지통", "을", "를") == "을")
        #expect(CleanupCopy.josa("개발자 캐시", "을", "를") == "를")
        // The search miss picks 와 / 과 by the query's last syllable.
        #expect(CleanupCopy.josa("캐시", "과", "와") == "와")
        #expect(CleanupCopy.josa("로그 파일", "과", "와") == "과")
        // A trailing number is read the Sino-Korean way: 9797 (칠), 2026 (육), 10 (십) take the final form.
        #expect(CleanupCopy.josa("9797", "과", "와") == "과")
        #expect(CleanupCopy.josa("2026", "과", "와") == "과")
        #expect(CleanupCopy.josa("10", "이", "가") == "이")
        #expect(CleanupCopy.josa("2025", "과", "와") == "와")
        #expect(CleanupCopy.josa("v2", "을", "를") == "를")
        // A Latin name has no known reading: copy that needs certainty avoids the particle.
        #expect(CleanupCopy.hasKnownFinal("메일") && CleanupCopy.hasKnownFinal("2026") && !CleanupCopy.hasKnownFinal("Xcode"))
    }

    @Test func theIdleScopeNamesOnlyTheCategoriesTheScanReads() async throws {
        let store = makeStore()
        let junk = GlintJunkCatalog.Group.userJunk
        // The broken items are off by default: the scope line never promises them.
        #expect(store.detail(forGroup: junk) == "앱 캐시 · 로그 · 브라우저 캐시")
        #expect(!store.detail(forGroup: GlintJunkCatalog.Group.developer).isEmpty)
        // Switched on in Settings, they are named.
        store.disabledCategories.remove("brokenPreferences")
        #expect(store.detail(forGroup: junk) == "앱 캐시 · 로그 · 깨진 설정 · 브라우저 캐시")
        // Every catalog group names something when all its categories are on.
        store.disabledCategories = []
        for group in store.groups { #expect(!store.detail(forGroup: group).isEmpty) }
    }

    @Test func aStoppedScanSaysSoAndNamesWhatItNeverRead() async throws {
        // Hold the stream exactly between these two categories, even when a
        // concurrent CI test keeps the main actor busy for longer than 5 ms.
        let gate = CheckupStoreTests.Gate()
        defer { gate.open() }
        var services = Services.fake()
        services.junk = PausingJunkScanner(base: services.junk, gates: ["devHomebrew": gate])
        let model = AppModel(services: services, mode: .fake, defaults: TestDefaults.advanced("cleanup"))
        let store = model.cleanup
        store.startScan()
        // Stop inside 개발자 캐시: its first category is in, the rest of it and the groups after it are not.
        for _ in 0..<4000 where store.results["devHomebrew"] == nil { try await Task.sleep(for: .milliseconds(1)) }
        try #require(store.results["devHomebrew"] != nil && store.results["devJVM"] == nil)
        store.cancelScan()
        gate.open()
        #expect(store.phase == .results && store.scanWasStopped)
        let dev = GlintJunkCatalog.Group.devCaches
        #expect(store.partlyScannedGroups == [dev])
        #expect(store.unscannedGroups == store.groups.filter { $0 == GlintJunkCatalog.Group.trash || $0 == GlintJunkCatalog.Group.appData })
        let read = store.groups.count - store.unscannedGroups.count
        #expect(CleanupResultsView.scanLine(store) == "스캔을 중지했어요 · 그룹 \(store.groups.count)개 중 \(read)개 살펴봄")
        #expect(ShellBarState.cleanup(model)?.tail?.hasSuffix("스캔 중지함") == true)
        #expect(CleanupStoppedNotice.headline(missing: store.unscannedGroups.map { store.title(forGroup: $0) })
                == "스캔을 중지해서 휴지통 · 메일 · 기기 백업은 살펴보지 않았어요")
        // A finished scan is a full one again.
        store.startScan()
        #expect(!store.scanWasStopped && store.unscannedGroups.isEmpty && store.partlyScannedGroups.isEmpty)
        await store.awaitTask()
        #expect(!store.scanWasStopped && CleanupResultsView.scanLine(store).hasPrefix("방금 스캔함"))
    }

    @Test func aPartlyRemovedItemIsNeitherCompleteNorSkipped() async throws {
        let world = FakeWorld(sample: .standard, failures: .partialDisposalFailure)
        let model = makeModel(world: world)
        let store = model.cleanup
        store.startScan()
        await store.awaitTask()
        store.clean(await store.plan())
        await store.awaitTask()
        let partial = try #require(store.notDisposedResults.first { $0.outcome == .partial })
        let category = try #require(store.category(of: partial))
        let row = try #require(store.doneRows.first { $0.id == category })
        #expect(row.partialCount == 1 && !row.isComplete)
        #expect(row.count + row.partialCount > 0)
        // One outcome, one word: the facts, the panel header and the bar all read the same summary.
        let summary = try #require(store.notDisposedSummary)
        #expect(summary.contains("1개 일부만 지움"))
        #expect(ShellBarState.cleanup(model)?.tail == summary)
        // Rows still add up to freed + moved to the Trash, and full disposals are counted alone.
        let report = try #require(store.report)
        #expect(store.doneRows.reduce(0) { $0 + $1.bytes } == report.freedBytes + report.trashedBytes)
        #expect(store.doneRows.reduce(0) { $0 + $1.count } == store.disposedCount)
    }

    @Test func aRunDisposesGroupByGroupInCatalogOrder() async throws {
        let store = await scanned()
        store.selectAll(true)
        let groupOrder = GlintJunkCatalog.catalog.map(\.group)
        let indices = store.selectedCandidates.compactMap { c -> Int? in
            guard case .junk(let category) = c.origin, let group = store.definition(category)?.group else { return nil }
            return groupOrder.firstIndex(of: group)
        }
        #expect(indices.count == store.selectedCount)
        #expect(indices == indices.sorted())
        // The sheet's per-category Trash bytes add up to the plan's.
        let summary = store.summary(of: await store.plan())
        #expect(summary.categories.reduce(0) { $0 + $1.trashBytes } == summary.trashBytes)
    }

    @Test func theSheetSaysAppsRebuildOnlyWhatTheyRebuild() {
        typealias Row = CleanupStore.PlanSummary.Category
        let trash = Set(["userTrash", "volumeTrash"])
        func summary(_ rows: [Row]) -> CleanupStore.PlanSummary {
            let trashCount = rows.reduce(0) { $0 + $1.trashCount }
            let trashBytes = rows.reduce(0) { $0 + $1.trashBytes }
            let count = rows.reduce(0) { $0 + $1.count }
            let bytes = rows.reduce(0) { $0 + $1.bytes }
            return .init(itemCount: count, bytes: bytes, trashCount: trashCount, trashBytes: trashBytes,
                         permanentCount: count - trashCount, permanentBytes: bytes - trashBytes, categories: rows,
                         refused: [], needsAdmin: [])
        }
        let caches = Row(id: "userCaches", count: 3, bytes: 500, trashCount: 0)
        let simulators = Row(id: "xcodeSimulators", count: 2, bytes: 6_400, trashCount: 0)
        let emptied = Row(id: "userTrash", count: 4, bytes: 1_800, trashCount: 0)
        let moved = Row(id: "mailDownloads", count: 2, bytes: 70, trashCount: 2, trashBytes: 70)
        // Only caches removed for good: the reason holds.
        #expect(CleanupConfirmSheet.message(summary([caches]), trashGroup: trash).contains("앱이 필요할 때 다시 만드는"))
        #expect(CleanupConfirmSheet.message(summary([caches, moved, emptied]), trashGroup: trash).contains("앱이 다시 만드는 파일이라"))
        // 깨진 시뮬레이터 is deleted for good: no line says an app makes it again.
        for rows in [[simulators], [caches, simulators], [caches, simulators, moved, emptied]] {
            let text = CleanupConfirmSheet.message(summary(rows), trashGroup: trash)
            #expect(!text.contains("다시 만드는"))
            #expect(text.contains("바로 지워요"))
        }
        // The emptied Trash is stated on its own, not inside what is removed for good.
        let mixed = CleanupConfirmSheet.message(summary([caches, simulators, emptied]), trashGroup: trash)
        #expect(mixed.contains("휴지통 1곳의 4개") && mixed.contains("비운 휴지통은 되돌릴 수 없어요"))
        #expect(mixed.contains("5개 "))
        #expect(CleanupCopy.rebuiltByOwner.isSubset(of: Set(GlintJunkCatalog.catalog.map(\.id))))
    }
}

/// Set from an observation's onChange (any thread).
private nonisolated final class CleanupObservationFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var fired: Bool { lock.withLock { value } }
    func fire() { lock.withLock { value = true } }
}
