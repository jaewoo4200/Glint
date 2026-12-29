import Foundation
import GlintCore
import GlintFakes
import Observation
@testable import GlintFeatures
import Testing

/// 점검 store over the fake world: scan → per-area tiles, inclusion → plan, run → done report.
@Suite struct CheckupStoreTests {
    typealias Area = CheckupStore.Area

    struct Harness {
        let world: FakeWorld
        let services: Services
        let cleanup: CleanupStore
        let clutter: ClutterStore
        let applications: ApplicationsStore
        let performance: PerformanceStore
        let store: CheckupStore

        /// `trashInRecommended`: the setting that puts emptying the Trash into the smart selection (opt-in).
        /// `configure`: swaps fake services before the stores see them (the gated wrappers below).
        /// `disposalTime`: the store times its scans and runs with the fake world's clock (`world.advance`), not the
        /// Mac's, and every disposal moves that clock on by this much.
        init(failures: FakeFailures = [], trashInRecommended: Bool = false, disposalTime: Duration? = nil,
             configure: (inout Services) -> Void = { _ in }) {
            let world = FakeWorld(sample: .standard, failures: failures)
            self.world = world
            var services = Services.fake(timing: .instant, world: world)
            if let disposalTime { services.disposal = ClockedDisposal(base: services.disposal, world: world, step: disposalTime) }
            configure(&services)
            self.services = services
            let defaults = TestDefaults.advanced("smartcare")
            cleanup = CleanupStore(services: services, defaults: defaults)
            cleanup.includeTrashInRecommended = trashInRecommended
            clutter = ClutterStore(services: services, defaults: defaults)
            applications = ApplicationsStore(services: services, defaults: defaults)
            performance = PerformanceStore(services: services)
            store = CheckupStore(services: services, cleanup: cleanup, clutter: clutter, applications: applications,
                                 performance: performance, now: disposalTime == nil ? Date.init : { world.now })
        }

        func scanned() async -> Harness {
            store.scan()
            await store.awaitTask()
            return self
        }

        /// Smart-selected bytes of the Cleanup results in the given catalog groups.
        func smartBytes(_ groups: Set<String>) -> ByteCount {
            cleanup.rows.filter { groups.contains($0.group) }.reduce(0) { $0 + ($1.result?.smartSelectedBytes ?? 0) }
        }
    }

    /// Holds a dry run until the test opens it (no sleeping: the continuation resumes exactly on `open()`).
    final class Gate {
        private var isOpen = false
        private var waiters: [CheckedContinuation<Void, Never>] = []

        func wait() async {
            guard !isOpen else { return }
            await withCheckedContinuation { waiters.append($0) }
        }

        func open() {
            isOpen = true
            for waiter in waiters { waiter.resume() }
            waiters = []
        }
    }

    /// Polls `condition` until it holds (true) or about five seconds pass (false). The stages under test hop between
    /// the main actor and the fakes' producer tasks, so a fixed number of yields is not enough.
    func eventually(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<5_000 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return condition()
    }

