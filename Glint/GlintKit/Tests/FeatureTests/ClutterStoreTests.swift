import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import SwiftUI
import Synchronization
import Testing

/// The fake disposal with a slow dry run (the bar's busy primary, a selection changed while it works), while
/// `cutsReport` is set a run whose stream ends after its last item without the report (the store's partial path), and
/// while `holds` names item counts a run that pauses once that many items have their result and progress, until
/// `resume()` (the removal's mid-run states).
nonisolated private final class ScriptedDisposal: Disposing, Sendable {
    let base: any Disposing
    let planDelay: Duration
    let cutsReport = Mutex(false)
    let holds = Mutex<Set<Int>>([])
    let plans = Mutex(0)
    private let gate = AsyncStream<Void>.makeStream()

    init(base: any Disposing, planDelay: Duration = .zero) {
        self.base = base
        self.planDelay = planDelay
    }

    /// Lets a run held at one of `holds` go on to its next item (or its report).
    func resume() { gate.continuation.yield() }

    func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan {
        plans.withLock { $0 += 1 }
        if planDelay > .zero { try? await Task.sleep(for: planDelay) }
        return await base.plan(candidates, module: module, settings: settings)
    }

    func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent> {
        let events = base.execute(plan)
        let cuts = cutsReport.withLock { $0 }
        let holds = holds.withLock { $0 }
        guard cuts || !holds.isEmpty else { return events }
        let gate = gate.stream
        return AsyncStream { continuation in
            let task = Task {
                var resumes = gate.makeAsyncIterator()
                var items = 0
                for await event in events {
                    switch event {
                    case .item, .finished:
                        // Held here, the run has told its last item's result and progress, and nothing after.
                        if holds.contains(items) { _ = await resumes.next() }
                    default: break
                    }
                    if case .finished = event, cuts { break }
                    continuation.yield(event)
                    if case .item = event { items += 1 }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func waitUntilIdle() async { await base.waitUntilIdle() }
    func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL { try await base.putBack(record) }
    func reconcile() async -> [DeletionRecord] { await base.reconcile() }
}

/// ClutterStore over the fake world: tabs, the keeper rule, selection totals, plan = selection, and what the done
/// state leaves behind.
@Suite struct ClutterStoreTests {
    private func makeStore(world: FakeWorld = FakeWorld(sample: .standard)) -> ClutterStore {
        let defaults = TestDefaults.suite("clutter")
        return ClutterStore(services: .fake(timing: .instant, world: world), defaults: defaults)
    }

    /// Services over the fake world with the scripted disposal in place of the fake one.
    private func scripted(_ world: FakeWorld = FakeWorld(sample: .standard),
                          planDelay: Duration = .zero) -> (Services, ScriptedDisposal) {
        var services = Services.fake(timing: .instant, world: world)
        let disposal = ScriptedDisposal(base: services.disposal, planDelay: planDelay)
        services.disposal = disposal
        return (services, disposal)
    }

    /// Polls (5 ms) until the condition holds or the timeout passes.
    private func eventually(_ timeout: Duration = .seconds(5), _ condition: () -> Bool) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline { return false }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    private func scanned(_ world: FakeWorld = FakeWorld(sample: .standard)) async -> ClutterStore {
        let store = makeStore(world: world)
        store.startScan()
        await store.awaitTask()
        return store
    }

    /// A duplicate group with exactly two members (the done test dissolves it).
    private func pairGroup(_ store: ClutterStore) -> DuplicateGroup? {
        store.duplicateGroups.first { $0.files.count == 2 }
    }

    @Test func choosingAKeeperUpdatesSelectionWithoutMovingAnything() async throws {
        let store = makeStore()
        store.startScan(); await store.awaitTask()
        let group = try #require(store.duplicateGroups.first)
        let chosen = try #require(store.files(in: group).last)
        let before = store.result?.files.count
        store.keepOnly(chosen)
        let updated = try #require(store.group(of: chosen))
        #expect(updated.files.first == chosen.id)
        #expect(!store.isSelected(chosen) && !store.canSelect(chosen))
        #expect(store.copiesSelected(in: updated))
        #expect(store.result?.files.count == before && store.report == nil)
        let plan = await store.plan()
        #expect(!plan.items.contains { $0.id == chosen.id })
    }

    @Test func typeFilterCombinesWithSearchAndNeverSelectsHiddenFiles() async throws {
        let store = makeStore()
        store.startScan(); await store.awaitTask()
        let sample = try #require(store.largeFiles.first)
        let kind = ClutterStore.type(of: sample)
        store.fileType = kind
        #expect(store.visibleFiles(.large).allSatisfy { ClutterStore.type(of: $0) == kind })
        #expect(store.visibleFiles(.large).contains { $0.id == sample.id })
        store.searchText = "no-such-fixture-name"
        #expect(store.visibleFiles(.large).isEmpty && store.selected.isEmpty)
        store.startOver()
        #expect(store.fileType == .all)
    }

    @Test func scanFillsEveryTabAndSelectsNothing() async throws {
        let store = await scanned()
        #expect(store.phase == .results)
        let result = try #require(store.result)
        #expect(!store.largeFiles.isEmpty)
        #expect(!store.oldFiles.isEmpty)
        #expect(!store.duplicateGroups.isEmpty)
        #expect(store.selected.isEmpty)
        #expect(store.selectedBytes == 0)
        #expect(store.tab == .large)

        #expect(store.bytes(for: .large) == result.largeBytes)
        #expect(store.bytes(for: .old) == result.oldBytes)
        #expect(store.bytes(for: .duplicates) == result.duplicateReclaimableBytes)
        #expect(store.count(for: .large) == store.largeFiles.count)
        #expect(store.count(for: .old) == store.oldFiles.count)
        #expect(store.count(for: .duplicates) == store.duplicateGroups.count)
        #expect(store.files(for: .duplicates).count == store.duplicateGroups.reduce(0) { $0 + $1.files.count })
        #expect(store.duplicateCopyCount == store.duplicateGroups.reduce(0) { $0 + $1.files.count - 1 })

        // Every large file is at or above the threshold, in the decimal megabytes every label uses (DESIGN.md §12.2);
        // the tabs only change what is shown.
        let threshold = ByteCount(store.largeThresholdMB) * 1_000_000
        #expect(store.largeFiles.allSatisfy { $0.candidate.allocatedBytes >= threshold })
        store.tab = .duplicates
        #expect(store.visibleFiles(.duplicates).count == store.files(for: .duplicates).count)
        // iCloud-synced Desktop / Documents items are refused at scan, never listed.
        #expect(result.files.allSatisfy { $0.candidate.cloud == .local })
        #expect(store.refusedCloudCount > 0)
    }

    @Test func keeperRuleKeepsOneCopyPerGroup() async throws {
        let store = await scanned()
        let group = try #require(store.duplicateGroups.first)
        let members = store.files(in: group)
        let keeper = try #require(members.first)
        #expect(store.isKeeper(keeper))
        #expect(!members.dropFirst().contains(where: store.isKeeper))

        store.selectDuplicateCopies(in: group)
        #expect(!store.isSelected(keeper))
        #expect(members.dropFirst().allSatisfy(store.isSelected))
        #expect(store.copiesSelected(in: group))

        // The keeper is now the last unselected member: it cannot be selected, from any tab.
        #expect(!store.canSelect(keeper))
        store.toggle(keeper)
        #expect(!store.isSelected(keeper))
        store.setSelected(keeper, true)
        #expect(!store.isSelected(keeper))

        // Free one copy and the keeper becomes selectable; selecting it locks that copy instead.
        let copy = members[1]
        store.toggle(copy)
        #expect(!store.isSelected(copy))
        #expect(store.canSelect(keeper))
        store.toggle(keeper)
        #expect(store.isSelected(keeper))
        #expect(!store.canSelect(copy))
        #expect(!store.copiesSelected(in: group))

        store.selectAllDuplicateCopies()
        #expect(store.allDuplicateCopiesSelected)
        for g in store.duplicateGroups {
            let unselected = g.files.filter { !store.selected.contains($0) }
            #expect(unselected == [g.files[0]])
        }
    }

    @Test func duplicatesHeaderBoxStillClearsWhenACopyMayBeArriving() async throws {
        // Arrange: one copy of the first group is an unfinished download that may still be arriving
        let store = await scanned()
        var result = try #require(store.result)
        let group = try #require(result.duplicateGroups.first)
        let arrivingCopy = try #require(group.files.last)
        let index = try #require(result.files.firstIndex { $0.id == arrivingCopy })
        result.files[index].kinds.insert(.incompleteDownload)
        result.files[index].download = IncompleteDownload(browser: .chrome, receivedBytes: 1, isLikelyActive: true)
        store.result = result

        // Act
        store.selectAllDuplicateCopies()

        // Assert: the arriving copy stays out, and the box reads "all selected" so its next press clears the groups
        #expect(!store.selected.contains(arrivingCopy))
        #expect(store.copiesSelected(in: group))
        #expect(store.allDuplicateCopiesSelected)
        #expect(ClutterDuplicatesPanel.headerState(store) == .on)
    }

    @Test func duplicatesHeaderBoxActsOnTheGroupsOnScreen() async throws {
        let store = await scanned()
        try #require(store.duplicateGroups.count > 1)
        #expect(ClutterDuplicatesPanel.headerState(store) == .off)

        // One copy checked: mixed. The box then selects every copy (the keeper rule still holds), then clears them.
        let first = try #require(store.duplicateGroups.first)
        let copy = try #require(store.files(in: first).last)
        store.toggle(copy)
        #expect(ClutterDuplicatesPanel.headerState(store) == .mixed)
        store.selectAllDuplicateCopies()
        #expect(ClutterDuplicatesPanel.headerState(store) == .on)
        #expect(store.duplicateGroups.allSatisfy(store.copiesSelected(in:)))
        store.clearDuplicateSelection()
        #expect(ClutterDuplicatesPanel.headerState(store) == .off)
        #expect(store.selectedCount(in: .duplicates) == 0)

        // With a search, the box and "모든 복사본 선택" touch only the groups the search shows.
        let shownName = try #require(store.files(in: first).first?.candidate.name)
        store.searchText = shownName
        let shown = Set(store.visibleDuplicateGroups.map(\.id))
        try #require(!shown.isEmpty && shown.count < store.duplicateGroups.count)
        store.selectAllDuplicateCopies()
        for g in store.duplicateGroups {
            #expect(store.copiesSelected(in: g) == shown.contains(g.id))
        }
        #expect(ClutterDuplicatesPanel.headerState(store) == .on)
        store.searchText = ""
        #expect(ClutterDuplicatesPanel.headerState(store) == .mixed)
    }

    @Test func selectionTotalsCountEachFileOnce() async throws {
        let store = await scanned()
        let picks = Array(store.largeFiles.prefix(2))
        try #require(picks.count == 2)
        for f in picks { store.toggle(f) }
        let expected = picks.reduce(ByteCount(0)) { $0 + $1.candidate.allocatedBytes }
        #expect(store.selectedCount == 2)
        #expect(store.selectedBytes == expected)
        #expect(store.selectedCount(in: .large) == 2)
        #expect(store.selectedBytes(in: .large) == expected)
        #expect(store.selectedCount(in: .old) == picks.filter { $0.kinds.contains(.old) }.count)

        // A large file that is also a duplicate copy is still counted once in the total.
        if let both = store.largeFiles.first(where: { $0.duplicateGroup != nil && !store.isSelected($0) }),
           let group = store.group(of: both) {
            store.selectDuplicateCopies(in: group)
            let total = store.result?.files.filter { store.selected.contains($0.id) }
                .reduce(ByteCount(0)) { $0 + $1.candidate.allocatedBytes }
            #expect(store.selectedBytes == total)
        }

        store.clearSelection()
        #expect(store.selectedCount == 0)
        #expect(store.selectedBytes == 0)
    }

    @Test func planEqualsTheSelection() async throws {
        let store = await scanned()
        for f in store.largeFiles.prefix(3) { store.toggle(f) }
        store.selectAllDuplicateCopies()
        let plan = await store.plan()
        #expect(plan.module == .clutter)
        #expect(plan.items.count == store.selectedCount)
        #expect(Set(plan.items.map(\.id)) == store.selected)
        #expect(plan.estimatedBytes == store.selectedBytes)
        #expect(plan.refused.isEmpty)
        // Everything goes to the Trash.
        #expect(plan.items.allSatisfy { if case .moveToTrash = $0.method { true } else { false } })
        #expect(plan.trashBoundBytes == plan.estimatedBytes)
        #expect(!ClutterConfirmSheet.message(plan).isEmpty)
    }

    @Test func doneRemovesRowsAndDissolvesSingleMemberGroups() async throws {
        let store = await scanned()
        let group = try #require(pairGroup(store))
        let keeperID = group.files[0]
        let copyID = group.files[1]
        store.selectDuplicateCopies(in: group)
        let lone = try #require(store.largeFiles.first { $0.duplicateGroup == nil })
        store.toggle(lone)
        let plan = await store.plan()
        #expect(plan.items.count == 2)

        store.remove(plan)
        #expect(store.phase == .removing)
        await store.awaitTask()
        #expect(store.phase == .done)

        let result = try #require(store.result)
        #expect(!result.files.contains { $0.id == copyID || $0.id == lone.id })
        #expect(!store.duplicateGroups.contains { $0.id == group.id })
        #expect(store.duplicateGroups.allSatisfy { $0.files.count > 1 })
        // The keeper stays only if it is large or old, and it is no longer marked as a duplicate.
        if let keeper = result.files.first(where: { $0.id == keeperID }) {
            #expect(keeper.duplicateGroup == nil)
            #expect(!keeper.kinds.contains(.duplicate))
            #expect(!keeper.kinds.isEmpty)
        }
        #expect(store.selected.isEmpty)

        #expect(store.movedResults.count == 2)
        #expect(store.failedResults.isEmpty)
        #expect(store.movedBytes == plan.estimatedBytes)
        #expect(store.doneLines.reduce(ByteCount(0)) { $0 + $1.bytes } == store.movedBytes)
        #expect(store.doneLines.first { $0.kind == .duplicate }?.count == 1)

        store.backToResults()
        #expect(store.phase == .results)
    }

    @Test func failedItemsAreNamedAndKept() async throws {
        let world = FakeWorld(sample: .standard, failures: [.partialDisposalFailure])
        let store = await scanned(world)
        for f in store.largeFiles.prefix(3) { store.toggle(f) }
        let plan = await store.plan()
        store.remove(plan)
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(!store.failedResults.isEmpty)
        for r in store.failedResults {
            #expect(store.plannedName(r.id) != nil)
            #expect(!ClutterCopy.reason(r).isEmpty)
            #expect(!ClutterCopy.reason(r, canRetry: store.canRetry(r)).isEmpty)
            // A failed item stays in the results.
            #expect(store.result?.files.contains { $0.id == r.id } == true)
        }
        #expect(store.movedResults.count + store.failedResults.count == plan.items.count)
    }

    @Test func searchFiltersRowsAndGroups() async throws {
        let store = await scanned()
        store.searchText = "dmg"
        let large = store.visibleFiles(.large)
        #expect(!large.isEmpty)
        #expect(large.count < store.largeFiles.count)
        #expect(large.allSatisfy { $0.candidate.name.localizedStandardContains("dmg") || $0.candidate.path.localizedStandardContains("dmg") })

        store.searchText = "mov"
        for g in store.visibleDuplicateGroups {
            #expect(store.files(in: g).contains(where: store.matchesSearch))
        }

        store.searchText = "없는-이름-zzzz"
        #expect(store.visibleFiles(.large).isEmpty)
        #expect(store.visibleDuplicateGroups.isEmpty)

        store.searchText = "  "
        #expect(!store.isSearching)
        #expect(store.visibleFiles(.old).count == store.oldFiles.count)
    }

    @Test func ignoreWritesARuleAndDropsTheFile() async throws {
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world)
        let file = try #require(store.largeFiles.first { $0.duplicateGroup == nil })
        store.toggle(file)
        let ok = await store.ignore([file])
        #expect(ok)
        #expect(!(store.result?.files.contains { $0.id == file.id } ?? true))
        #expect(!store.selected.contains(file.id))
        #expect(world.ignoreRules.contains { $0.target == .path(file.id) && $0.addedFrom == .clutter })

        // Ignoring one member of a pair dissolves the group.
        if let group = pairGroup(store), let member = store.files(in: group).last {
            await store.ignore([member])
            #expect(!store.duplicateGroups.contains { $0.id == group.id })
        }
    }

    @Test func thresholdsPersistWithTheScan() async throws {
        let defaults = TestDefaults.suite("clutter")
        let services = Services.fake(timing: .instant)
        let store = ClutterStore(services: services, defaults: defaults)
        #expect(store.largeThresholdMB == 100)
        #expect(store.oldMonths == 12)
        store.largeThresholdMB = 1000
        store.oldMonths = 24
        store.startScan()
        await store.awaitTask()
        #expect(store.largeFiles.allSatisfy { $0.candidate.allocatedBytes >= 1_000_000_000 })
        let again = ClutterStore(services: services, defaults: defaults)
        #expect(again.largeThresholdMB == 1000)
        #expect(again.oldMonths == 24)
    }

    /// Waits for the store's unstructured dry-run task to hand the sheet its plan.
    private func waitForPending(_ store: ClutterStore) async -> ClutterPendingPlan? {
        for _ in 0..<500 where store.pending == nil { await Task.yield() }
        return store.pending
    }

    @Test func requestPlanFillsTheSheetOnceAndSaysItIsWorking() async throws {
        let store = await scanned()
        store.requestPlan()
        #expect(store.pending == nil)        // nothing selected: no dry run
        #expect(!store.isPlanning)

        for f in store.largeFiles.prefix(2) { store.toggle(f) }
        store.requestPlan()
        #expect(store.isPlanning)            // a second press is ignored while the dry run works
        #expect(!store.showsPlanning)        // a quick dry run never flickers the bar
        store.requestPlan()
        let pending = try #require(await waitForPending(store))
        #expect(!store.isPlanning)
        #expect(!store.showsPlanning)
        #expect(!pending.merging)
        #expect(Set(pending.plan.items.map(\.id)) == store.selected)
        // Leaving the review while the dry run works never opens a sheet over another screen.
        store.pending = nil
        store.requestPlan()
        store.startOver()
        for _ in 0..<200 { await Task.yield() }
        #expect(store.pending == nil)
        #expect(!store.isPlanning)

        // A new scan while a dry run is out: the old plan never opens over the new list.
        store.pending = nil
        store.startScan()
        await store.awaitTask()
        for f in store.largeFiles.prefix(1) { store.toggle(f) }
        store.requestPlan()
        store.startScan()
        await store.awaitTask()
        #expect(store.phase == .results)
        for _ in 0..<200 { await Task.yield() }
        #expect(store.pending == nil)
        #expect(!store.isPlanning)
        #expect(!store.showsPlanning)

        // Leaving the screen (another module) drops a dry run still out and a plan not yet shown.
        for f in store.largeFiles.prefix(1) { store.toggle(f) }
        store.requestPlan()
        store.abandonPlanning()
        for _ in 0..<200 { await Task.yield() }
        #expect(store.pending == nil)
        #expect(!store.isPlanning)
        store.requestPlan()
        _ = try #require(await waitForPending(store))
        store.abandonPlanning()
        #expect(store.pending == nil)

        // Idle has the hero instead of a bar.
        #expect(ShellBarState.clutter(AppModel(services: .fake(timing: .instant), mode: .fake)) == nil)
    }

    @Test func scanProgressFeedsTheRingAndTheLastScan() async throws {
        let store = await scanned()
        let last = try #require(store.lastScan)
        #expect(last.module == .clutter)
        #expect(last.totalBytes == store.result?.foundBytes)
        // The files behind the found total: a Downloads item that is only listed counts in neither.
        #expect(last.itemCount == store.result?.files.filter { !$0.kinds.isDisjoint(with: [.large, .old, .duplicate]) }.count)

        // The ring: one arc per stage. The walk and the hash stage are indeterminate (neither knows its total), so
        // their arcs are their real "done": no fill while running, full once finished. The picture stage knows how
        // many pictures it compares, so its arc fills as they are compared.
        #expect(ClutterScanStage.count == 3)
        #expect(ClutterScanStage.indeterminate == [0, 1])
        #expect(ClutterScanStage.segments(nil) == [0, 0, 0])
        let walking = ClutterProgress(phase: .walking, filesSeen: 2_000_000, largeFound: 0, oldFound: 0, duplicateCandidates: 0)
        #expect(ClutterScanStage.segments(walking) == [0, 0, 0])
        #expect(ClutterScanStage.walk(walking) == .active("파일 2,000,000개"))
        #expect(ClutterScanStage.hash(walking) == .waiting)
        #expect(ClutterScanStage.images(walking) == .waiting)
        let hashing = ClutterProgress(phase: .hashing, filesSeen: 10, largeFound: 0, oldFound: 0, duplicateCandidates: 8)
        #expect(ClutterScanStage.segments(hashing) == [1, 0, 0])
        #expect(ClutterScanStage.walk(hashing) == .done("파일 10개"))
        #expect(ClutterScanStage.hash(hashing) == .active("후보 8개"))
        let comparing = ClutterProgress(phase: .comparingImages, filesSeen: 10, largeFound: 0, oldFound: 0,
                                        duplicateCandidates: 8, imageCandidates: 4, imagesCompared: 1)
        #expect(ClutterScanStage.segments(comparing) == [1, 1, 0.25])
        #expect(ClutterScanStage.hash(comparing) == .done("후보 8개"))
        #expect(ClutterScanStage.images(comparing) == .active("사진 4장 중 1장"))
        #expect(ClutterScanStage.summary(comparing) == "3단계 중 2단계 끝남")
        let done = ClutterProgress(phase: .done, filesSeen: 10, largeFound: 0, oldFound: 0, duplicateCandidates: 8,
                                   imageCandidates: 4, imagesCompared: 4)
        #expect(ClutterScanStage.segments(done) == [1, 1, 1])
        #expect(ClutterScanStage.images(done) == .done("사진 4장"))
        #expect(ClutterScanStage.summary(hashing) == "3단계 중 1단계 끝남")
    }

    @Test func barCarriesShortcutsEnabledAndBusy() async throws {
        let (services, _) = scripted(planDelay: .milliseconds(600))
        let model = AppModel(services: services, mode: .fake, defaults: TestDefaults.suite("clutter"))
        let store = model.clutter

        // Scanning: 중지 answers Esc.
        store.startScan()
        let scanning = try #require(ShellBarState.clutter(model))
        #expect(scanning.secondary?.title == "중지")
        #expect(scanning.secondary?.shortcut == .cancelAction)
        #expect(scanning.primary?.title == "일시 정지")
        scanning.primary?.action()
        #expect(store.paused)
        let paused = try #require(ShellBarState.clutter(model))
        #expect(paused.primary?.title == "계속")
        paused.primary?.action()
        #expect(!store.paused)
        await store.awaitTask()
        #expect(store.phase == .results)

        // Nothing selected: both selection pills are off (the bar itself never is), the primary still answers ⌘⌫.
        let empty = try #require(ShellBarState.clutter(model))
        #expect(!empty.isDisabled)
        #expect(empty.primary?.isEnabled == false)
        #expect(empty.secondary?.isEnabled == false)
        #expect(empty.primary?.shortcut == KeyboardShortcut(.delete, modifiers: .command))
        #expect(empty.primary?.isBusy == false)
        // While the search field is editing, ⌘⌫ is the field's (delete to the start of the line), not the bar's.
        store.isEditingSearch = true
        #expect(ShellBarState.clutter(model)?.primary?.shortcut == nil)
        store.isEditingSearch = false
        #expect(ShellBarState.clutter(model)?.primary?.shortcut == KeyboardShortcut(.delete, modifiers: .command))

        let picks = Array(store.largeFiles.prefix(2))
        try #require(picks.count == 2)
        store.toggle(picks[0])
        let ready = try #require(ShellBarState.clutter(model))
        #expect(ready.primary?.isEnabled == true)
        #expect(ready.secondary?.isEnabled == true)

        // A slow dry run spins the primary (after the notice delay, never at once) and keeps 선택 해제 live.
        store.requestPlan()
        #expect(ShellBarState.clutter(model)?.primary?.isBusy == false)
        // The table stays live meanwhile: a box checked now is in the sheet when it opens.
        store.toggle(picks[1])
        #expect(await eventually { store.showsPlanning })
        let busy = try #require(ShellBarState.clutter(model))
        #expect(busy.primary?.isBusy == true)
        // The pill keeps its title; the shell's spinner and VoiceOver value ("준비 중") say it is busy, as elsewhere.
        #expect(busy.primary?.title == "휴지통으로 옮기기")
        #expect(busy.secondary?.isEnabled == true)
        #expect(await eventually { store.pending != nil })
        let pending = try #require(store.pending)
        #expect(Set(pending.plan.items.map(\.id)) == Set(picks.map(\.id)))
        #expect(ShellBarState.clutter(model)?.primary?.isBusy == false)

        // Done: 완료 answers Return.
        store.confirmPending()
        await store.awaitTask()
        #expect(store.phase == .done)
        let done = try #require(ShellBarState.clutter(model))
        #expect(done.primary?.title == "완료")
        #expect(done.primary?.shortcut == .defaultAction)
        #expect(done.secondary?.shortcut == nil)
    }

    @Test func aSelectionChangedDuringTheDryRunIsPlannedAgain() async throws {
        let (services, disposal) = scripted(planDelay: .milliseconds(50))
        let store = ClutterStore(services: services, defaults: TestDefaults.suite("clutter"))
        store.startScan()
        await store.awaitTask()
        let picks = Array(store.largeFiles.prefix(3))
        try #require(picks.count == 3)

        // Unchanged selection: one dry run.
        store.toggle(picks[0])
        store.requestPlan()
        #expect(await eventually { store.pending != nil })
        #expect(disposal.plans.withLock { $0 } == 1)
        #expect(store.pending?.plan.items.map(\.id) == [picks[0].id])
        store.pending = nil

        // Changed while it works: planned again for what is selected now.
        store.requestPlan()
        store.toggle(picks[0])
        store.toggle(picks[1])
        store.toggle(picks[2])
        #expect(await eventually { store.pending != nil })
        #expect(disposal.plans.withLock { $0 } == 3)
        #expect(Set(store.pending?.plan.items.map(\.id) ?? []) == [picks[1].id, picks[2].id])
        #expect(!store.isPlanning)
        store.pending = nil

        // Emptied while it works: no sheet.
        store.requestPlan()
        store.clearSelection()
        #expect(await eventually { !store.isPlanning })
        for _ in 0..<50 { await Task.yield() }
        #expect(store.pending == nil)
    }

    @Test func aRunWhoseStreamEndsWithoutItsReportStillTellsWhatMoved() async throws {
        let world = FakeWorld(sample: .standard, failures: [.partialDisposalFailure])
        let (services, disposal) = scripted(world)
        let store = ClutterStore(services: services, defaults: TestDefaults.suite("clutter"))
        store.startScan()
        await store.awaitTask()
        for f in store.largeFiles.prefix(3) { store.toggle(f) }
        let plan = await store.plan()

        // First run cut short: the done screen is told from the items and the last progress, with no time.
        disposal.cutsReport.withLock { $0 = true }
        store.remove(plan)
        #expect(store.removingRunID == plan.runID)
        await store.awaitTask()
        #expect(store.phase == .done)
        let report = try #require(store.report)
        #expect(report.results.count == plan.items.count)
        #expect(store.movedResults.count + store.failedResults.count == plan.items.count)
        #expect(!store.movedResults.isEmpty)
        let movedIDs = Set(store.movedResults.map(\.id))
        #expect(store.trashedBytes == plan.items.filter { movedIDs.contains($0.id) }.reduce(ByteCount(0)) { $0 + $1.candidate.allocatedBytes })
        #expect(store.removalSeconds == nil)
        #expect(ClutterDoneView.facts(store).first?.hasSuffix("초") == false)
        #expect(!(store.result?.files.contains { movedIDs.contains($0.id) } ?? true))
        let movedBefore = store.movedResults.count
        let bytesBefore = store.movedBytes

        // A retry cut short too: merged into the same report, still no time added.
        let failed = try #require(store.failedResults.first { store.canRetry($0) })
        store.requestRetry(failed)
        #expect(await eventually { store.pending != nil })
        store.confirmPending()
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.report?.results.count == plan.items.count)
        #expect(store.movedResults.count == movedBefore + 1)
        #expect(store.movedBytes == bytesBefore + (store.plannedBytes(failed.id) ?? 0))
        #expect(store.removalSeconds == nil)
    }

    @Test func retryRunsOneFileAndMergesIntoTheSameDoneScreen() async throws {
        let world = FakeWorld(sample: .standard, failures: [.partialDisposalFailure])
        let store = await scanned(world)
        for f in store.largeFiles.prefix(3) { store.toggle(f) }
        let plan = await store.plan()
        store.remove(plan)
        #expect(store.removingOrder == plan.items.map(\.id))
        await store.awaitTask()
        let movedBefore = store.movedResults.count
        let bytesBefore = store.movedBytes
        let firstSeconds = try #require(store.removalSeconds)
        #expect(firstSeconds > 0)
        let failed = try #require(store.failedResults.first { store.canRetry($0) })
        // A file that is gone can never be retried.
        var vanished = failed
        vanished.failure = .refused(.vanished)
        #expect(!store.canRetry(vanished))
        // A stale plan can be retried, so its reason points at "다시 시도", not at a new scan.
        var expired = failed
        expired.failure = .refused(.planExpired)
        #expect(store.canRetry(expired))
        #expect(!ClutterCopy.reason(expired, canRetry: true).contains("스캔"))
        #expect(ClutterCopy.reason(expired).contains("스캔"))

        // The user reads the done screen, then the sheet, before the retry runs: that time is not work. While the
        // retry's dry run works, the store knows which row asked.
        world.advance(by: .seconds(20))
        let doneToken = ClutterRevealToken.done(store.report)
        store.requestRetry(failed)
        #expect(store.retryingID == failed.id)
        let pending = try #require(await waitForPending(store))
        #expect(store.retryingID == nil)
        #expect(pending.merging)
        #expect(pending.plan.items.map(\.id) == [failed.id])
        world.advance(by: .seconds(10))
        let retryStart = world.now
        store.confirmPending()
        #expect(store.phase == .removing)
        await store.awaitTask()
        let retrySeconds = world.now.timeIntervalSince(retryStart)

        #expect(store.phase == .done)
        let report = try #require(store.report)
        // The hero's time is the two runs' work added up, never the merged report's span (which holds the 30 s wait).
        #expect(retrySeconds > 0)
        let work = try #require(store.removalSeconds)
        #expect(abs(work - (firstSeconds + retrySeconds)) < 0.001)
        #expect(report.finishedAt.timeIntervalSince(report.startedAt) >= 30)
        let timeFact = "· \(max(Int((firstSeconds + retrySeconds).rounded()), 1))초"
        #expect(ClutterDoneView.facts(store).first?.hasSuffix(timeFact) == true)
        #expect(ClutterDoneView.facts(store).first?.contains("31초") == false)
        #expect(report.results.count == plan.items.count)          // one story: the retried row replaced in place
        #expect(store.movedResults.count == movedBefore + 1)
        #expect(!store.failedResults.contains { $0.id == failed.id })
        #expect(store.movedBytes == bytesBefore + (store.plannedBytes(failed.id) ?? 0))
        #expect(store.doneLines.reduce(ByteCount(0)) { $0 + $1.bytes } == store.movedBytes)
        #expect(store.movedResults(of: .large).count + store.movedResults(of: .old).count
            + store.movedResults(of: .duplicate).count == store.movedResults.count)
        // The retry's done screen is a new one: its reveal and the hero's sequence play again.
        #expect(ClutterRevealToken.done(store.report) != doneToken)
        #expect(store.removingRunID == pending.plan.runID)
    }

    @Test func revealTokensFollowTheResultSet() async throws {
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world)
        let token = try #require(ClutterRevealToken.results(store.result))
        // Ignoring a file changes the list, not the scan: the review stays at rest on a return visit.
        let file = try #require(store.largeFiles.first { $0.duplicateGroup == nil })
        await store.ignore([file])
        #expect(ClutterRevealToken.results(store.result) == token)
        // A new scan plays again.
        world.advance(by: .seconds(5))
        store.startScan()
        #expect(ClutterRevealToken.results(store.result) == nil)
        await store.awaitTask()
        #expect(ClutterRevealToken.results(store.result) != token)
        #expect(ClutterRevealToken.done(nil) == nil)
        #expect(ClutterRevealToken.removing(nil) == nil)
    }

    @Test func indexesFollowTheResult() async throws {
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world)
        let result = try #require(store.result)
        // Group members resolve to the result's own files, in the group's order (keeper first).
        for g in store.duplicateGroups {
            #expect(store.files(in: g).map(\.id) == g.files)
            for f in store.files(in: g) { #expect(store.group(of: f) == g) }
        }
        #expect(store.duplicateMemberCount == store.files(for: .duplicates).count)
        #expect(ClutterReviewView.longestList(store)
            == max(store.largeFiles.count, store.oldFiles.count, store.files(for: .downloads).count,
                   store.duplicateGroups.count + store.files(for: .duplicates).count))

        // Duplicate totals count the groups' keys and match a walk over the members.
        store.selectAllDuplicateCopies()
        for f in store.largeFiles.prefix(2) { store.toggle(f) }
        let members = store.files(for: .duplicates).filter(store.isSelected)
        #expect(store.selectedCount(in: .duplicates) == members.count)
        #expect(store.selectedBytes(in: .duplicates) == members.reduce(ByteCount(0)) { $0 + $1.candidate.allocatedBytes })
        #expect(store.selectedBytes == result.files.filter(store.isSelected).reduce(ByteCount(0)) { $0 + $1.candidate.allocatedBytes })

        // Ignoring a member of a pair dissolves its group: the indexes follow (no stale group, no stale file).
        let group = try #require(pairGroup(store))
        let gone = try #require(store.files(in: group).last)
        let kept = try #require(store.files(in: group).first)
        await store.ignore([gone])
        #expect(store.file(gone.id) == nil)
        #expect(store.group(of: gone) == nil)
        #expect(store.canSelect(gone))
        #expect(store.files(in: group).map(\.id) == (store.file(kept.id).map { [$0.id] } ?? []))
        if let still = store.file(kept.id) {
            #expect(still.duplicateGroup == nil)
            #expect(store.group(of: still) == nil)
        }

        // A new scan replaces them; 처음으로 empties them.
        world.advance(by: .seconds(5))
        store.startScan()
        #expect(store.files(in: group).isEmpty)
        await store.awaitTask()
        let fresh = try #require(store.duplicateGroups.first)
        #expect(store.files(in: fresh).map(\.id) == fresh.files)
        store.startOver()
        #expect(store.files(in: fresh).isEmpty)
        #expect(store.selectedBytes == 0)
    }

    @Test func anEmptyPlanOnlyCloses() async throws {
        let store = await scanned()
        for f in store.largeFiles.prefix(2) { store.toggle(f) }
        let plan = await store.plan()
        try #require(!plan.items.isEmpty)
        #expect(!ClutterConfirmSheet.isDismissOnly(plan))
        #expect(ClutterConfirmSheet.confirmTitle(plan) == "휴지통으로 옮기기")
        #expect(!ClutterConfirmSheet.isDestructive(plan))

        // Something already in a Trash is removed for good: red, and the button says so.
        var permanent = plan
        permanent.items[0].method = .removePermanently
        #expect(ClutterConfirmSheet.confirmTitle(permanent) == "옮기고 영구 삭제")
        #expect(ClutterConfirmSheet.isDestructive(permanent))

        // Every item refused at the dry run: nothing to confirm, one 닫기 (never a promise of a move), not red.
        var empty = permanent
        empty.refused = empty.items.map { RefusedItem(candidateID: $0.id, path: $0.candidate.path, refusal: .vanished) }
        empty.items = []
        #expect(ClutterConfirmSheet.isDismissOnly(empty))
        #expect(ClutterConfirmSheet.confirmTitle(empty) == "닫기")
        #expect(!ClutterConfirmSheet.isDestructive(empty))
        #expect(!ClutterConfirmSheet.message(empty).isEmpty)
    }

    @Test func copyMatchesTheOtherModules() {
        // The particle follows the query's last syllable; the query is trimmed (정리's review says it the same way).
        #expect(ClutterCopy.searchMissTitle("사진") == "‘사진’과 맞는 파일이 없어요")
        #expect(ClutterCopy.searchMissTitle("  영상 ") == "‘영상’과 맞는 파일이 없어요")
        #expect(ClutterCopy.searchMissTitle("보고서") == "‘보고서’와 맞는 파일이 없어요")
        #expect(ClutterCopy.searchMissTitle("dmg") == "‘dmg’와 맞는 파일이 없어요")
        #expect(ClutterCopy.josa("앱", "이", "가") == "이")
        #expect(ClutterCopy.josa("파일", "이", "가") == "이")
        #expect(ClutterCopy.josa("복사본", "을", "를") == "을")
        #expect(ClutterCopy.josa("캐시", "을", "를") == "를")
        // Nothing Hangul to go by (empty, digits, Latin): the vowel-final form, as 정리's copy picks it.
        #expect(ClutterCopy.josa("", "과", "와") == "와")
        #expect(ClutterCopy.josa("123", "과", "와") == "와")

        // The idle panel's fact line: found · date · count, in 점검's and 정리's order.
        let last = ModuleScanSummary(module: .clutter, finishedAt: Date(timeIntervalSince1970: 1_790_000_000),
                                     totalBytes: 5_000_000_000, itemCount: 1234)
        let facts = ClutterCopy.lastScanFacts(last)
        #expect(facts == "찾음 · \(ClutterCopy.date(last.finishedAt)) · 파일 \(1234.formatted())개")
    }

    @Test func lockedRowsSayWhy() {
        #expect(ClutterCopy.lockedReason(lastCopy: false, cloud: false) == nil)
        #expect(ClutterCopy.lockedReason(lastCopy: true, cloud: false) == ClutterCopy.lastCopyReason)
        #expect(ClutterCopy.lockedReason(lastCopy: true, cloud: true) == ClutterCopy.lastCopyReason)
        #expect(ClutterCopy.lockedReason(lastCopy: false, cloud: true)?.contains("iCloud") == true)
    }

    @Test func rowActionsGoThroughTheWorkspace() async throws {
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world)
        let files = Array(store.largeFiles.prefix(2))
        await store.quickLook(files)
        #expect(world.calls.contains(.quickLook(files.map { URL(filePath: $0.candidate.path) })))

        store.toggle(files[0])
        let plan = await store.plan()
        store.remove(plan)
        await store.awaitTask()
        #expect(store.trashedBytes == plan.trashBoundBytes)
        await store.revealTrashed()
        let trashed = store.movedResults.compactMap(\.trashedPath).map { URL(filePath: $0) }
        #expect(!trashed.isEmpty)
        #expect(world.calls.contains(.revealInFinder(trashed)))
    }

    // MARK: Downloads tab (D7-3b)

    @Test func downloadsTabListsTheTopLevelOfDownloads() async throws {
        let store = await scanned()
        let result = try #require(store.result)
        let downloads = store.files(for: .downloads)
        // The fake sample's ~/Downloads holds 20 top-level items (two folders and a package among them, and three
        // unfinished downloads: .crdownload, .part and a Safari .download bundle).
        #expect(downloads.count == 20)
        #expect(store.count(for: .downloads) == 20)
        #expect(ClutterStore.Tab.allCases == [.large, .old, .duplicates, .similar, .downloads])
        #expect(downloads.allSatisfy { $0.kinds.contains(.download) })
        // Top level only (an item the home walk admitted first keeps the home root; the kinds are merged).
        #expect(downloads.allSatisfy { ($0.candidate.path as NSString).deletingLastPathComponent == "/Users/jaewoo/Downloads" })
        #expect(downloads.allSatisfy { $0.addedAt != nil })
        #expect(downloads.allSatisfy { ClutterCopy.displayPath($0.candidate).hasPrefix("~/Downloads/") })
        #expect(store.bytes(for: .downloads) == result.downloadBytes)
        #expect(store.bytes(for: .downloads) == downloads.reduce(ByteCount(0)) { $0 + $1.candidate.allocatedBytes })
        // Nothing is preselected, and listing Downloads leaves the found total (sidebar, Checkup) alone.
        #expect(store.selected.isEmpty)
        #expect(store.lastScan?.totalBytes == result.foundBytes)
        #expect(store.lastScan?.itemCount == result.files.filter { !$0.kinds.isDisjoint(with: [.large, .old, .duplicate]) }.count)

        // A folder is one row sized by what is inside; a file seen by the home walk too carries both kinds.
        let folder = try #require(downloads.first { $0.candidate.name == "강의 자료" })
        #expect(ClutterStore.isFolder(folder))
        #expect(folder.candidate.allocatedBytes > 0)
        #expect(ClutterCopy.folderBadge(folder)?.text == "폴더")
        let package = try #require(downloads.first { $0.candidate.name == "Install macOS Tahoe.app" })
        #expect(ClutterCopy.folderBadge(package)?.text == "패키지")
        let docker = try #require(downloads.first { $0.candidate.name == "Docker.dmg" })
        #expect(docker.kinds.isSuperset(of: [.download, .large]))
        #expect(ClutterCopy.folderBadge(docker) == nil)
        #expect(store.largeFiles.contains { $0.id == docker.id })
        // The large list never picks up a Downloads item that is only listed (a folder is never walked as a file).
        #expect(store.largeFiles.allSatisfy { $0.kinds.contains(.large) })
        #expect(!store.largeFiles.contains { $0.id == folder.id })
    }

    @Test func downloadsSortBySizeOrByArrival() async throws {
        let store = await scanned()
        #expect(store.downloadOrder == .largest)
        let bySize = store.files(for: .downloads).map(\.candidate.allocatedBytes)
        #expect(bySize == bySize.sorted(by: >))
        store.downloadOrder = .oldest
        let byAge = store.files(for: .downloads).map(ClutterStore.addedDate)
        #expect(byAge == byAge.sorted())
        let oldest = try #require(store.files(for: .downloads).first)
        let newest = try #require(store.files(for: .downloads).last)
        #expect(store.daysSinceAdded(oldest) >= store.daysSinceAdded(newest))
        // The row says how long ago it arrived, counted to the scan.
        #expect(ClutterCopy.received(days: 0) == "오늘 받음")
        #expect(ClutterCopy.received(days: 12) == "12일 전 받음")
        #expect(ClutterReviewView.comparator(for: .downloads, store: store).keyPath == \ClutterRow.dateValue)
        #expect(ClutterReviewView.comparator(for: .large, store: store).keyPath == ClutterSort.sizeComparator.keyPath)
    }

    @Test func ageChipsFilterByArrival() async throws {
        let store = await scanned()
        store.tab = .downloads
        let all = store.files(for: .downloads)
        #expect(store.visibleFiles(.downloads).count == all.count)
        var previous = all.count
        for age in ClutterStore.DownloadAge.allCases {
            let older = store.downloads(olderThan: age)
            #expect(older.allSatisfy { store.daysSinceAdded($0) >= age.days })
            #expect(older.count == all.filter { store.daysSinceAdded($0) >= age.days }.count)
            #expect(older.count <= previous)        // a longer age never shows more
            previous = older.count
        }
        // The sample spans a few days to over a year: every chip narrows the list, and the oldest one keeps the folder
        // of old installers.
        #expect(store.downloads(olderThan: .week).count < all.count)
        #expect(!store.downloads(olderThan: .halfYear).isEmpty)
        store.downloadAge = .month
        #expect(store.visibleFiles(.downloads).map(\.id) == store.downloads(olderThan: .month).map(\.id))
        // Search and chip together; the chip never changes the selection or the tab totals.
        let pick = try #require(store.visibleFiles(.downloads).first)
        store.toggle(pick)
        store.searchText = pick.candidate.name
        #expect(store.visibleFiles(.downloads).map(\.id) == [pick.id])
        store.downloadAge = .year
        store.searchText = ""
        #expect(store.isSelected(pick))
        #expect(store.count(for: .downloads) == all.count)
        // A new scan, or 처음으로, shows every item again.
        store.startOver()
        #expect(store.downloadAge == nil)
        #expect(ClutterCopy.ageChip(.halfYear) == "6달")
    }

    @Test func aSelectedFolderWinsOverItsContents() async throws {
        let store = await scanned()
        let folder = try #require(store.files(for: .downloads).first { $0.candidate.name == "오래된 설치 파일" })
        #expect(ClutterStore.isFolder(folder))
        // Its installer is large and old in the home walk too.
        let inner = try #require(store.result?.files.first { $0.candidate.path.hasPrefix(folder.candidate.path + "/") })
        #expect(!inner.kinds.isDisjoint(with: [.large, .old]))
        let other = try #require(store.largeFiles.first { !$0.candidate.path.hasPrefix(folder.candidate.path + "/") && $0.id != folder.id })

        store.toggle(inner)
        store.toggle(other)
        #expect(store.selectedBytes == inner.candidate.allocatedBytes + other.candidate.allocatedBytes)
        store.toggle(folder)
        // Both stay checked in their tabs, but the folder carries the file: counted and moved once.
        #expect(store.isSelected(inner) && store.isSelected(folder))
        #expect(store.selectedCount == 2)
        #expect(store.effectiveSelection == [folder.id, other.id])
        #expect(store.selectedBytes == folder.candidate.allocatedBytes + other.candidate.allocatedBytes)
        #expect(store.selectedCount(in: .downloads) == 1)
        #expect(store.selectedCount(in: .large) >= 1)

        let plan = await store.plan()
        #expect(Set(plan.items.map(\.id)) == [folder.id, other.id])
        #expect(plan.estimatedBytes == store.selectedBytes)
        #expect(plan.items.count == store.selectedCount)

        // Once the folder is in the Trash, the file inside it leaves every tab too.
        store.remove(plan)
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.movedResults.count == 2)
        #expect(store.file(folder.id) == nil)
        #expect(store.file(inner.id) == nil)
        #expect(store.selected.isEmpty)
        #expect(store.doneLines.contains { $0.kind == .download && $0.count == 1 && $0.bytes == folder.candidate.allocatedBytes })
        #expect(store.doneLines.reduce(ByteCount(0)) { $0 + $1.bytes } == store.movedBytes)
    }

    @Test func theReviewTotalCountsDownloadsOnce() async throws {
        let store = await scanned()
        let result = try #require(store.result)
        #expect(store.listedBytes > result.foundBytes)
        // Everything selectable at once (every copy beyond each keeper) adds up to the header's total: a
        // Downloads file that is also large counts once, and the installer inside a Downloads folder goes with it.
        for file in store.largeFiles + store.oldFiles + store.files(for: .downloads) { store.setSelected(file, true) }
        store.selectAllDuplicateCopies()
        store.selectAllSimilarCopies()
        // Only each group's keeper stays out (the keeper rule); one that is large or old is still in the total, and
        // so is every similar group's keeper (a listed row). Downloads that may still be arriving cannot be picked.
        let lockedKeepers = store.duplicateGroups.compactMap { store.file($0.files[0]) }
            .filter { !store.isSelected($0) && !$0.kinds.isDisjoint(with: [.large, .old]) }
        let similarKeepers = store.similarGroups.compactMap { store.file($0.files[0]) }.filter { !store.isSelected($0) }
        // (A file inside an arriving Safari bundle cannot be picked from another tab either; counted with its bundle.)
        let arrivingKeys = Set(result.files.filter(store.isArriving).map(\.id))
        let arriving = ClutterStore.outermost(arrivingKeys, path: { store.file($0)?.candidate.path }).compactMap(store.file)
        #expect(arriving.count == 2 && arrivingKeys.allSatisfy { !store.selected.contains($0) })
        let keeperBytes = (lockedKeepers + similarKeepers + arriving).reduce(ByteCount(0)) { $0 + $1.candidate.allocatedBytes }
        #expect(store.selectedBytes + keeperBytes == store.listedBytes)
        #expect(store.selectedBytes <= store.listedBytes)
        #expect(store.selectedCount < store.selected.count)
        let plan = await store.plan()
        #expect(plan.estimatedBytes == store.selectedBytes)
        // A plan holding a folder says items, not files.
        #expect(ClutterConfirmSheet.message(plan).hasPrefix("항목 "))
        store.clearSelection()
        store.toggle(try #require(store.largeFiles.first { !ClutterStore.isFolder($0) }))
        #expect(ClutterConfirmSheet.message(await store.plan()).hasPrefix("파일 1개"))
    }

    @Test func outermostKeepsOnlyTheTopOfEachBranch() {
        let paths = ["a": "/U/d/x", "b": "/U/d/x/y.dmg", "c": "/U/d/xy", "d": "/U/d/x/z/w"]
        let kept = ClutterStore.outermost(Set(paths.keys), path: { paths[$0] })
        #expect(kept == ["a", "c"])          // "/U/d/xy" is a sibling, not inside "/U/d/x"
        #expect(ClutterStore.ancestors(of: "/U/d/x") == ["/U/d", "/U"])
        #expect(ClutterStore.outermost(["q"], path: { _ in nil }) == ["q"])
    }

    @Test func projectionTakesSpareHeightOnly() {
        // A short list leaves the panel mostly empty: the projection fills it even in the default window.
        #expect(ClutterReviewView.showsProjection(columnHeight: 606, longestList: 2))
        // A long list keeps its rows in the default window, and shares a tall one.
        #expect(!ClutterReviewView.showsProjection(columnHeight: 606, longestList: 40))
        #expect(ClutterReviewView.showsProjection(columnHeight: 820, longestList: 40))
        // Not measured yet: nothing appears and disappears again.
        #expect(!ClutterReviewView.showsProjection(columnHeight: 0, longestList: 0))
        // The measured header counts: a taller one (the iCloud caption) leaves less room.
        #expect(ClutterReviewView.showsProjection(columnHeight: 606, headerHeight: 74, longestList: 3))
        #expect(!ClutterReviewView.showsProjection(columnHeight: 606, headerHeight: 140, longestList: 3))
    }

    @Test func removingCountsOnlyWhatMovedAndNamesTheItemMovingNow() async throws {
        // The bar never announces a skipped file as moved: "옮김" counts what reached the Trash, the skips apart.
        #expect(ShellBarState.clutterRemovingLead(total: 5, moved: 1, skipped: 1) == "파일 5개 중 1개 옮김 · 1개 건너뜀")
        #expect(ShellBarState.clutterRemovingLead(total: 5, moved: 2, skipped: 0) == "파일 5개 중 2개 옮김")

        // The path line names the item the list marks as moving (the first without a result), not the last finished.
        let world = FakeWorld(sample: .standard, failures: [.partialDisposalFailure])
        let store = await scanned(world)
        #expect(store.movingItem == nil)
        for f in store.largeFiles.prefix(3) { store.toggle(f) }
        let plan = await store.plan()
        let first = try #require(plan.items.first)
        store.remove(plan)
        #expect(store.movingItem == first.id)
        #expect(store.plannedPath(first.id) == first.candidate.path)
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.movingItem == nil)
        #expect(store.movedResults.count + store.failedResults.count == plan.items.count)
    }

    @Test func midRunThePathLineAndTheBarFollowTheList() async throws {
        // Index 1 and 2 of a run stay behind under partialDisposalFailure; the run is held after its first and second
        // item, where the engine's own progress already names the item it finished.
        let world = FakeWorld(sample: .standard, failures: [.partialDisposalFailure])
        let (services, disposal) = scripted(world)
        let store = ClutterStore(services: services, defaults: TestDefaults.suite("clutter"))
        store.startScan()
        await store.awaitTask()
        for f in store.largeFiles.prefix(3) { store.toggle(f) }
        let plan = await store.plan()
        try #require(plan.items.count == 3)
        let paths = plan.items.map(\.candidate.path)
        func movingRow() -> LocationKey? { ClutterRemovingList.window(store).first { $0.state == .moving }?.id }
        disposal.holds.withLock { $0 = [1, 2] }
        store.remove(plan)

        // Before the first result: the first item is moving, and nothing reads as moved.
        #expect(ClutterRemovingView.movingPath(store) == paths[0])
        #expect(movingRow() == plan.items[0].id)
        #expect(ShellBarState.clutterRemovingLead(store) == "파일 3개 중 0개 옮김")

        // The first item reached the Trash and the engine's path still names it; the path line names the second,
        // the row the list marks as moving.
        #expect(await eventually { store.itemResults.count == 1 && store.removingProgress?.completed == 1 })
        #expect(store.removingProgress?.currentPath == paths[0])
        #expect(store.movedResults.map(\.id) == [plan.items[0].id])
        #expect(store.movingItem == plan.items[1].id)
        #expect(ClutterRemovingView.movingPath(store) == paths[1])
        #expect(movingRow() == plan.items[1].id)
        #expect(ShellBarState.clutterRemovingLead(store) == "파일 3개 중 1개 옮김")

        // The second item stayed behind: the bar counts it apart (never as moved), the engine's path names the skipped
        // item, and the path line has moved on to the third.
        disposal.resume()
        #expect(await eventually { store.itemResults.count == 2 && store.removingProgress?.completed == 2 })
        #expect(store.removingProgress?.currentPath == paths[1])
        #expect(store.failedResults.map(\.id) == [plan.items[1].id])
        #expect(ClutterRemovingView.movingPath(store) == paths[2])
        #expect(movingRow() == plan.items[2].id)
        #expect(ShellBarState.clutterRemovingLead(store) == "파일 3개 중 1개 옮김 · 1개 건너뜀")

        disposal.resume()
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(ClutterRemovingView.movingPath(store) == nil)
    }

    @Test func sharedWordsAndNarrowLayouts() {
        // One keeper, one name: the copy that has to stay reads "남겨 둘 사본" in every list; "유지" only while the
        // duplicates list's oldest copy can still be picked.
        #expect(ClutterCopy.pinBadge(keeper: true, lastCopy: true)?.text == "남겨 둘 사본")
        #expect(ClutterCopy.pinBadge(keeper: false, lastCopy: true)?.text == "남겨 둘 사본")
        #expect(ClutterCopy.pinBadge(keeper: true, lastCopy: false)?.text == "유지")
        #expect(ClutterCopy.pinBadge(keeper: false, lastCopy: false) == nil)
        // Tile details: the full line, and the short one a compact tile falls back to.
        #expect(ClutterCopy.tileDetail(.duplicates, count: 2, copies: 2, selected: 0) == "그룹 2개 · 복사본 2개")
        #expect(ClutterCopy.tileDetail(.duplicates, count: 2, copies: 2, selected: 0, short: true) == "복사본 2개")
        #expect(ClutterCopy.tileDetail(.duplicates, count: 2, copies: 2, selected: 1, short: true) == "2개 중 1개 선택")
        #expect(ClutterCopy.tileDetail(.large, count: 14, copies: 0, selected: 3) == "파일 14개 · 3개 선택")
        #expect(ClutterCopy.tileDetail(.large, count: 14, copies: 0, selected: 3, short: true) == "14개 중 3개 선택")
        #expect(ClutterCopy.tileDetail(.downloads, count: 0, copies: 0, selected: 0, short: true) == "받은 항목 없음")
        // Five tiles go compact in the 900 pt window's row (about 616 pt) and the default window's (about 896 pt);
        // a row wide enough for five full tiles keeps the full anatomy.
        #expect(!ClutterReviewView.compactTiles(rowWidth: 980))
        #expect(ClutterReviewView.compactTiles(rowWidth: 896))
        #expect(ClutterReviewView.compactTiles(rowWidth: 616))
        // A compact tile in the 900 pt window still holds its longest title and a scaled numeral inside its padding.
        #expect(ClutterReviewView.tileInnerWidth(rowWidth: 616) >= ClutterLayout.tabTileTitleMin)
        #expect(!ClutterReviewView.compactTiles(rowWidth: 0))
        // The idle side column goes under the hero in the 900 pt window's column, not in the default window's.
        #expect(!ClutterIdleView.stacks(width: 960))
        #expect(ClutterIdleView.stacks(width: 672))
        #expect(!ClutterIdleView.stacks(width: 0))
        // The downloads table's date column names what its cells show (when each item arrived).
        #expect(ClutterReviewView.dateTitle(.downloads) == "받은 날")
        #expect(ClutterReviewView.dateTitle(.large) == "수정일")
        #expect(ClutterReviewView.dateTitle(.old) == "수정일")
        // Each running stage says its own verb, not the default "찾는 중".
        #expect(ClutterScanStage.walkWord == "살펴보는 중")
        #expect(ClutterScanStage.hashWord == "확인하는 중")
    }
}