    /// Waits until `condition` holds, waking only when an observable property it reads changes: no polling, no
    /// time budget, so a busy machine only makes it wait longer, never fail. `condition` must read @Observable state
    /// only (the store's and the module stores'); the test's time limit catches a condition that never comes true.
    func until(_ condition: @escaping () -> Bool) async {
        while !condition() {
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking { _ = condition() } onChange: { continuation.resume() }
            }
        }
    }

    @Test func theClutterSegmentMovesWithThePicturesCompared() {
        func comparing(_ done: Int, of total: Int) -> Double {
            CheckupStore.clutterProgress(ClutterProgress(phase: .comparingImages, filesSeen: 100, largeFound: 0, oldFound: 0,
                                                         duplicateCandidates: 0, imageCandidates: total, imagesCompared: done))
        }
        let hashingEnd = CheckupStore.clutterProgress(ClutterProgress(phase: .hashing, filesSeen: 100, largeFound: 0,
                                                                      oldFound: 0, duplicateCandidates: 10_000))
        let done = CheckupStore.clutterProgress(ClutterProgress(phase: .done, filesSeen: 100, largeFound: 0, oldFound: 0,
                                                                duplicateCandidates: 0))

        #expect(comparing(0, of: 200) < comparing(100, of: 200))
        #expect(comparing(100, of: 200) < comparing(200, of: 200))
        #expect(comparing(0, of: 200) >= hashingEnd)
        #expect(comparing(200, of: 200) <= done)
        #expect(comparing(0, of: 0) == comparing(0, of: 1))   // no candidates yet: never a division by zero
    }

    @Test func startsIdleWithEveryStageWaiting() {
        let h = Harness()
        #expect(h.store.phase == .idle)
        #expect(h.store.tiles.map(\.id) == Area.allCases)
        #expect(h.store.tiles.allSatisfy { $0.state == .waiting && $0.progress == 0 })
        #expect(h.store.isIncluded(.systemJunk) && h.store.isIncluded(.devCaches) && h.store.isIncluded(.trash))
        #expect(!h.store.isIncluded(.clutter))
    }

    @Test func scanSplitsTheSmartSelectionByArea() async {
        let h = await Harness().scanned()
        let store = h.store
        #expect(store.phase == .results)
        #expect(h.cleanup.phase == .results)
        #expect(h.clutter.result != nil)

        // Tile sizes are CleanupStore.smartSelectedBytes split by catalog group.
        #expect(store.bytes(.systemJunk) == h.smartBytes([GlintJunkCatalog.Group.userJunk, GlintJunkCatalog.Group.developer]))
        #expect(store.bytes(.devCaches) == h.smartBytes([GlintJunkCatalog.Group.devCaches]))
        #expect(store.bytes(.trash) == h.smartBytes([GlintJunkCatalog.Group.trash, GlintJunkCatalog.Group.appData]))
        let runnable = Area.allCases.filter { !$0.reviewOnly }.reduce(0) { $0 + store.bytes($1) }
        #expect(runnable == h.cleanup.smartSelectedBytes)
        #expect(store.reclaimableBytes == h.cleanup.smartSelectedBytes)
        #expect(store.runnableBytes == h.cleanup.smartSelectedBytes)
        #expect(store.runnableCount == h.cleanup.selectedCount)
        #expect(store.bytes(.systemJunk) > 0 && store.bytes(.devCaches) > 0)

        // The review-only area shows what was found but is excluded and selects nothing.
        let r = h.clutter.result!
        #expect(store.bytes(.clutter) == r.foundBytes)
        #expect(store.count(.clutter) == r.foundCount)
        #expect(h.clutter.selectedCount == 0)
        #expect(store.includedAreaCount == 3)

        // Every stage finished: the ring is closed and the list agrees.
        #expect(store.finishedStageCount == Area.allCases.count)
        #expect(store.scanFraction == 1)
        for tile in store.tiles {
            switch tile.state {
            case .found(let bytes, let count): #expect((bytes > 0 || tile.id == .performance) && count > 0)
            default: Issue.record("\(tile.id) did not finish: \(tile.state)")
            }
        }
        #expect(store.scanDuration != nil)

        // The checkup writes its own summary next to the module summaries: what its scans found (see below), the number
        // "찾음" names on every 점검 surface (the menu bar's progress), never the "확보 가능" selection.
        let summary = store.lastScans.first { $0.module == .checkup }
        #expect(summary?.totalBytes == h.cleanup.totalBytes + r.foundBytes + h.applications.leftoversBytes)
        #expect(summary?.itemCount == h.cleanup.totalItems + r.foundCount + h.applications.leftovers.flatMap(\.resources).count + h.performance.attentionCount)
        #expect(summary?.totalBytes == store.totalFoundBytes)
        #expect(summary?.itemCount == store.totalFoundCount)
        let saved = (try? await h.services.lastScans.load()) ?? []
        #expect(saved.filter { $0.module == .checkup }.count == 1)
    }

    /// The "지난 점검" history and 기록 put every module's last-scans summary on one "찾은 용량" scale, so the checkup
    /// records the same kind of number as the module scans it ran: everything they found (정리's found total plus
    /// 잡동사니's), never its smart selection, which drew the checkup smaller than the 정리 scan inside it.
    @Test func theCheckupSummaryRecordsWhatItsModuleScansRecord() async throws {
        let h = await Harness().scanned()
        let saved = (try? await h.services.lastScans.load()) ?? []
        let checkup = try #require(saved.first { $0.module == .checkup })
        let cleanup = try #require(saved.first { $0.module == .cleanup })
        let clutter = try #require(saved.first { $0.module == .clutter })
        #expect(checkup.totalBytes == cleanup.totalBytes + clutter.totalBytes + h.applications.leftoversBytes)
        #expect(checkup.itemCount == cleanup.itemCount + clutter.itemCount + h.applications.leftovers.flatMap(\.resources).count + h.performance.attentionCount)
        // Never the selection: the scan found more than it preselects, and the checkup is never drawn below 정리.
        #expect(checkup.totalBytes > h.store.reclaimableBytes)
        #expect(checkup.totalBytes >= cleanup.totalBytes)
    }

    /// Between two stages, the one whose turn it is scans from the update that settled the one before, before its
    /// module store reports anything for it: its row says "찾는 중" while the ring's comet and the title move to it, so
    /// no moment shows the title on a stage whose row still says "대기", nor no stage at all between two (§10.9, §7).
    /// 정리 is held after every category it reports (the fakes report the next one at once otherwise), so each check
    /// below is exactly such a moment; after its last one, 정리's scan has not returned yet and 잡동사니 is already on.
    /// With 시스템 캐시 · 로그 switched on, 정리 reads them after its last stage: no stage is underway until they report.
    @Test(.timeLimit(.minutes(1)))
    func theNextStageScansFromTheMomentTheOneBeforeSettles() async throws {
        for systemCategories in [false, true] {
            var gates: [String: Gate] = [:]
            let h = Harness {
                gates = Dictionary(uniqueKeysWithValues: $0.junk.catalog.map { ($0.id, Gate()) })
                $0.junk = PausingJunkScanner(base: $0.junk, gates: gates)
            }
            let tail: Set<String> = ["systemCaches", "systemLogs"]
            if systemCategories { h.cleanup.disabledCategories.subtract(tail) }
            let store = h.store
            func settled(_ area: Area) -> Bool {
                switch store.state(of: area) {
                case .waiting, .scanning: false
                case .found, .clean, .failed, .stopped: true
                }
            }

            store.scan()
            // The first stage begins with the scan itself; the rest wait.
            #expect(store.scanningArea == .systemJunk)
            #expect(Area.allCases.dropFirst().allSatisfy { store.state(of: $0) == .waiting })
            await until { h.cleanup.phase == .scanning }
            #expect(h.cleanup.phase == .scanning)

            // Every category the scan reads, in its order (the areas' categories, then any no stage shows).
            let ids = h.cleanup.rows.map(\.id)
            #expect(ids.contains { tail.contains($0) } == systemCategories)
            var underway: [Area] = []
            var sawTail = false
            for id in ids {
                let gate = try #require(gates[id])
                await until { h.cleanup.row(id)?.result != nil }
                if let area = store.scanningArea {
                    // One stage is underway, the first that has not settled: the ones before are done, the rest wait.
                    let index = try #require(Area.allCases.firstIndex(of: area))
                    #expect(Area.allCases.filter { store.state(of: $0) == .scanning } == [area])
                    #expect(Area.allCases[..<index].allSatisfy(settled))
                    #expect(Area.allCases[(index + 1)...].allSatisfy { store.state(of: $0) == .waiting })
                    if underway.last != area { underway.append(area) }
                } else {
                    // 정리 reads what no stage shows: all its stages have settled, 잡동사니 waits for its turn.
                    #expect(Area.allCases.filter { $0.module == .cleanup }.allSatisfy(settled))
                    #expect(store.state(of: .clutter) == .waiting)
                    sawTail = true
                }
                gate.open()
            }
            // Every stage was underway in turn, 잡동사니 included before 정리's scan returned.
            #expect(underway == Area.allCases.filter { $0.module == .cleanup || $0.module == .clutter })
            #expect(!sawTail) // System caches/logs belong to the first stage, never an invisible tail.

            await store.awaitTask()
            #expect(store.phase == .results)
            #expect(store.scanningArea == nil)
            #expect(Area.allCases.allSatisfy(settled))
        }
    }

    @Test func excludingAnAreaDeselectsItsCategoriesAndRunsFewerItems() async {
        let h = await Harness().scanned()
        let store = h.store
        let all = await store.plan()
        #expect(all.itemCount == h.cleanup.selectedCount)
        #expect(all.estimatedBytes == store.runnableBytes)
        #expect(all.areas.map(\.id) == [.systemJunk, .devCaches, .trash])

        let devBytes = store.bytes(.devCaches)
        let devCount = store.count(.devCaches)
        store.setIncluded(.devCaches, false)
        #expect(!store.isIncluded(.devCaches))
        #expect(h.cleanup.rows.filter { $0.group == GlintJunkCatalog.Group.devCaches }.allSatisfy { $0.selectedCount == 0 })
        // The excluded tile still shows what it would free; the run total drops by exactly that.
        #expect(store.bytes(.devCaches) == devBytes)
        #expect(store.runnableBytes == all.estimatedBytes - devBytes)
        #expect(store.includedAreaCount == 2)
        #expect(store.reclaimableBytes == h.cleanup.smartSelectedBytes)

        let fewer = await store.plan()
        #expect(fewer.itemCount == all.itemCount - devCount)
        #expect(fewer.estimatedBytes == store.runnableBytes)
        #expect(!fewer.areas.contains { $0.id == .devCaches })

        store.run(fewer)
        await store.awaitTask()
        #expect(store.phase == .done)
        let report = store.report!
        #expect(report.cleanedCount == fewer.itemCount)
        #expect(!report.areas.contains { $0.id == .devCaches })
        // The excluded caches are untouched and offered next.
        #expect(h.smartBytes([GlintJunkCatalog.Group.devCaches]) == devBytes)
        #expect(store.suggestions.contains(.devCaches))
        #expect(store.suggestions.contains(.clutter))

        // Including it again restores its smart selection.
        let h2 = await Harness().scanned()
        h2.store.setIncluded(.devCaches, false)
        h2.store.setIncluded(.devCaches, true)
        #expect(h2.store.bytes(.devCaches) == h2.smartBytes([GlintJunkCatalog.Group.devCaches]))
        #expect(h2.store.runnableBytes == h2.cleanup.smartSelectedBytes)
    }

    @Test func doneReportMatchesThePlanAndTheEngine() async {
        let h = await Harness().scanned()
        let store = h.store
        let plan = await store.plan()
        #expect(plan.permanentCount + plan.trashCount == plan.itemCount)
        #expect(plan.permanentBytes + plan.trashBytes == plan.estimatedBytes)
        #expect(plan.trashCount > 0)   // mail attachments go to the Trash

        let before = (try? await h.services.volumes.usage(for: URL(filePath: "/")))?.free
        store.run(plan, diskFreeBefore: before)
        await store.awaitTask()
        #expect(store.phase == .done)
        let report = store.report!
        let engine = h.cleanup.report!
        #expect(report.cleanedCount == plan.itemCount)
        #expect(report.skippedCount == 0)
        #expect(report.failures.isEmpty)
        #expect(report.freedBytes == engine.freedBytes)
        #expect(report.trashedBytes == engine.trashedBytes)
        #expect(report.cleanedBytes == plan.estimatedBytes)
        #expect(report.areas.map(\.id) == [.systemJunk, .devCaches, .trash])
        #expect(report.areas.reduce(0) { $0 + $1.cleanedCount } == plan.itemCount)
        #expect(report.areas.first { $0.id == .trash }?.trashedCount == plan.trashCount)
        #expect(store.runTotals.freedBytes == engine.freedBytes)

        // Free space before → after: the disk really changed by what was unlinked.
        let after = (try? await h.services.volumes.usage(for: URL(filePath: "/")))?.free
        store.recordDiskFreeAfter(after)
        #expect(store.report?.diskFreeBefore == before)
        #expect(store.report?.diskFreeAfter == after)
        if let before, let after { #expect(after - before == engine.freedBytes) }

        // The default plan leaves the Trash itself alone, so the footer speaks of rebuilt caches, not an emptied Trash.
        #expect(report.emptiedTrashCount == 0)
        #expect(store.undoExplanation(report).contains("캐시와 로그는 바로 지웠고"))
        #expect(!store.undoExplanation(report).contains("휴지통을 비워서"))

        // Nothing reclaimable is left in the areas that ran; the review-only area is the next thing to do.
        #expect(store.reclaimableBytes == 0)
        #expect(store.suggestions == [.clutter, .applications, .performance])

        await store.revealDeletionLog()
        #expect(h.world.calls.contains(.revealInFinder([store.deletionLogURL])))
        #expect(store.deletionLogURL.deletingLastPathComponent() == AppPaths.deletionLogDirectory)

        store.startOver()
        #expect(store.phase == .idle)
        #expect(store.report == nil)
        #expect(h.cleanup.phase == .idle)
    }

    /// The plan walks the Cleanup selection in tile order (area, then catalog category, then the scan's order), never
    /// in the order of CleanupStore's results dictionary, which Swift reseeds on every launch. The fakes inject
    /// `.partialDisposalFailure` by plan position (items 1 and 2) and run tool rows (simulator devices) before that
    /// check, so the old dictionary order failed 0, 1 or 2 items depending on the process.
    @Test func plansWalkTheSelectionInTileOrder() async {
        let h = await Harness().scanned()
        let store = h.store
        let plan = await store.plan()
        let expected = Area.allCases.filter { !$0.reviewOnly }.flatMap { area in
            store.categoryRows(area).flatMap { h.cleanup.items(in: $0.id).filter(h.cleanup.isSelected).map(\.id) }
        }
        #expect(plan.cleanup?.items.map(\.id) == expected)
        #expect(expected.count == h.cleanup.selectedCount)
        let areaOrder = plan.cleanup?.items.compactMap { item -> Int? in
            guard case .junk(let category) = item.candidate.origin,
                  let group = h.cleanup.definition(category)?.group, let area = Area.containing(group: group) else { return nil }
            return Area.allCases.firstIndex(of: area)
        } ?? []
        #expect(areaOrder.count == plan.itemCount)
        #expect(areaOrder == areaOrder.sorted())
        // The same selection plans the same sequence again (the sheet and the run agree).
        let again = await store.plan()
        #expect(again.cleanup?.items.map(\.id) == plan.cleanup?.items.map(\.id))
    }

    @Test func failuresAreNamedAndRetryThroughANewPlan() async {
        let h = await Harness(failures: .partialDisposalFailure).scanned()
        let store = h.store
        let plan = await store.plan()
        // The injected failures land on plan items 1 and 2: both are file rows (not tool rows) in tile order.
        let injected = Array((plan.cleanup?.items ?? []).dropFirst().prefix(2))
        #expect(injected.count == 2)
        #expect(injected.allSatisfy { if case .tool = $0.method { false } else { true } })
        store.run(plan)
        await store.awaitTask()
        let report = store.report!
        #expect(report.failures.count == 2)
        #expect(report.skippedCount == 2)
        #expect(report.cleanedCount == plan.itemCount - 2)
        #expect(Set(report.failures.map(\.id)) == Set(injected.map(\.id)))
        #expect(report.failures.allSatisfy { $0.canRetry && !$0.name.isEmpty })
        #expect(report.failures.allSatisfy { !store.failureReason($0).isEmpty })
        #expect(store.reclaimableBytes > 0)   // what failed is still there

        h.world.setFailures([])
        let retry = await store.retryPlan(report.failures.map(\.id))
        #expect(retry.isRetry)
        #expect(retry.itemCount == 2)
        store.run(retry)
        await store.awaitTask()
        let merged = store.report!
        #expect(merged.failures.isEmpty)
        #expect(merged.skippedCount == 0)
        #expect(merged.cleanedCount == plan.itemCount)
    }

    /// The done screen's time is the time spent running: after a retry, the first run plus the retry, never the time
    /// the user spent on the done screen and in the retry's sheet between them (§12.2).
    @Test func aRetryAddsItsOwnRunTimeOnly() async throws {
        // Every disposal takes two seconds on the fake clock; nothing here reads the Mac's.
        let h = await Harness(failures: .partialDisposalFailure, disposalTime: .seconds(2)).scanned()
        let store = h.store
        store.run(await store.plan())
        await store.awaitTask()
        let first = try #require(store.report)
        #expect(first.duration > 0 && first.duration == store.runElapsed)

        // The user reads the done screen for ten minutes before pressing 다시 시도.
        h.world.advance(by: .seconds(600))
        h.world.setFailures([])
        let retry = await store.retryPlan(first.failures.map(\.id))
        let started = h.world.now
        store.run(retry)
        await store.awaitTask()
        let retryTime = h.world.now.timeIntervalSince(started)
        let merged = try #require(store.report)
        #expect(retryTime > 0)
        #expect(merged.duration > first.duration)
        #expect(merged.duration <= first.duration + retryTime + 0.001)
        #expect(merged.duration < 600)
        #expect(merged.finishedAt > first.finishedAt)

        // A new run starts the clock again.
        store.startOver()
        #expect(store.runElapsed == 0)
    }

    /// Emptying a Trash cannot be undone: the sheet's confirm goes red and drops Return (`CheckupPlan.emptiesTrash`,
    /// DESIGN.md §10.12, the same rule as 정리's sheet). The default plan runs the 휴지통 area (mail attachments go to
    /// the Trash) but not the Trash itself, whose rows are opt-in, so it stays plain; ticking the Trash rows (정리's
    /// review) or the 추천 opt-in makes a 점검 plan empty it, and the done copy then says the Trash was emptied.
    @Test func aPlanThatEmptiesTheTrashIsDestructive() async {
        let h = await Harness().scanned()
        let store = h.store
        let plain = await store.plan()
        #expect(plain.areas.contains { $0.id == .trash })
        #expect(!plain.emptiesTrash)
        #expect(plain.emptyTrashCount == 0 && plain.emptyTrashBytes == 0)

        let trashRows = h.cleanup.rows.filter { $0.group == GlintJunkCatalog.Group.trash }
        let trashItems = trashRows.flatMap { h.cleanup.items(in: $0.id) }
        #expect(!trashItems.isEmpty)
        for row in trashRows { h.cleanup.setCategory(row.id, selected: true) }
        let emptying = await store.plan()
        #expect(emptying.emptiesTrash)
        #expect(emptying.emptyTrashCount == trashItems.count)
        #expect(emptying.emptyTrashBytes == trashItems.reduce(0) { $0 + $1.candidate.allocatedBytes })
        #expect(emptying.permanentCount == plain.permanentCount + trashItems.count)
        #expect(emptying.trashCount == plain.trashCount)   // the area's app data still goes to the Trash

        store.run(emptying)
        await store.awaitTask()
        let report = store.report!
        #expect(report.failures.isEmpty)
        #expect(report.emptiedTrashCount == trashItems.count)
        #expect(store.undoExplanation(report).contains("휴지통을 비워서 그 안의 \(trashItems.count)개는 영구히 지웠어요."))

        // With the opt-in on, a default 점검 (nothing ticked by hand) already empties the Trash.
        let optedIn = await Harness(trashInRecommended: true).scanned()
        let recommended = await optedIn.store.plan()
        #expect(recommended.emptiesTrash)
        #expect(recommended.emptyTrashCount > 0)
    }

    /// A retry plans its items in tile order too, whatever order the ids come in (the done screen lists failures by
    /// area and path): one item of every Cleanup category, handed in reversed. Planning them in CleanupStore's
    /// results-dictionary order instead (reseeded per process) matches the tile order with odds of 1 in n! for n
    /// categories, so a reversion fails this every run, not one run in two.
    @Test func retryPlansInTileOrderWhateverTheIDOrder() async {
        let h = await Harness().scanned()
        let store = h.store
        let tileOrder = Area.allCases.filter { !$0.reviewOnly }.flatMap { area in
            store.categoryRows(area).compactMap { h.cleanup.items(in: $0.id).first?.id }
        }
        #expect(tileOrder.count >= 6)
        let retry = await store.retryPlan(tileOrder.reversed())
        #expect(retry.isRetry)
        let planned = (retry.cleanup?.items.map(\.id) ?? []) + (retry.cleanup?.refused.map(\.candidateID) ?? [])
            + (retry.cleanup?.needsAdmin.map(\.id) ?? [])
        #expect(Set(planned) == Set(tileOrder))
        #expect(retry.cleanup?.items.map(\.id) == tileOrder.filter { id in retry.cleanup?.items.contains { $0.id == id } == true })
    }

    @Test func runRequestPlansOnceAndHoldsTheTilesUntilTheSheet() async {
        let h = await Harness().scanned()
        let store = h.store
        #expect(store.dryRunsStarted == 0)
        store.requestPlan()
        #expect(store.isPlanning)          // the bar shows "준비 중", busy
        store.requestPlan()                // a double click starts no second dry run
        store.requestRetry([])             // nor does any other request while one is out
        #expect(store.dryRunsStarted == 1)
        store.setIncluded(.trash, false)   // the tiles hold: the sheet shows what the screen shows
        #expect(store.isIncluded(.trash))
        await store.awaitPlanning()
        #expect(!store.isPlanning)
        #expect(store.dryRunsStarted == 1)
        let plan = store.pendingPlan
        #expect(plan?.itemCount == h.cleanup.selectedCount)
        #expect(plan?.estimatedBytes == store.runnableBytes)
        #expect(plan?.areas.contains { $0.id == .trash } == true)

        store.requestPlan()                // the sheet is up: nothing new either
        #expect(!store.isPlanning)
        #expect(store.dryRunsStarted == 1)
        #expect(store.pendingPlan == plan)

        store.pendingPlan = nil            // 취소: the toggles work again
        store.setIncluded(.trash, false)
        #expect(!store.isIncluded(.trash))
    }

    @Test func aDryRunThatOutlivesItsScreenIsDropped() async {
        let h = await Harness().scanned()
        let store = h.store
        // 다시 스캔 while "준비 중": the old scan's selection is still there when the dry run finishes, so its plan is not
        // empty; only the screen check keeps it out of a sheet over the new scan (confirming that sheet would dispose
        // of the old plan's items).
        store.requestPlan()
        store.scan()
        #expect(!store.isPlanning)         // the old dry run does not hold the new screen's bar
        await store.awaitPlanning()
        #expect(store.pendingPlan == nil)
        #expect(!store.isPlanning)
        await store.awaitTask()
        #expect(store.phase == .results)

        // The new results screen plans normally.
        store.requestPlan()
        #expect(store.isPlanning)
        await store.awaitPlanning()
        #expect(store.pendingPlan?.estimatedBytes == store.runnableBytes)
        #expect(store.pendingPlan?.isEmpty == false)

        // A scan started from the menu bar while the sheet is up takes the sheet away with the old results.
        store.scan()
        #expect(store.pendingPlan == nil)
        await store.awaitTask()

        // 완료 while "준비 중": the bar is free at once and nothing comes up over the idle screen. (startOver also
        // empties the module selections, so this plan comes back empty: the screen check is the scan case above.)
        store.requestPlan()
        store.startOver()
        #expect(!store.isPlanning)
        await store.awaitPlanning()
        #expect(store.pendingPlan == nil)
        #expect(store.phase == .idle)
    }

    @Test func startOverTakesTheSheetAway() async {
        let h = await Harness().scanned()
        let store = h.store
        store.requestPlan()
        await store.awaitPlanning()
        #expect(store.pendingPlan?.isEmpty == false)
        store.startOver()                  // 완료 / a module reset while the sheet is up
        #expect(store.pendingPlan == nil)
        #expect(store.phase == .idle)
    }

    /// "검토" while "준비 중": the review may change the selection the dry run was planning, so no sheet may pop up
    /// over 점검 on the way back. Leaving the screen with the sheet up takes it away too.
    @Test func leavingForAReviewAbandonsTheDryRun() async {
        let h = await Harness().scanned()
        let store = h.store
        store.requestPlan()
        #expect(store.isPlanning)
        #expect(store.openReview(.devCaches) == .cleanup)
        #expect(!store.isPlanning)          // the bar and the toggles are free at once
        store.setIncluded(.trash, false)
        #expect(!store.isIncluded(.trash))
        await store.awaitPlanning()
        #expect(store.pendingPlan == nil)   // the abandoned plan never reaches a sheet

        store.requestPlan()
        _ = store.openFullReview()
        await store.awaitPlanning()
        #expect(store.pendingPlan == nil)
        #expect(store.dryRunsStarted == 2)

        store.requestPlan()                 // the sheet is up, then the screen goes (sidebar, menu bar)
        await store.awaitPlanning()
        #expect(store.pendingPlan != nil)
        store.abandonPlanning()
        #expect(store.pendingPlan == nil)
        #expect(!store.isPlanning)
    }

    /// A dry run the user cannot see any more (its screen moved on) must not free the bar of the newer request
    /// that is still out, nor put up a sheet. The fakes never suspend, so both dry runs wait on gates here.
    @Test func anOlderDryRunNeverTakesTheNewerRequestsState() async {
        let h = await Harness().scanned()
        let store = h.store
        let first = Gate(), second = Gate()
        let old = store.startPlanning { s in await first.wait(); return await s.plan() }
        #expect(old != nil)
        store.scan()                       // 다시 스캔: a new results screen while the first dry run is out
        await store.awaitTask()
        #expect(store.phase == .results)
        #expect(!store.isPlanning)
        let new = store.startPlanning { s in await second.wait(); return await s.plan() }
        #expect(new != nil)
        #expect(store.dryRunsStarted == 2)
        #expect(store.isPlanning)

        first.open()
        await old?.value
        #expect(store.isPlanning)          // still the newer request's "준비 중"
        #expect(store.pendingPlan == nil)

        second.open()
        await new?.value
        #expect(!store.isPlanning)
        #expect(store.pendingPlan?.estimatedBytes == store.runnableBytes)
    }

    @Test func idleCopyNamesExactlyTheStagesTheScanRuns() {
        // The trust rule (DESIGN.md §12.2): the idle screen and the hero hint list the four stages the scan visits and
        // promise no area it never looks at.
        #expect(CheckupCopy.scopeList == "시스템 · Xcode 정크, 개발자 캐시, 휴지통 · 메일 · 백업, 잡동사니, 앱 잔여 파일, 성능")
        #expect(Area.allCases.allSatisfy { !$0.scopeDetail.isEmpty })
        #expect(CheckupCopy.heroHint.hasPrefix(CheckupCopy.scopeList))
        let copy = [CheckupCopy.heroHint] + Area.allCases.flatMap { [$0.title, $0.scopeDetail, $0.scanTitle] }
        for promise in ["성능", "로그인 항목", "설치 파일"] {
            #expect(copy.contains { $0.contains(promise) }, "\(promise)")
        }
        #expect(CheckupCopy.doneAnnouncement(cleaned: 0, skipped: 2).hasSuffix("2개는 건너뛰었어요."))
        #expect(CheckupCopy.resultsAnnouncement(runnable: 0) == "스캔이 끝났어요. 실행할 항목이 없어요.")
    }

    /// One name on two screens is one number (DESIGN.md §12.2): an area that shares a title or a symbol with a 정리
    /// group must be exactly that group, so "검토" never lands on a same-named row with a different size.
    @Test func anAreaNamedLikeACleanupGroupIsExactlyThatGroup() {
        let groups = Set(Area.allCases.flatMap(\.groups))
        for area in Area.allCases {
            for group in groups where CleanupCopy.groupTitle(group) == area.title || CleanupCopy.groupSymbol(group) == area.symbol {
                #expect(area.groups == [group], "\(area) reads as 정리's \(group)")
            }
        }
        #expect(Area.devCaches.title == CleanupCopy.groupTitle(GlintJunkCatalog.Group.devCaches))
        #expect(Area.devCaches.symbol == CleanupCopy.groupSymbol(GlintJunkCatalog.Group.devCaches))
    }

    /// The §12.1 date style the other modules print, Korean whatever the system language.
    @Test func datesUseTheKoreanDateStyle() throws {
        let date = try #require(Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 21, hour: 21, minute: 42)))
        #expect(CheckupCopy.date(date) == "2026. 10. 21.")
        #expect(CheckupCopy.dateTime(date) == "2026. 10. 21. 오후 9:42")
        #expect(CheckupCopy.count(12_345) == "12,345")
    }

    /// The audit path gives way a whole folder at a time (§13: 머리 생략, never inside a name): the file name and the
    /// folders next to it are always kept.
    @Test func auditPathShortensAtFolderBoundaries() {
        let forms = CheckupCopy.pathForms("~/Library/Application Support/com.jaewoolee.Glint/Logs/deletions-2026-11.jsonl")
        #expect(forms == [
            "~/Library/Application Support/com.jaewoolee.Glint/Logs/deletions-2026-11.jsonl",
            "~/…/Application Support/com.jaewoolee.Glint/Logs/deletions-2026-11.jsonl",
            "~/…/com.jaewoolee.Glint/Logs/deletions-2026-11.jsonl",
            "~/…/Logs/deletions-2026-11.jsonl",
            "~/…/deletions-2026-11.jsonl",
        ])
        #expect(forms.allSatisfy { $0.hasSuffix("/deletions-2026-11.jsonl") })
        #expect(CheckupCopy.pathForms("/var/log") == ["/var/log", "/…/log"])
        #expect(CheckupCopy.pathForms("~/a") == ["~/a"])
    }

    /// A disposal is exclusive: every module store cancels its running task when it is asked to scan, start over or
    /// clean, and a run cancelled half way skips the rest and loses its report. While 정리 cleans (started on its own
    /// screen), the menu bar's 점검 시작, 다시 스캔, 실행 and the dry run leave it alone; 완료 resets only 점검.
    @Test func aCheckupNeverCancelsACleanupRunUnderway() async throws {
        let h = await Harness().scanned()
        let store = h.store
        let plan = await store.plan()
        let cleanupPlan = try #require(plan.cleanup)
        h.cleanup.clean(cleanupPlan)              // 정리's sheet confirmed
        #expect(store.runningModule == .cleanup)
        #expect(!store.canDriveModules)

        store.scan()
        #expect(store.phase == .results)          // refused: nothing reset, nothing cancelled
        store.requestPlan()
        #expect(!store.isPlanning)
        #expect(store.dryRunsStarted == 0)
        store.run(plan)
        #expect(store.phase == .results)
        #expect(store.activePlan == nil)
        store.startOver()
        #expect(store.phase == .idle)             // 점검 itself goes back to idle
        #expect(h.cleanup.phase == .cleaning)     // the run it does not own keeps going

        await h.cleanup.awaitTask()
        #expect(h.cleanup.phase == .done)
        let report = try #require(h.cleanup.report)
        #expect(Set(report.results.map(\.id)) == Set(cleanupPlan.items.map(\.id)))
        #expect(report.results.allSatisfy { $0.outcome == .removed || $0.outcome == .trashed })
        #expect(store.runningModule == nil)

        // Once it has finished, a checkup starts again.
        store.scan()
        #expect(store.phase == .scanning)
        await store.awaitTask()
        #expect(store.phase == .results)
    }

    /// The same for 잡동사니: a checkup run whose plan has a clutter part waits for a removal started on 잡동사니's
    /// screen (`ClutterStore.remove` cancels the running removal first), then runs as planned.
    @Test func aCheckupRunNeverCancelsAClutterRemovalUnderway() async throws {
        let h = await Harness().scanned()
        let store = h.store
        let files = try #require(h.clutter.result?.files)
        #expect(files.count >= 2)
        store.setIncluded(.clutter, true)
        h.clutter.setSelected(files[0], true)
        let checkup = await store.plan()
        #expect(checkup.clutter?.items.map(\.id) == [files[0].id])

        h.clutter.clearSelection()
        h.clutter.setSelected(files[1], true)
        let removal = await h.clutter.plan()
        h.clutter.remove(removal)                 // 잡동사니's sheet confirmed
        #expect(store.runningModule == .clutter)

        store.run(checkup)                        // a 점검 sheet confirmed meanwhile: refused
        #expect(store.phase == .results)
        #expect(h.cleanup.phase == .results)      // not even its 정리 part started
        store.scan()
        #expect(store.phase == .results)

        await h.clutter.awaitTask()
        #expect(h.clutter.phase == .done)
        let removed = try #require(h.clutter.report)
        #expect(removed.results.map(\.id) == [files[1].id])
        #expect(removed.results.allSatisfy { $0.outcome == .trashed || $0.outcome == .removed })

        store.run(checkup)
        await store.awaitTask()
        #expect(store.phase == .done)
        let report = try #require(store.report)
        #expect(report.cleanedCount == checkup.itemCount)
        #expect(report.areas.first { $0.id == .clutter }?.cleanedCount == 1)
    }

    /// The sidebar is never locked during a run, so each stage checks again: a removal the user starts on 잡동사니's
    /// screen while the run is in its 정리 stage is waited for at the clutter stage, never cancelled. The stage then
    /// takes over the checkup file that removal already moved (not moved twice) and moves the rest, into the same
    /// 잡동사니 report. The gates hold each module's disposal exactly as long as the test needs.
    @Test func aCheckupRunWaitsAtItsClutterStageForARemovalStartedMeanwhile() async throws {
        let cleanupGate = Gate(), clutterGate = Gate()
        let h = await Harness {
            $0.disposal = GatedDisposal(base: $0.disposal, gates: [.cleanup: cleanupGate, .clutter: clutterGate])
        }.scanned()
        let store = h.store
        let files = try #require(h.clutter.result?.files.filter { $0.duplicateGroup == nil })
        try #require(files.count >= 3)
        store.setIncluded(.clutter, true)
        h.clutter.setSelected(files[0], true)
        h.clutter.setSelected(files[1], true)
        let checkup = await store.plan()
        #expect(Set(checkup.clutter?.items.map(\.id) ?? []) == [files[0].id, files[1].id])
        #expect(checkup.cleanup?.items.isEmpty == false)

        // What the user moves from 잡동사니's own screen: one of the checkup's files and one more.
        h.clutter.clearSelection()
        h.clutter.setSelected(files[1], true)
        h.clutter.setSelected(files[2], true)
        let removal = await h.clutter.plan()
        #expect(Set(removal.items.map(\.id)) == [files[1].id, files[2].id])

        store.run(checkup)
        #expect(await eventually { h.cleanup.phase == .cleaning })   // the run's 정리 stage, held at its gate
        h.clutter.remove(removal)                                     // 잡동사니's sheet confirmed meanwhile
        cleanupGate.open()
        #expect(await eventually { store.current == .clutter })
        // The clutter stage waits for the user's removal (still held at its gate), and the bars say so.
        #expect(store.waitingFor == .clutter)
        #expect(store.phase == .running)
        #expect(h.clutter.phase == .removing)
        #expect(h.clutter.itemResults.isEmpty)   // nothing skipped as cancelled

        clutterGate.open()
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.waitingFor == nil)
        // The user's removal ran to the end and its report still tells it, with the checkup's other file joined in.
        let moved = try #require(h.clutter.report)
        #expect(Set(moved.results.map(\.id)) == [files[0].id, files[1].id, files[2].id])
        #expect(moved.results.allSatisfy { $0.outcome == .trashed || $0.outcome == .removed })
        // The checkup counts the file the user's removal moved for it and the one it moved itself.
        let report = try #require(store.report)
        #expect(report.failures.isEmpty)
        #expect(report.skippedCount == 0)
        #expect(report.cleanedCount == checkup.itemCount)
        #expect(report.areas.first { $0.id == .clutter }?.cleanedCount == 2)
    }

    /// A scan checks again at its 잡동사니 stage: the user scanned 잡동사니 on its own screen during the checkup and is
    /// moving files from it. The stage waits for that removal (never cancelled), then takes the user's own result
    /// instead of scanning again, so 잡동사니's done screen keeps its report.
    @Test func aCheckupScanWaitsAtItsClutterStageForARemovalStartedMeanwhile() async throws {
        let junkGate = Gate(), clutterGate = Gate()
        let h = Harness {
            $0.junk = GatedJunkScanner(base: $0.junk, gate: junkGate)
            $0.disposal = GatedDisposal(base: $0.disposal, gates: [.clutter: clutterGate])
        }
        let store = h.store
        store.scan()
        #expect(await eventually { h.cleanup.phase == .scanning })   // the 정리 stage, held at its gate

        // Meanwhile on 잡동사니's screen: a scan of its own, then two files moved to the Trash.
        h.clutter.startScan()
        await h.clutter.awaitTask()
        let found = try #require(h.clutter.result)
        let files = found.files.filter { $0.duplicateGroup == nil }
        try #require(files.count >= 2)
        h.clutter.setSelected(files[0], true)
        h.clutter.setSelected(files[1], true)
        let removal = await h.clutter.plan()
        h.clutter.remove(removal)
        #expect(store.runningModule == .clutter)

        junkGate.open()
        #expect(await eventually { store.current == .clutter })
        #expect(store.waitingFor == .clutter)
        #expect(store.phase == .scanning)
        #expect(h.clutter.phase == .removing)
        // A stage waiting for a disposal has not begun: its row stays "대기", no comet, the title names the wait.
        #expect(store.state(of: .clutter) == .waiting)
        #expect(store.scanningArea == nil)

        clutterGate.open()
        await store.awaitTask()
        #expect(store.phase == .results)
        #expect(store.waitingFor == nil)
        let moved = try #require(h.clutter.report)
        #expect(Set(moved.results.map(\.id)) == [files[0].id, files[1].id])
        #expect(moved.results.allSatisfy { $0.outcome == .trashed || $0.outcome == .removed })
        #expect(h.clutter.phase == .done)   // 잡동사니's done screen stays
        // The 잡동사니 stage is the user's scan, without the files they moved.
        let result = try #require(h.clutter.result)
        #expect(result.finishedAt == found.finishedAt)
        #expect(!result.files.contains { $0.id == files[0].id || $0.id == files[1].id })
        #expect(store.state(of: .clutter) == .found(bytes: result.foundBytes, count: result.foundCount))
        #expect(store.finishedStageCount == Area.allCases.count)
    }

    /// 중지 stops the checkup, never a scan the user started on 잡동사니's screen that the stage was waiting for.
    @Test func clutterTileCountsOnlyTheRowsBehindItsBytes() async throws {
        let h = await Harness().scanned()
        let result = try #require(h.clutter.result)
        // Listed-only rows (Downloads items, similar images, unfinished downloads) are not behind the tile.
        let downloadsOnly = result.files.filter { $0.kinds.isDisjoint(with: [.large, .old, .duplicate]) }
        #expect(!downloadsOnly.isEmpty)
        #expect(result.foundCount == result.files.count - downloadsOnly.count)
        h.store.setIncluded(.clutter, false)
        #expect(h.store.count(.clutter) == result.foundCount)
        #expect(h.store.bytes(.clutter) == result.foundBytes)
        #expect(h.store.state(of: .clutter) == .found(bytes: result.foundBytes, count: result.foundCount))
        #expect(h.clutter.lastScan?.itemCount == result.foundCount)
    }

    @Test func stopLeavesAClutterScanTheUserStartedAlone() async {
        let junkGate = Gate(), clutterScanGate = Gate()
        let h = Harness {
            $0.junk = GatedJunkScanner(base: $0.junk, gate: junkGate)
            $0.clutter = GatedClutterScanner(base: $0.clutter, gate: clutterScanGate)
        }
        let store = h.store
        store.scan()
        #expect(await eventually { h.cleanup.phase == .scanning })
        h.clutter.startScan()                    // 잡동사니's own 스캔, held at its gate
        junkGate.open()
        #expect(await eventually { store.current == .clutter })
        #expect(h.clutter.phase == .scanning)
        #expect(store.waitingFor == nil)         // a scan is not a disposal: the stage reads as scanning
        #expect(store.state(of: .clutter) == .scanning)

        store.stop()
        #expect(store.phase == .results)
        #expect(h.clutter.phase == .scanning)    // still the user's scan
        clutterScanGate.open()
        await h.clutter.awaitTask()
        #expect(h.clutter.phase == .results)
        #expect(h.clutter.result != nil)
        #expect(store.phase == .results)
        #expect(store.state(of: .clutter) == .stopped)
    }

    /// 점검's own run cannot be reset half way either: 완료 and a new scan wait for it.
    @Test func aCheckupRunIsNotResetHalfWay() async {
        let h = await Harness().scanned()
        let store = h.store
        let plan = await store.plan()
        store.run(plan)
        #expect(store.phase == .running)
        store.startOver()
        store.scan()
        #expect(store.phase == .running)
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.report?.cleanedCount == plan.itemCount)
        #expect(store.report?.skippedCount == 0)
    }

    @Test func stopBeforeAnythingIsFoundGoesBackToIdle() async {
        let h = Harness()
        h.store.scan()
        h.store.stop()
        #expect(h.store.phase == .idle)
        await h.store.awaitTask()
        #expect(h.store.phase == .idle)
        #expect(h.cleanup.phase == .idle)
    }

    @Test func reviewLinksOpenTheModuleReview() async {
        let h = await Harness().scanned()
        #expect(h.store.openReview(.devCaches) == .cleanup)
        #expect(h.cleanup.showsReview)
        let category = h.cleanup.selectedCategoryID.flatMap { h.cleanup.definition($0) }
        #expect(category?.group == GlintJunkCatalog.Group.devCaches)
        #expect(h.store.openReview(.clutter) == .clutter)
        #expect(h.store.openFullReview() == .cleanup)
        #expect(h.cleanup.selectedCategoryID == nil)
    }

    @Test func includedClutterRunsOnlyTheUsersOwnPicks() async {
        let h = await Harness().scanned()
        let store = h.store
        store.setIncluded(.clutter, true)
        #expect(store.bytes(.clutter) == 0)
        #expect(store.runnableBytes == h.cleanup.smartSelectedBytes)
        let file = h.clutter.largeFiles.first!
        h.clutter.setSelected(file, true)
        #expect(store.bytes(.clutter) == file.candidate.allocatedBytes)
        let plan = await store.plan()
        #expect(plan.areas.last?.id == Area.clutter)
        #expect(plan.clutter?.items.map(\.id) == [file.id])
        #expect(plan.estimatedBytes == store.runnableBytes)
        store.run(plan)
        await store.awaitTask()
        let report = store.report!
        #expect(report.areas.first { $0.id == .clutter }?.cleanedCount == 1)
        #expect(report.cleanedCount == plan.itemCount)
    }
}

// MARK: - Gated fakes

/// A stream that starts `make()` only once `gate` opens; a consumer that stops listening cancels both.
private nonisolated func gatedStream<Event: Sendable>(_ gate: CheckupStoreTests.Gate,
                                                      _ make: @escaping @Sendable () -> AsyncStream<Event>) -> AsyncStream<Event> {
    let (stream, continuation) = AsyncStream.makeStream(of: Event.self)
    let task = Task {
        await gate.wait()
        for await event in make() { continuation.yield(event) }
        continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
}

/// Holds every `execute` of the gated modules' plans until that module's gate opens; the rest is the fake's. A test
/// can so keep a disposal underway exactly as long as it needs (the fakes never suspend on their own).
private nonisolated struct GatedDisposal: Disposing {
    let base: any Disposing
    let gates: [Module: CheckupStoreTests.Gate]

    func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan {
        await base.plan(candidates, module: module, settings: settings)
    }

    func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent> {
        guard let gate = gates[plan.module] else { return base.execute(plan) }
        let base = base
        return gatedStream(gate) { base.execute(plan) }
    }

    func waitUntilIdle() async { await base.waitUntilIdle() }
    func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL { try await base.putBack(record) }
    func reconcile() async -> [DeletionRecord] { await base.reconcile() }
}

/// Passes every disposal through after moving the fake clock on by `step`: a run that takes known fake time.
private nonisolated struct ClockedDisposal: Disposing {
    let base: any Disposing
    let world: FakeWorld
    let step: Duration

    func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan {
        await base.plan(candidates, module: module, settings: settings)
    }

    func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent> {
        world.advance(by: step)
        return base.execute(plan)
    }

    func waitUntilIdle() async { await base.waitUntilIdle() }
    func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL { try await base.putBack(record) }
    func reconcile() async -> [DeletionRecord] { await base.reconcile() }
}

/// Holds every 정리 scan until its gate opens.
private nonisolated struct GatedJunkScanner: JunkScanning {
    let base: any JunkScanning
    let gate: CheckupStoreTests.Gate

    var catalog: [JunkCategoryDefinition] { base.catalog }

    func scan(_ request: JunkScanRequest) -> AsyncStream<JunkScanEvent> {
        let base = base
        return gatedStream(gate) { base.scan(request) }
    }
}

/// Passes 정리's scan through, holding it after each category reports until that category's gate opens: the moment
/// between one category and the next (or the scan's end), before the next reports anything.
private nonisolated struct PausingJunkScanner: JunkScanning {
    let base: any JunkScanning
    let gates: [String: CheckupStoreTests.Gate]

    var catalog: [JunkCategoryDefinition] { base.catalog }

    func scan(_ request: JunkScanRequest) -> AsyncStream<JunkScanEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: JunkScanEvent.self)
        let base = base, gates = gates
        let task = Task {
            for await event in base.scan(request) {
                continuation.yield(event)
                if case .categoryFinished(let result) = event, let gate = gates[result.id] { await gate.wait() }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// Holds every 잡동사니 scan until its gate opens.
private nonisolated struct GatedClutterScanner: ClutterScanning {
    let base: any ClutterScanning
    let gate: CheckupStoreTests.Gate

    func scan(_ request: ClutterRequest) -> AsyncStream<ClutterEvent> {
        let base = base
        return gatedStream(gate) { base.scan(request) }
    }
}


extension CheckupStoreTests {
    @Test func scansReviewedDuringEarlierCheckupStagesAreNotRepeated() async throws {
        let gate = Gate()
        let h = Harness(configure: { $0.junk = GatedJunkScanner(base: $0.junk, gate: gate) })
        h.world.setHelperStatus(.enabled)
        h.store.scan()
        #expect(await eventually { h.cleanup.phase == .scanning })
        h.applications.scan()
        h.performance.startScan()
        await h.applications.awaitTask()
        await h.performance.awaitTask()
        let appsScan = h.applications.resultSetID
        let performanceScan = h.performance.scannedAt
        h.performance.toggle(MaintenanceTaskID.flushDNSCache)
        gate.open()
        await h.store.awaitTask()
        #expect(h.applications.resultSetID == appsScan && h.performance.scannedAt == performanceScan)
        #expect(h.performance.selection.tasks.contains(.flushDNSCache))
        #expect(h.store.finishedStageCount == Area.allCases.count)
    }

    @Test func completedCleanupReconcilesTheSharedLeftoverList() async throws {
        let h = await Harness().scanned()
        let original = h.applications.leftovers.flatMap(\.resources)
        let plan = await h.store.plan()
        let paths = (plan.cleanup?.items ?? []).map { $0.candidate.path }
        let overlap = original.filter { resource in
            paths.contains { resource.url.path == $0 || resource.url.path.hasPrefix($0 + "/") }
        }
        #expect(!overlap.isEmpty)
        h.store.run(plan)
        await h.store.awaitTask()
        let remaining = Set(h.applications.leftovers.flatMap(\.resources).map(\.id))
        #expect(overlap.allSatisfy { !remaining.contains($0.id) })
        #expect(h.store.report?.skippedCount == 0)
    }

    @Test func checkupScansSharedAppsAndPerformanceWithoutActingOnThem() async throws {
        let h = await Harness().scanned()
        #expect(h.applications.phase == .browsing && h.applications.overview?.isComplete == true)
        #expect(h.performance.phase == .results && h.performance.processScan != nil)
        #expect(h.store.openReview(.applications) == .applications && h.applications.group == .leftovers)
        #expect(h.store.openReview(.performance) == .performance)
        let plan = await h.store.plan()
        #expect(plan.applications == nil && plan.performance == nil)
        #expect(h.applications.report == nil && h.performance.report == nil)
    }

    @Test func checkupRunsOnlyChosenLeftoversAndNeverUninstallsAnApp() async throws {
        let h = await Harness().scanned()
        for area in [Area.systemJunk, .devCaches, .trash] { h.store.setIncluded(area, false) }
        h.store.setIncluded(.applications, true)
        let appIDs = Set(h.applications.apps.map(\.id))
        let plan = await h.store.plan()
        let apps = try #require(plan.applications)
        #expect(apps.mode == .leftovers && apps.toQuit.isEmpty)
        #expect(!apps.userDisposal.items.isEmpty)
        #expect(apps.selections.flatMap(\.resources).allSatisfy { $0.kind.isRegenerable })
        #expect(plan.estimatedBytes == h.store.runnableBytes)
        #expect(plan.itemCount == h.store.runnableCount)
        h.store.run(plan)
        await h.store.awaitTask()
        #expect(h.store.phase == .done && h.applications.phase == .done)
        #expect(Set(h.applications.apps.map(\.id)) == appIDs)
        #expect(h.store.report?.cleanedCount == plan.itemCount)
        #expect(h.store.report?.trashedBytes == plan.estimatedBytes)
        #expect(h.store.report?.areas.map(\.id) == [.applications])
    }

    @Test func overlappingLeftoversDoNotAppearTwiceInThePlan() async throws {
        let h = await Harness().scanned()
        h.store.setIncluded(.applications, true)
        let plan = await h.store.plan()
        let paths = plan.filePlans.flatMap(\.items).map { $0.candidate.path }
        #expect(Set(paths).count == paths.count)
        for app in plan.applications?.selections.flatMap(\.resources) ?? [] {
            let path = app.url.path(percentEncoded: false)
            #expect(!(plan.cleanup?.items ?? []).contains { path == $0.candidate.path || path.hasPrefix($0.candidate.path + "/") })
        }
    }

    @Test func explicitPerformanceActionsRunButPurgeableRecoveryStaysInPerformance() async throws {
        let h = Harness()
        h.world.setHelperStatus(.enabled)
        _ = await h.scanned()
        for area in [Area.systemJunk, .devCaches, .trash] { h.store.setIncluded(area, false) }
        h.store.setIncluded(.performance, true)
        h.performance.toggle(MaintenanceTaskID.flushDNSCache)
        h.performance.toggle(MaintenanceTaskID.purgeableSpace)
        let plan = await h.store.plan()
        let performance = try #require(plan.performance)
        #expect(performance.tasks == [.flushDNSCache])
        #expect(plan.itemCount == 1 && h.store.runnableCount == 1 && plan.estimatedBytes == 0)
        h.store.run(plan)
        await h.store.awaitTask()
        #expect(h.store.report?.performance?.doneCount == 1)
        #expect(h.store.report?.cleanedCount == 1 && h.store.report?.cleanedBytes == 0)
        #expect(h.store.runningProgress == nil)
    }

    @Test func snapshotSelectionMakesTheCombinedConfirmationDestructive() async throws {
        let h = await Harness().scanned()
        let snapshot = try #require(h.performance.snapshots.first)
        h.performance.toggle(snapshot)
        h.store.setIncluded(.performance, true)
        let plan = await h.store.plan()
        #expect(plan.performance?.snapshotCount == 1 && plan.isDestructive)
        #expect(plan.performance?.forceQuitUnresponsive == false)
    }
}

extension CheckupStoreTests {
    @Test func checkupLeavesAnIndependentAppRemovalRunning() async throws {
        let h = await Harness().scanned()
        let plan = await h.applications.planLeftovers()
        h.applications.execute(plan)
        #expect(h.store.runningModule == .applications)
        h.store.scan()
        h.store.requestPlan()
        #expect(h.store.phase == .results && !h.store.isPlanning)
        h.store.startOver()
        #expect(h.applications.phase == .removing)
        await h.applications.awaitTask()
        #expect(h.applications.phase == .done && h.applications.report?.runID == plan.runID)
    }

    @Test func checkupLeavesAnIndependentPerformanceRunRunning() async throws {
        let h = Harness()
        h.world.setHelperStatus(.enabled)
        _ = await h.scanned()
        h.performance.toggle(MaintenanceTaskID.flushDNSCache)
        let plan = await h.performance.plan()
        h.performance.run(plan)
        #expect(h.store.runningModule == .performance)
        h.store.scan()
        h.store.requestPlan()
        #expect(h.store.phase == .results && !h.store.isPlanning)
        h.store.startOver()
        #expect(h.performance.phase == .running)
        await h.performance.awaitTask()
        #expect(h.performance.phase == .done && h.performance.report?.doneCount == 1)
    }

    @Test func failedPerformanceWorkIsNotReportedAsCompletedOrFreedSpace() async throws {
        let h = Harness(failures: .helperFails)
        h.world.setHelperStatus(.enabled)
        _ = await h.scanned()
        for area in [Area.systemJunk, .devCaches, .trash] { h.store.setIncluded(area, false) }
        h.performance.toggle(MaintenanceTaskID.flushDNSCache)
        h.store.setIncluded(.performance, true)
        h.store.run(await h.store.plan())
        await h.store.awaitTask()
        let report = try #require(h.store.report)
        #expect(report.cleanedCount == 0 && report.skippedCount == 1 && report.cleanedBytes == 0)
        #expect(report.performance?.failedSteps.count == 1)
    }
}
