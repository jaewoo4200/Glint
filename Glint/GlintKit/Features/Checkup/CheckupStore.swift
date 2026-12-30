import Foundation
import GlintCore
import Observation

/// 점검 (Checkup): one scan across the module stores, one result tile per scan area, one run over the areas the
/// user keeps. It shares Cleanup (three areas), Clutter, Applications and Performance stores with their screens.
/// Clutter, app leftovers and performance actions are excluded by default and require explicit inclusion.
///
/// Every number is read live from the module stores, so a tile, the scanning ring, the results hero, the run button,
/// the confirmation sheet and the sidebar badge can never disagree, and a review made in 정리 or 잡동사니 shows up
/// here unchanged. Area inclusion maps onto the module selections: excluding an area deselects its Cleanup categories;
/// including it again restores their smart selection. The review-only area (잡동사니) never preselects anything:
/// including it runs only the files the user picked in 잡동사니.
///
/// A disposal is exclusive. Every module store cancels its running task when it is asked to scan, start over, clean
/// or remove, and a disposal cancelled half way skips the rest of its items and loses its report. So while a 정리 or
/// 잡동사니 run is underway (`runningModule`: this checkup's own run, or one started on that module's screen) the
/// calls that would drive those stores refuse: `scan()`, `run(_:)` and the dry runs do nothing, `startOver()` leaves
/// the running store alone, and `stop()` only cancels the module scan this checkup started. The screens disable what
/// calls them.
///
/// The sidebar is never locked while a checkup scans or runs, so the same holds stage by stage: before it drives a
/// store, each stage waits for a disposal started on that module's screen meanwhile (`waitingFor`, said on the bars).
/// A run's stage then leaves alone the items that disposal already removed or moved to the Trash (they keep its
/// result: they are where this run's sheet said they would go) and runs the rest; a scan's 잡동사니 stage takes what
/// the user's own 잡동사니 scan found instead of scanning again (a rescan would throw away their review or done screen).
@Observable
public final class CheckupStore {
    public enum Phase: Equatable { case idle, scanning, results, running, done }

    /// One scan area = one result tile = one scanning stage = one ring segment (DESIGN.md §10.9).
    public enum Area: String, CaseIterable, Identifiable, Sendable {
        case systemJunk, devCaches, trash, clutter, applications, performance

        public var id: String { rawValue }

        /// The Cleanup catalog groups the area covers (empty for the clutter area).
        public var groups: Set<String> {
            switch self {
            case .systemJunk: [GlintJunkCatalog.Group.userJunk, GlintJunkCatalog.Group.developer, GlintJunkCatalog.Group.system]
            case .devCaches: [GlintJunkCatalog.Group.devCaches]
            case .trash: [GlintJunkCatalog.Group.trash, GlintJunkCatalog.Group.appData]
            case .clutter, .applications, .performance: []
            }
        }

        /// The module store that scans and runs the area (and where "검토" goes).
        public var module: Module {
            switch self {
            case .clutter: .clutter
            case .applications: .applications
            case .performance: .performance
            default: .cleanup
            }
        }
        /// User data: never preselected, excluded by default, only the user's own picks ever run.
        public var reviewOnly: Bool { self == .clutter || self == .applications || self == .performance }

        public static func containing(group: String) -> Area? { allCases.first { $0.groups.contains(group) } }
    }

    public enum TileState: Equatable {
        case waiting
        case scanning
        case found(bytes: ByteCount, count: Int)
        case clean
        case failed(String)
        case stopped
    }

    /// A snapshot of one area, built from the module stores on every read.
    public struct Tile: Identifiable, Equatable {
        public var id: Area
        public var state: TileState
        public var included: Bool
        public var reviewOnly: Bool
        /// What the tile's numeral shows: the area's selection when included, what it would free when excluded.
        public var bytes: ByteCount
        public var count: Int
        /// Scan progress of the stage, 0...1.
        public var progress: Double
        public var runResult: RunResult?
    }

    public struct RunResult: Equatable {
        public var freedBytes: ByteCount
        public var trashedBytes: ByteCount
        public var failed: Int
    }

    /// What a confirmation sheet shows before `run(_:)`: the module plans plus their per-area breakdown.
    public struct CheckupPlan: Identifiable, Equatable {
        public struct AreaPlan: Identifiable, Equatable {
            public var id: Area
            public var categoryCount: Int
            public var itemCount: Int
            public var bytes: ByteCount
            public var trashCount: Int
        }

        public var id: UUID
        public var cleanup: DisposalPlan?
        public var clutter: DisposalPlan?
        public var applications: UninstallPlan? = nil
        public var performance: PerformanceStore.Plan? = nil
        public var isRetry: Bool
        public var areas: [AreaPlan]
        public var itemCount: Int
        public var estimatedBytes: ByteCount
        public var permanentCount: Int
        public var permanentBytes: ByteCount
        public var trashCount: Int
        public var trashBytes: ByteCount
        /// Refused by the plan (protected, cloud, needs an administrator): never touched.
        public var refusedCount: Int
        /// Items of a Trash itself (catalog group `trash`: ~/.Trash, mounted volumes' Trashes) the plan removes for
        /// good. Part of `permanentCount`; the 휴지통 area's other rows (mail attachments, device backups) go to the
        /// Trash and never count here.
        public var emptyTrashCount: Int
        public var emptyTrashBytes: ByteCount

        public var isEmpty: Bool { itemCount == 0 }
        public var isDestructive: Bool { permanentCount > 0 || emptiesTrash || (performance?.snapshotCount ?? 0) > 0 }
        public var filePlans: [DisposalPlan] { [cleanup, clutter, applications?.userDisposal].compactMap { $0 } }
        /// The run empties a Trash, which cannot be undone: the sheet's confirm is red and not the Return default
        /// (DESIGN.md §10.12, GlintConfirmSheet `destructive`), the same rule as 정리's sheet. Caches removed for good
        /// are rebuilt by their apps, so a plan without the Trash stays plain.
        public var emptiesTrash: Bool { emptyTrashCount > 0 }
        /// The run empties the iCloud trash: removed on every device signed in to that iCloud account (the sheet says so).
        public var emptiesICloudTrash: Bool {
            cleanup?.items.contains { $0.candidate.origin == .junk(category: GlintJunkCatalog.icloudTrashID) } ?? false
        }
    }

    /// The done screen: totals, one result per area that ran, and every item that was not disposed.
    public struct Report: Equatable {
        public struct AreaResult: Identifiable, Equatable {
            public var id: Area
            public var cleanedCount: Int
            public var skippedCount: Int
            public var freedBytes: ByteCount
            public var trashedBytes: ByteCount
            public var permanentCount: Int
            public var trashedCount: Int
            public var categoryCount: Int
        }

        public struct FailedItem: Identifiable, Equatable {
            public var id: LocationKey
            public var area: Area
            public var name: String
            public var path: String
            public var outcome: DisposalOutcome
            public var failure: DisposalFailure?
            public var bytes: ByteCount
            /// Items refused while planning (protected, needs an administrator) cannot be retried from here.
            public var canRetry: Bool
        }

        public var freedBytes: ByteCount
        public var trashedBytes: ByteCount
        public var cleanedCount: Int
        public var skippedCount: Int
        /// Time spent running: the first run plus each retry (`runElapsed`), not the time between them.
        public var duration: TimeInterval
        public var finishedAt: Date
        public var diskFreeBefore: ByteCount?
        public var diskFreeAfter: ByteCount?
        public var areas: [AreaResult]
        public var failures: [FailedItem]
        /// Items the run removed for good from a Trash (the run emptied it): the done copy says so (§12.2).
        public var emptiedTrashCount: Int
        public var performance: PerformanceStore.Report? = nil

        /// Freed plus moved to the Trash: what the run cleaned (the hero, the bar, the rows add up to it).
        public var cleanedBytes: ByteCount { freedBytes + trashedBytes }
    }

    public private(set) var phase: Phase = .idle
    public private(set) var current: Module?
    public private(set) var lastScans: [ModuleScanSummary] = []
    public private(set) var startedAt: Date?
    public private(set) var finishedAt: Date?
    public private(set) var runStartedAt: Date?
    public private(set) var runFinishedAt: Date?
    /// Time spent actually running: the first run plus every retry, never the time on the done screen or in a
    /// retry's sheet between them (the done screen's duration fact, §12.2).
    public private(set) var runElapsed: TimeInterval = 0
    /// The disposal the current stage waits for before it drives its store (see the type's note): a 정리 or 잡동사니 run
    /// started on that module's screen while this checkup was busy elsewhere. Nil whenever no stage waits.
    public private(set) var waitingFor: Module?

    private let cleanup: CleanupStore
    private let clutter: ClutterStore
    let applications: ApplicationsStore
    let performance: PerformanceStore
    private var performanceReport: PerformanceStore.Report?
    @ObservationIgnored var didMeasure: ((Int64, Int64) -> Void)?
    @ObservationIgnored var sampleFree: (() async -> ByteCount?)?
    private let services: Services
    private var task: Task<Void, Never>?
    /// The module scan this checkup started and is running now: `stop()` cancels that one only (a 잡동사니 scan the
    /// user started on its own screen during the checkup is theirs, and the checkup merely waits for it).
    private var ownScan: Module?

    private enum Outcome: Equatable { case running, finished, stopped, failed(String) }
    private struct RunItem: Equatable {
        var area: Area
        var category: String?
        var name: String
        var path: String
        var bytes: ByteCount
    }

    private static let defaultInclusion: [Area: Bool] = Dictionary(uniqueKeysWithValues: Area.allCases.map { ($0, !$0.reviewOnly) })
    private var inclusion: [Area: Bool] = CheckupStore.defaultInclusion
    private var outcomes: [Module: Outcome] = [:]
    /// Every item a run (or retry) planned, by key, and the latest result for each.
    var plannedTotal: ByteCount { runItems.values.reduce(0) { $0 + $1.bytes } }
    var excludedCount: Int { runRefused.count }
    private var runItems: [LocationKey: RunItem] = [:]
    private var runResults: [LocationKey: DisposalItemResult] = [:]
    private var runRefused: [LocationKey: RunItem] = [:]
    public private(set) var activePlan: CheckupPlan?
    private var diskFreeBefore: ByteCount?
    private var diskFreeAfter: ByteCount?
    @ObservationIgnored private let now: () -> Date

    /// - Parameter now: the clock scans and runs are timed with (tests pass the fake world's).
    public init(services: Services, cleanup: CleanupStore, clutter: ClutterStore,
                applications: ApplicationsStore, performance: PerformanceStore, now: @escaping () -> Date = Date.init) {
        self.services = services
        self.now = now
        self.cleanup = cleanup
        self.clutter = clutter
        self.applications = applications
        self.performance = performance
    }

    public var isFirstRun: Bool { lastScans.isEmpty }

    /// The module store whose disposal is underway, if any: 정리 cleaning or 잡동사니 moving files to the Trash, whether
    /// this checkup started it or the module's own screen did. While it is set nothing here touches the module stores
    /// (see the type's note): the 점검 hero, 다시 스캔, 실행 and 다시 시도 wait for it.
    public var runningModule: Module? {
        if cleanup.phase == .cleaning { return .cleanup }
        if clutter.phase == .removing { return .clutter }
        if applications.phase == .removing { return .applications }
        if performance.phase == .running { return .performance }
        return nil
    }

    /// A scan, a run or a dry run may start now: no disposal is underway, here or in a module store.
    public var canDriveModules: Bool { phase != .running && runningModule == nil }

    public func loadLastScans() {
        Task { [weak self] in
            guard let self else { return }
            lastScans = (try? await services.lastScans.load()) ?? []
        }
    }

    /// Waits for the running scan or run (tests, and screens that chain work after it).
    public func awaitTask() async { await task?.value }

    // MARK: Areas

    public func isIncluded(_ area: Area) -> Bool { inclusion[area] ?? !area.reviewOnly }

    /// The Cleanup category rows (enabled categories) that belong to an area, in catalog order.
    public func categoryRows(_ area: Area) -> [CleanupStore.CategoryRow] {
        area.reviewOnly ? [] : cleanup.rows.filter { area.groups.contains($0.group) && !Self.isExcluded($0.id) }
    }

    /// The Cleanup module's name for a catalog category (one wording on every screen).
    public func categoryTitle(_ id: String) -> String { cleanup.title(forCategory: id) }

    /// Everything the clutter scan found (same formula as the 잡동사니 badge).
    public var clutterFoundBytes: ByteCount {
        clutter.result.map(\.foundBytes) ?? 0
    }

    /// The numeral of an area's tile: its selection when included, what including it would select when excluded.
    public func bytes(_ area: Area) -> ByteCount {
        if area == .clutter { return isIncluded(.clutter) ? clutter.selectedBytes : clutterFoundBytes }
        if area == .applications { return isIncluded(area) ? checkupLeftoverResources.reduce(0) { $0 + ($1.bytes ?? 0) } : applications.leftoversBytes }
        if area == .performance { return 0 }
        let rows = categoryRows(area)
        return isIncluded(area) ? rows.reduce(0) { $0 + $1.selectedBytes }
                                : rows.reduce(0) { $0 + ($1.result?.smartSelectedBytes ?? 0) }
    }

    /// The items behind `bytes(_:)`.
    public func count(_ area: Area) -> Int {
        if area == .clutter { return isIncluded(.clutter) ? clutter.selectedCount : (clutter.result?.foundCount ?? 0) }
        if area == .applications { return isIncluded(area) ? checkupLeftoverResources.count : applications.leftovers.reduce(0) { $0 + $1.resources.count } }
        if area == .performance { return isIncluded(area) ? checkupPerformanceSelectionCount : performance.attentionCount }
        let rows = categoryRows(area)
        return isIncluded(area) ? rows.reduce(0) { $0 + $1.selectedCount }
                                : rows.reduce(0) { $0 + ($1.result?.items.filter(\.isSmartSelected).count ?? 0) }
    }

    /// A stage's state, the one every 점검 surface reads (the tile, the stage row, its ring arc and comet, the title).
    /// What the module stores report, except that the stage whose turn it is reads as scanning from the moment the one
    /// before it settles (`hasBegun(_:)`).
    public func state(of area: Area) -> TileState {
        let reported = reportedState(of: area)
        return reported == .waiting && hasBegun(area) ? .scanning : reported
    }

    /// A module store reports a stage only once it reads the stage's first category or file, a moment after the stage
    /// before it reported its last one (정리 has yet to start its next category; 잡동사니 starts once 정리's scan has
    /// returned). The stage whose turn it is has begun all the same: it scans from the update that settled the one
    /// before (or from `scan()` itself, for the first), so its row ("찾는 중"), its arc's comet and the screen title move
    /// to it together and once, never title and comet first with the row still "대기", nor A -> nothing -> B
    /// (DESIGN.md §10.9: the ring and the list never say different things; §7: one change at a time). Never while a
    /// stage waits for a disposal started on a module's screen (`waitingFor`: that stage stays "대기", the title names
    /// the wait), and only while the scan runs.
    private func hasBegun(_ area: Area) -> Bool {
        guard phase == .scanning, waitingFor == nil else { return false }
        let earlier = Area.allCases.prefix { $0 != area }
        guard earlier.allSatisfy({ Self.isSettled(reportedState(of: $0)) }) else { return false }
        if area == .applications || area == .performance { return outcomes[area.module] == .running }
        if area.module == .clutter {
            // 잡동사니 runs once 정리's scan has read everything, including categories no stage shows (시스템 캐시 · 로그 when
            // switched on, read after the last stage's): while one of those is still to report, no stage is underway.
            return outcomes[.clutter] == .running
                || !cleanup.rows.contains { !isStaged($0) && $0.result == nil }
        }
        // 정리's scan reads its categories in catalog order, which is the areas' order: the first unsettled one is next.
        return outcomes[.cleanup] == nil || outcomes[.cleanup] == .running
    }

    private static func isSettled(_ state: TileState) -> Bool {
        switch state {
        case .waiting, .scanning: false
        case .found, .clean, .failed, .stopped: true
        }
    }

    /// What the module stores say about a stage, before `hasBegun(_:)`.
    var coverage: ScanCoverage {
        var value = ScanCoverage()
        if let issues = clutter.result?.issues { value.add(issues) }
        for category in cleanup.results.values { value.add(category.issues, root: category.access) }
        return value
    }

    private func reportedState(of area: Area) -> TileState {
        guard phase != .idle, let outcome = outcomes[area.module] else { return .waiting }
        if area == .applications || area == .performance {
            switch outcome {
            case .running: return .scanning
            case .finished: return count(area) > 0 ? .found(bytes: bytes(area), count: count(area)) : .clean
            case .stopped: return .stopped
            case .failed(let message): return .failed(message)
            }
        }
        if area == .clutter {
            if let r = clutter.result, outcome == .finished {
                var coverage = ScanCoverage()
                coverage.add(r.issues)
                if r.isClean && coverage.partial { return .failed(L("일부만 확인", "Partial scan")) }
                return r.isClean ? .clean : .found(bytes: clutterFoundBytes, count: r.foundCount)
            }
            switch outcome {
            case .running: return clutter.phase == .scanning ? .scanning : .waiting
            case .finished: return .clean
            case .stopped: return .stopped
            case .failed(let message): return .failed(message)
            }
        }
        let rows = categoryRows(area)
        if rows.allSatisfy({ $0.result != nil }) {
            let b = bytes(area)
            if b == 0 {
                var coverage = ScanCoverage()
                for category in rows.compactMap(\.result) { coverage.add(category.issues, root: category.access) }
                if coverage.partial { return .failed(L("일부만 확인", "Partial scan")) }
            }
            return b > 0 ? .found(bytes: b, count: count(area)) : .clean
        }
        switch outcome {
        case .running:
            let started = rows.contains { $0.result != nil } || rows.contains { $0.id == cleanup.progress?.category }
            return started ? .scanning : .waiting
        case .finished: return .clean
        case .stopped: return .stopped
        case .failed(let message): return .failed(message)
        }
    }

    /// Scan progress of one stage (ring segment), 0...1.
    public func progress(of area: Area) -> Double {
        switch state(of: area) {
        case .found, .clean: return 1
        case .waiting: return 0
        case .scanning, .stopped, .failed: break
        }
        if area == .applications { return applications.catalogFinished ? 0.65 : 0.15 }
        if area == .performance { return performance.scanFraction }
        if area == .clutter { return Self.clutterProgress(clutter.progress, previous: clutter.previousFiles) }
        let rows = categoryRows(area)
        guard !rows.isEmpty else { return 0 }
        let done = rows.filter { $0.result != nil }.count
        let running = rows.contains { $0.result == nil && $0.id == cleanup.progress?.category } ? 0.5 : 0
        return min(1, (Double(done) + running) / Double(rows.count))
    }

    public var tiles: [Tile] {
        let results = report?.areas ?? []
        return Area.allCases.map { area in
            let r = results.first { $0.id == area }
            return Tile(id: area, state: state(of: area), included: isIncluded(area), reviewOnly: area.reviewOnly,
                        bytes: bytes(area), count: count(area), progress: progress(of: area),
                        runResult: r.map { RunResult(freedBytes: $0.freedBytes, trashedBytes: $0.trashedBytes, failed: $0.skippedCount) })
        }
    }

    /// Holds while the dry run for the sheet is underway ("준비 중"): the sheet then shows exactly the tiles on screen.
    public func setIncluded(_ area: Area, _ on: Bool) {
        guard !isPlanning, isIncluded(area) != on else { return }
        inclusion[area] = on
        applyInclusion(area)
    }

    private func applyInclusion(_ area: Area) {
        guard !area.reviewOnly else { return }   // 잡동사니: the user's own picks, never preselected here
        for row in categoryRows(area) {
            if isIncluded(area) {
                for item in cleanup.items(in: row.id) where item.isSmartSelected { cleanup.setSelected(item, true) }
            } else {
                cleanup.setCategory(row.id, selected: false)
            }
        }
    }

    /// Files already selected in another area are never counted or removed twice. Installed apps are never
    /// uninstalled by 점검; only the 잔여 파일 selection is eligible, through the normal uninstall engine.
    var checkupLeftoverSelections: [UninstallSelection] {
        let junkPaths = cleanupItemsInTileOrder.filter { isIncluded(area(of: $0.candidate).0) && cleanup.isSelected($0) }.map { $0.candidate.path }
        let clutterPaths = isIncluded(.clutter) ? clutter.selectedCandidates.map(\.path) : []
        var used = junkPaths + clutterPaths
        return applications.leftovers.compactMap { group in
            let resources = group.resources.filter { resource in
                guard applications.isChecked(resource, leftover: group), !applications.isLocked(resource), !resource.needsAdmin else { return false }
                let path = resource.url.path(percentEncoded: false)
                guard !used.contains(where: { $0 == path || path.hasPrefix($0 + "/") || $0.hasPrefix(path + "/") }) else { return false }
                used.append(path)
                return true
            }
            return resources.isEmpty ? nil : UninstallSelection(subject: .leftover(group), resources: resources)
        }
    }

    var checkupLeftoverResources: [AppResource] { checkupLeftoverSelections.flatMap(\.resources) }

    /// D8-3 excludes purgeable recovery from 점검. Every other performance action is explicitly selected by the user;
    /// force quit remains available only in 성능's own confirmation sheet.
    var checkupPerformanceSelection: PerformanceStore.Selection {
        var selection = performance.selection
        selection.tasks.remove(.purgeableSpace)
        return selection
    }

    var checkupPerformanceSelectionCount: Int {
        let s = checkupPerformanceSelection
        return s.snapshots.count + s.chosen.count + s.processes.count + s.tasks.count
    }

    private func isModuleBusy(_ module: Module, scans: Bool) -> Bool {
        switch module {
        case .cleanup: cleanup.phase == .cleaning || (scans && cleanup.phase == .scanning)
        case .clutter: clutter.phase == .removing || (scans && clutter.phase == .scanning)
        case .applications: applications.phase == .removing || (scans && applications.phase == .scanning)
        case .performance: performance.phase == .running || (scans && performance.phase == .scanning)
        default: false
        }
    }

    private func awaitModule(_ module: Module) async {
        switch module {
        case .cleanup: await cleanup.awaitTask()
        case .clutter: await clutter.awaitTask()
        case .applications: await applications.awaitTask()
        case .performance: await performance.awaitTask()
        default: break
        }
    }

    // MARK: Totals (the hero, the run button, the badge: one source)

    /// What the run would free: the included areas' selections.
    public var runnableBytes: ByteCount { Area.allCases.filter(isIncluded).reduce(0) { $0 + bytes($1) } }
    public var runnableCount: Int { Area.allCases.filter(isIncluded).reduce(0) { $0 + count($1) } }
    public var includedAreaCount: Int { Area.allCases.filter(isIncluded).count }

    /// What the scan has picked to free in the runnable (non review-only) areas, whether included or not: each tile's
    /// numeral (`bytes(_:)`). The scanning ring's "확보 가능", which ends on the results hero's "확보 가능" while every
    /// area is included. Equals `CleanupStore.smartSelectedBytes` right after a scan; shrinks as runs free space.
    public var reclaimableBytes: ByteCount { Area.allCases.filter { !$0.reviewOnly }.reduce(0) { $0 + bytes($1) } }

    /// Everything this checkup's scans have found so far, picked or not: 정리's found total (with the category it is
    /// reading) plus what the 잡동사니 walk found, each once its stage has started. "찾음" on every 점검 surface is this
    /// number: the menu bar's progress while the scan runs, then the "지난 점검" summary (`saveSummary`), the same kind
    /// of number 정리 and 잡동사니 record for their own scans (one "찾은 용량" scale in the history and 기록, §12.2).
    public var totalFoundBytes: ByteCount {
        (outcomes[.cleanup] == nil ? 0 : cleanup.foundSoFarBytes) + (outcomes[.clutter] == nil ? 0 : clutterFoundBytes)
            + (outcomes[.applications] == nil ? 0 : applications.leftoversBytes)
    }
    public var totalFoundCount: Int {
        (outcomes[.cleanup] == nil ? 0 : cleanup.foundSoFarCount)
            + (outcomes[.clutter] == nil ? 0 : clutter.result?.foundCount ?? 0)
            + (outcomes[.applications] == nil ? 0 : applications.leftovers.reduce(0) { $0 + $1.resources.count })
            + (outcomes[.performance] == nil ? 0 : performance.attentionCount)
    }

    // MARK: Scan

    public var scanFraction: Double {
        let values = Area.allCases.map { progress(of: $0) }
        return values.reduce(0, +) / Double(values.count)
    }

    public var finishedStageCount: Int {
        Area.allCases.filter { if case .found = state(of: $0) { true } else { state(of: $0) == .clean } }.count
    }

    /// The stage underway (`state(of:)` scanning, including one whose turn it is and that has not reported yet): the
    /// screen title and the ring's comet. Nil before a scan, while a stage waits for a disposal (`waitingFor`), while
    /// 정리 reads categories no stage shows, and once every stage has settled.
    public var scanningArea: Area? { Area.allCases.first { state(of: $0) == .scanning } }

    /// The live path of the running module scan (head-truncate it on screen).
    public var currentPath: String? {
        switch current {
        case .cleanup: cleanup.progress?.currentPath
        case .clutter: clutter.progress?.currentPath
        default: nil
        }
    }

    /// Files the clutter walk has looked at so far (its stage row while it runs; it has no byte total yet).
    public var clutterFilesSeen: Int { clutter.progress?.filesSeen ?? 0 }

    /// Seconds left, extrapolated from the time spent so far; nil until there is enough progress to say.
    public func secondsRemaining(now: Date? = nil) -> Int? {
        guard phase == .scanning, let startedAt else { return nil }
        let f = scanFraction
        guard f >= 0.04, f < 1 else { return nil }
        guard !clutter.paused else { return nil }
        if scanningArea == .clutter { return nil }
        let elapsed = max(0, (now ?? self.now()).timeIntervalSince(startedAt) - clutter.session.pausedSeconds)
        return max(1, Int((elapsed * (1 - f) / f).rounded()))
    }

    public var scanDuration: TimeInterval? {
        guard let startedAt, let finishedAt else { return nil }
        return finishedAt.timeIntervalSince(startedAt)
    }

    /// Starts a checkup. Refused while a disposal is underway (`canDriveModules`): resetting the module stores would
    /// cancel it half way. The menu bar's 점검 시작 and the idle hero both land here.
    public func scan() {
        guard canDriveModules else { return }
        task?.cancel()
        phase = .scanning
        startedAt = now()
        finishedAt = nil
        inclusion = Self.defaultInclusion
        outcomes = [:]
        waitingFor = nil
        ownScan = nil
        resetRun()
        // The menu bar can start a scan while a sheet is up: the sheet describes the old scan, so it goes.
        pendingPlan = nil
        clutter.startOver()   // a stale 잡동사니 result must not read as this scan's
        let focused = clutter.focusCommonFolders
        let initialAppsScan = applications.resultSetID
        let initialPerformanceScan = performance.scannedAt
        task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            current = .cleanup
            outcomes[.cleanup] = .running
            await waitWhileDisposing(.cleanup)
            guard !Task.isCancelled else { return }
            ownScan = .cleanup
            cleanup.startScan()
            await cleanup.awaitTask()
            guard !Task.isCancelled else { return }
            ownScan = nil
            outcomes[.cleanup] = cleanup.phase == .results ? .finished
                : .failed(cleanup.lastError.map { "\($0)" } ?? L("스캔이 끝나지 않았어요", "Scan incomplete"))

            current = .clutter
            outcomes[.clutter] = .running
            // `startOver()` above left 잡동사니 idle: anything else means the user scanned it on its own screen during
            // this checkup (and may be reviewing or moving files). Its scan is this checkup's too: the stage waits
            // for what is running there and takes that result, so a removal is never cancelled half way and their
            // review or done screen stays.
            await waitWhileDisposing(.clutter, orScanning: true)
            guard !Task.isCancelled else { return }
            if clutter.phase == .idle {
                ownScan = .clutter
                let prior = clutter.focusCommonFolders
                clutter.focusCommonFolders = focused
                clutter.startScan()
                clutter.focusCommonFolders = prior
                await clutter.awaitTask()
                guard !Task.isCancelled else { return }
                ownScan = nil
            }
            outcomes[.clutter] = clutter.result != nil ? .finished : .failed(L("스캔이 끝나지 않았어요", "Scan incomplete"))

            for module in [Module.applications, .performance] {
                current = module
                outcomes[module] = .running
                let wasBusy = isModuleBusy(module, scans: true)
                await waitWhileDisposing(module, orScanning: true)
                guard !Task.isCancelled else { return }
                // A scan completed while earlier stages ran belongs to this checkup too. Keep its reviewed choices.
                let scannedMeanwhile = module == .applications
                    ? applications.resultSetID != initialAppsScan : performance.scannedAt != initialPerformanceScan
                if !wasBusy && !scannedMeanwhile {
                    ownScan = module
                    if module == .applications { applications.scan() } else { performance.startScan() }
                    await awaitModule(module)
                    guard !Task.isCancelled else { return }
                    ownScan = nil
                }
                if module == .applications {
                    outcomes[module] = applications.overview?.isComplete == true && !applications.catalogFailed
                        ? .finished : .failed(L("앱 스캔을 마치지 못했어요", "App scan incomplete"))
                } else {
                    outcomes[module] = performance.scanStopped ? .stopped
                        : (performance.failure == nil && performance.processScan != nil ? .finished : .failed(L("성능 스캔을 마치지 못했어요", "Performance scan incomplete")))
                }
            }
            current = nil
            let end = now()
            finishedAt = end
            phase = .results
            await saveSummary(finishedAt: end)
        }
    }

    public func stop() {
        guard phase == .scanning else { return }
        task?.cancel()
        task = nil
        if let module = current { outcomes[module] = .stopped }
        // Only the scan this checkup started, and only while it scans: once 점검 has moved on to 잡동사니, the user may
        // already be cleaning in 정리, a 잡동사니 scan the stage waits for is the user's own, and `cancelScan()`
        // cancels whatever task the store runs.
        if ownScan == .cleanup, cleanup.phase == .scanning { cleanup.cancelScan() }
        if ownScan == .clutter, clutter.phase == .scanning { clutter.cancelScan() }
        if ownScan == .applications, applications.phase == .scanning { applications.cancelScan() }
        if ownScan == .performance, performance.phase == .scanning { performance.cancelScan() }
        ownScan = nil
        waitingFor = nil
        current = nil
        finishedAt = now()
        phase = reclaimableBytes > 0 || clutter.result != nil ? .results : .idle
    }

    /// "완료": back to idle. 점검's own run cannot be reset half way; a disposal started on 정리 or 잡동사니's screen keeps
    /// running, so that store is left alone (it would cancel it) and only 점검 and the other store reset.
    public func startOver() {
        guard phase != .running else { return }
        task?.cancel()
        task = nil
        if cleanup.phase != .cleaning { cleanup.startOver() }
        if clutter.phase != .removing { clutter.startOver() }
        inclusion = Self.defaultInclusion
        outcomes = [:]
        current = nil
        ownScan = nil
        waitingFor = nil
        resetRun()
        pendingPlan = nil
        phase = .idle
    }

    /// last-scans.json holds one "찾은 용량" per module, and every module writes what its scan found: 정리 everything
    /// its junk scan found, 잡동사니 everything its walk found (the "지난 점검" history and 기록 put them on one scale).
    /// The checkup ran both scans, so it writes the same kind of number: their two found totals (`totalFoundBytes`,
    /// the number its menu bar progress called "찾음"), never its smart selection (`reclaimableBytes`, "확보 가능"),
    /// which would draw the checkup smaller than the 정리 scan inside it.
    private func saveSummary(finishedAt: Date) async {
        let summary = ModuleScanSummary(module: .checkup, finishedAt: finishedAt, totalBytes: totalFoundBytes,
                                        itemCount: totalFoundCount)
        let merged = ((try? await services.lastScans.load()) ?? []).filter { $0.module != .checkup } + [summary]
        try? await services.lastScans.save(merged)
        lastScans = merged
    }

    // MARK: Run

    /// The plan waiting in the confirmation sheet; the screen presents it, nothing runs until the user confirms.
    public var pendingPlan: CheckupPlan?

    /// A dry run for the sheet is underway on this screen: the bar's primary says "준비 중" with a spinner (busy, the
    /// secondary stays live), further presses do nothing (a double click never starts two plans, nor two sheets) and
    /// the include toggles hold, so the sheet shows exactly the tiles on screen. A dry run still out when the screen
    /// moves on (다시 스캔, 완료) stops counting at once: it never blocks "실행" on the next screen.
    public var isPlanning: Bool { planning?.screen == planScreen }

    /// The screen a plan describes: this phase of this scan and this run. A new scan, a run or "완료" changes it.
    private struct PlanScreen: Equatable {
        var phase: Phase
        var scanStartedAt: Date?
        var runFinishedAt: Date?
    }

    private struct PlanRequest {
        var id: Int
        var screen: PlanScreen
    }

    private var planScreen: PlanScreen { PlanScreen(phase: phase, scanStartedAt: startedAt, runFinishedAt: runFinishedAt) }
    /// The latest dry run asked for, and the screen that asked (observed: `isPlanning` reads it).
    private var planning: PlanRequest?
    /// Dry runs `requestPlan()` / `requestRetry(_:)` actually started (the request id; tests check that a double
    /// press starts one).
    @ObservationIgnored private(set) var dryRunsStarted = 0
    @ObservationIgnored private var planTask: Task<Void, Never>?

    /// "실행": the dry run first, into the sheet.
    public func requestPlan() {
        startPlanning { await $0.plan() }
    }

    /// "다시 시도" on the done screen: the same items, into the sheet again.
    public func requestRetry(_ ids: [LocationKey]) {
        startPlanning { await $0.retryPlan(ids) }
    }

    /// Waits for the latest dry run `requestPlan()` / `requestRetry(_:)` started (tests).
    public func awaitPlanning() async { await planTask?.value }

    /// Leaving 점검 (a tile's "검토", "모두 검토", another module in the sidebar) abandons the dry run in flight and
    /// the sheet waiting for confirmation: the user may change the selection over there, and a sheet popping up on
    /// the way back would describe a screen they already left (confirming it would run the old selection). The bar
    /// and the toggles are free again at once; the abandoned dry run's plan is dropped when it lands.
    public func abandonPlanning() {
        planning = nil
        pendingPlan = nil
    }

    /// Starts one dry run into the sheet unless one is already out for this screen or the sheet is up. Internal so
    /// tests can hand in a dry run that waits (the fakes never suspend); returns the started task, nil when dropped.
    @discardableResult
    func startPlanning(_ make: @escaping (CheckupStore) async -> CheckupPlan) -> Task<Void, Never>? {
        // A dry run while a disposal is underway would put up a sheet `run(_:)` must refuse.
        guard !isPlanning, pendingPlan == nil, canDriveModules else { return nil }
        dryRunsStarted += 1
        let request = PlanRequest(id: dryRunsStarted, screen: planScreen)
        planning = request
        let task = Task { [weak self] in
            guard let self else { return }
            let plan = await make(self)
            // A newer request (on a newer screen) owns the planning state: this one just goes away.
            guard planning?.id == request.id else { return }
            planning = nil
            // A new scan, a run or "완료" in the meantime makes the plan stale: no sheet over a screen it no longer
            // describes (confirming it would dispose of the old scan's items).
            if !plan.isEmpty, request.screen == planScreen { pendingPlan = plan }
        }
        planTask = task
        return task
    }

    /// Dry run for the confirmation sheet. Applies the area exclusions to the Cleanup selection first, so the plan is
    /// exactly what `run(_:)` executes; the included 잡동사니 area adds the user's own picks.
    public func plan() async -> CheckupPlan {
        for area in Area.allCases where !area.reviewOnly && !isIncluded(area) {
            for row in categoryRows(area) { cleanup.setCategory(row.id, selected: false) }
        }
        let selection = cleanupItemsInTileOrder.filter(cleanup.isSelected)
        let cleanupPlan = selection.isEmpty ? nil : await cleanup.plan(for: selection)
        let clutterPlan = isIncluded(.clutter) && clutter.selectedCount > 0 ? await clutter.plan() : nil
        let appsPlan = isIncluded(.applications) && !checkupLeftoverSelections.isEmpty
            ? await applications.plan(checkupLeftoverSelections, mode: .leftovers) : nil
        let performancePlan = isIncluded(.performance) && !checkupPerformanceSelection.isEmpty
            ? await performance.plan(for: checkupPerformanceSelection) : nil
        return makePlan(cleanup: cleanupPlan, clutter: clutterPlan, applications: appsPlan, performance: performancePlan, retry: false)
    }

    /// Dry run for "다시 시도" on items the last run did not dispose.
    public func retryPlan(_ ids: [LocationKey]) async -> CheckupPlan {
        let wanted = Set(ids)
        var cleanupPlan: DisposalPlan?
        let junk = cleanupItemsInTileOrder.filter { wanted.contains($0.id) }
        if !junk.isEmpty { cleanupPlan = await cleanup.plan(for: junk) }
        var clutterPlan: DisposalPlan?
        let files = clutter.result?.files.filter { wanted.contains($0.id) } ?? []
        if !files.isEmpty {
            clutter.clearSelection()
            for file in files { clutter.setSelected(file, true) }
            clutterPlan = await clutter.plan()
        }
        let selections = applications.leftovers.compactMap { group -> UninstallSelection? in
            let resources = group.resources.filter { wanted.contains($0.id) && runItems[$0.id]?.area == .applications }
            return resources.isEmpty ? nil : UninstallSelection(subject: .leftover(group), resources: resources)
        }
        let appsPlan = selections.isEmpty ? nil : await applications.plan(selections, mode: .leftovers)
        return makePlan(cleanup: cleanupPlan, clutter: clutterPlan, applications: appsPlan, retry: true)
    }

    /// Executes a plan the user confirmed. `diskFreeBefore` is the start-up disk's free space when the run started.
    /// Refused while a disposal is underway (`canDriveModules`): `CleanupStore.clean` and `ClutterStore.remove` cancel
    /// the store's running task first, which would stop that run half way. A disposal started on a module's screen
    /// while the run is busy elsewhere is waited for at that module's stage (`remaining(_:in:)`).
    public func run(_ plan: CheckupPlan, diskFreeBefore: ByteCount? = nil) {
        guard !plan.isEmpty, canDriveModules else { return }
        task?.cancel()
        if plan.isRetry {
            for id in plan.cleanup?.items.map(\.id) ?? [] { runResults[id] = nil }
            for id in plan.clutter?.items.map(\.id) ?? [] { runResults[id] = nil }
            for id in plan.applications?.userDisposal.items.map(\.id) ?? [] { runResults[id] = nil }
        } else {
            resetRun()
            runStartedAt = now()
            self.diskFreeBefore = diskFreeBefore
        }
        diskFreeAfter = nil
        activePlan = plan
        remember(plan)
        phase = .running
        let started = now()
        task = Task { [weak self] in
            guard let self, !Task.isCancelled else { return }
            let observedBefore = await sampleFree?()
            if !plan.isRetry, sampleFree != nil { self.diskFreeBefore = observedBefore }
            guard !Task.isCancelled else { return }
            if let p = plan.cleanup, !p.items.isEmpty {
                current = .cleanup
                if let rest = await remaining(p, in: .cleanup) {
                    cleanup.clean(rest, merging: plan.isRetry)
                    await cleanup.awaitTask()
                    collect(cleanup.itemResults, of: rest)
                }
            }
            if let p = plan.clutter, !p.items.isEmpty {
                current = .clutter
                if let rest = await remaining(p, in: .clutter) {
                    // A 잡동사니 report already on the store (a removal the user finished on 잡동사니's screen, or this
                    // checkup's first run before a retry) keeps its results: this removal joins it, so 잡동사니's done
                    // screen still shows everything that was moved.
                    clutter.remove(rest, merging: clutter.phase == .done)
                    await clutter.awaitTask()
                    collect(clutter.itemResults, of: rest)
                }
            }
            if let p = plan.applications {
                current = .applications
                await waitWhileDisposing(.applications, orScanning: true)
                applications.execute(p)
                await applications.awaitTask()
                if let r = applications.report, r.runID == p.runID {
                    collect(r.disposal.results + r.privilegedResults, of: p.userDisposal)
                }
                // A changed screen or a skipped subject still gets a result; it must never disappear from totals.
                for item in p.userDisposal.items where runResults[item.id] == nil {
                    runResults[item.id] = DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path,
                        method: item.method, outcome: .skipped, freedBytes: 0, failure: .refused(.changed(L("앱 상태가 바뀌었어요", "App state changed"))))
                }
            }
            if let p = plan.performance {
                current = .performance
                await waitWhileDisposing(.performance, orScanning: true)
                performance.run(p)
                await performance.awaitTask()
                performanceReport = performance.report
            }
            current = nil
            let end = now()
            runElapsed += end.timeIntervalSince(started)
            if let sampleFree {
                diskFreeAfter = await sampleFree()
                if let observedBefore, let diskFreeAfter { didMeasure?(observedBefore, diskFreeAfter) }
            }
            guard !Task.isCancelled else { return }
            runFinishedAt = end
            phase = .done
        }
    }

    /// Plans and runs the included areas without a sheet. Kept for older callers and tests; screens always show
    /// `plan()` in a `GlintConfirmSheet` first and call `run(_:)`.
    public func run() {
        Task { [weak self] in
            guard let self else { return }
            let plan = await plan()
            run(plan)
        }
    }

    /// Results of the plan that is running now: the finished stages and the items a stage took over from a disposal
    /// started on the module's screen, then the module stores' live results (filtered to the plan's items, so a
    /// module's earlier results never count).
    private var liveRunResults: [LocationKey: DisposalItemResult] {
        guard let plan = activePlan else { return [:] }
        let planned = Set(plan.filePlans.flatMap(\.items).map(\.id))
        var seen = runResults.filter { planned.contains($0.key) }
        let appResults = (applications.report?.disposal.results ?? []) + (applications.report?.privilegedResults ?? [])
        for r in cleanup.itemResults + clutter.itemResults + appResults where planned.contains(r.id) { seen[r.id] = r }
        return seen
    }

    /// Per-area progress while running: items finished / items planned.
    public func runProgress(_ area: Area) -> (completed: Int, total: Int)? {
        guard phase == .running, let entry = activePlan?.areas.first(where: { $0.id == area }) else { return nil }
        if area == .performance { return (performanceReport.map { $0.doneCount + $0.notDoneCount } ?? (current == .performance ? performance.runCompleted : 0), entry.itemCount) }
        let done = liveRunResults.keys.filter { runItems[$0]?.area == area }.count
        return (min(done, entry.itemCount), entry.itemCount)
    }

    /// Bytes the running plan holds for an area (a running tile keeps showing what it is cleaning).
    public func plannedBytes(_ area: Area) -> ByteCount? { activePlan?.areas.first { $0.id == area }?.bytes }

    /// Overall progress of the running plan.
    public var runningProgress: DisposalProgress? {
        guard phase == .running, let plan = activePlan else { return nil }
        let live = liveRunResults
        // A stage waiting for a module's own disposal shows no path: the one moving is not this run's.
        let path = waitingFor != nil ? nil : (current == .clutter ? clutter.removingProgress : cleanup.cleaningProgress)?.currentPath
        let performanceDone = performanceReport.map { $0.doneCount + $0.notDoneCount } ?? (current == .performance ? performance.runCompleted : 0)
        return DisposalProgress(completed: live.count + performanceDone, total: plan.itemCount, currentPath: current == .performance ? performance.currentStep : path,
                                freedBytes: live.values.reduce(0) { $0 + $1.freedBytes }, trashedBytes: 0)
    }

    /// "검토 ›" on a tile: prepares the module's review for the area and returns the module to show. A dry run still
    /// out is abandoned (`abandonPlanning()`): the review may change the selection it was planning.
    public func openReview(_ area: Area) -> Module {
        abandonPlanning()
        if area == .applications { applications.group = .leftovers }
        if !area.reviewOnly {
            cleanup.selectedCategoryID = categoryRows(area).first { !($0.result?.items.isEmpty ?? true) }?.id ?? categoryRows(area).first?.id
            cleanup.showsReview = cleanup.phase == .results
        }
        return area.module
    }

    /// "모두 검토": the whole Cleanup review (abandons a dry run still out, like `openReview(_:)`).
    public func openFullReview() -> Module {
        abandonPlanning()
        cleanup.selectedCategoryID = nil
        cleanup.showsReview = cleanup.phase == .results
        return .cleanup
    }

    /// The done screen calls this once `AppModel.refreshDisk()` returned the start-up disk's new free space.
    public func recordDiskFreeAfter(_ bytes: ByteCount?) { diskFreeAfter = bytes }

    public var report: Report? {
        guard phase == .done, runStartedAt != nil else { return nil }
        var areas: [Report.AreaResult] = []
        for area in Area.allCases {
            let keys = runItems.filter { $0.value.area == area }.map(\.key)
            let results = keys.compactMap { runResults[$0] }
            let refused = runRefused.values.filter { $0.area == area }.count
            guard !results.isEmpty || refused > 0 else { continue }
            let cleaned = results.filter { $0.outcome == .removed || $0.outcome == .trashed }
            let trashed = results.filter { $0.outcome == .trashed }
            areas.append(Report.AreaResult(
                id: area, cleanedCount: cleaned.count, skippedCount: results.count - cleaned.count + refused,
                freedBytes: results.reduce(0) { $0 + $1.freedBytes },
                trashedBytes: trashed.reduce(0) { $0 + (runItems[$1.id]?.bytes ?? 0) },
                permanentCount: results.filter { $0.outcome == .removed }.count, trashedCount: trashed.count,
                categoryCount: Set(keys.compactMap { runItems[$0]?.category }).count))
        }
        var failures: [Report.FailedItem] = runResults.values
            .filter { $0.outcome != .removed && $0.outcome != .trashed }
            .compactMap { r in
                guard let item = runItems[r.id] else { return nil }
                return Report.FailedItem(id: r.id, area: item.area, name: item.name, path: r.path, outcome: r.outcome,
                                         failure: r.failure, bytes: item.bytes, canRetry: true)
            }
        failures += runRefused.map { key, item in
            Report.FailedItem(id: key, area: item.area, name: item.name, path: item.path, outcome: .skipped, failure: nil,
                              bytes: item.bytes, canRetry: false)
        }
        failures.sort { ($0.area.rawValue, $0.path) < ($1.area.rawValue, $1.path) }
        let emptiedTrash = runResults.values.filter { r in
            r.outcome == .removed && runItems[r.id]?.category.map(isTrashCategory) == true
        }.count
        if let r = performanceReport {
            areas.append(Report.AreaResult(id: .performance, cleanedCount: r.doneCount, skippedCount: r.notDoneCount,
                freedBytes: r.freedBytes, trashedBytes: 0, permanentCount: 0, trashedCount: 0, categoryCount: 0))
        }
        let end = runFinishedAt ?? now()
        return Report(freedBytes: areas.reduce(0) { $0 + $1.freedBytes }, trashedBytes: areas.reduce(0) { $0 + $1.trashedBytes },
                      cleanedCount: areas.reduce(0) { $0 + $1.cleanedCount }, skippedCount: areas.reduce(0) { $0 + $1.skippedCount },
                      duration: runElapsed, finishedAt: end,
                      diskFreeBefore: diskFreeBefore, diskFreeAfter: diskFreeAfter, areas: areas, failures: failures,
                      emptiedTrashCount: emptiedTrash, performance: performanceReport)
    }

    public var runTotals: RunResult {
        let r = report
        return RunResult(freedBytes: r?.freedBytes ?? 0, trashedBytes: r?.trashedBytes ?? 0, failed: r?.skippedCount ?? 0)
    }

    /// Excluded areas that still hold something worth a look ("다음에 해 볼 만한 것").
    public var suggestions: [Area] {
        Area.allCases.filter { !isIncluded($0) && (bytes($0) > 0 || count($0) > 0) }
    }

    /// This month's deletion log (the audit trail every disposal writes).
    public var deletionLogURL: URL {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: runFinishedAt ?? now())
        return AppPaths.deletionLog(year: c.year ?? 2026, month: c.month ?? 1)
    }

    public func revealDeletionLog() async {
        await services.workspace.revealInFinder([deletionLogURL])
    }

    // MARK: Stages

    /// Waits while `module`'s store runs a disposal this checkup did not start (and, `orScanning`, a scan): driving the
    /// store now would cancel it half way. A disposal is named on the bars (`waitingFor`). The store's task always
    /// ends its run phase (done, or idle / results when cancelled), so the loop ends with it.
    private func waitWhileDisposing(_ module: Module, orScanning scans: Bool = false) async {
        func disposing() -> Bool { isModuleBusy(module, scans: false) }
        func scanning() -> Bool { scans && isModuleBusy(module, scans: true) }
        while !Task.isCancelled, disposing() || scanning() {
            waitingFor = disposing() ? module : nil
            await awaitModule(module)
            await Task.yield()
        }
        // A cancelled wait (`stop()`) leaves the state to whoever cancelled it.
        if !Task.isCancelled { waitingFor = nil }
    }

    /// The part of a run stage's plan still to run, nil when nothing is left. A disposal started on the module's screen
    /// meanwhile finishes first; the items it already removed or moved to the Trash keep its result (they are where
    /// this run's sheet said they would go, and are never disposed twice), the rest run as planned. The store's
    /// results only hold runs since this checkup's scan (the scan reset both stores), so nothing older counts.
    private func remaining(_ plan: DisposalPlan, in module: Module) async -> DisposalPlan? {
        await waitWhileDisposing(module)
        let planned = Set(plan.items.map(\.id))
        let disposed = (module == .clutter ? clutter.itemResults : cleanup.itemResults)
            .filter { planned.contains($0.id) && ($0.outcome == .removed || $0.outcome == .trashed) }
        guard !disposed.isEmpty else { return plan }
        for r in disposed { runResults[r.id] = r }
        applications.reconcileDisposedResources(disposed)
        let done = Set(disposed.map(\.id))
        var rest = plan
        rest.items = plan.items.filter { !done.contains($0.id) }
        guard !rest.items.isEmpty else { return nil }
        rest.estimatedBytes = rest.items.reduce(0) { $0 + $1.candidate.allocatedBytes }
        rest.trashBoundBytes = rest.items.reduce(0) { sum, item in
            if case .moveToTrash = item.method { sum + item.candidate.allocatedBytes } else { sum }
        }
        return rest
    }

    /// A stage's results, by key: only the items its own plan ran (a merged module report also holds the user's).
    private func collect(_ results: [DisposalItemResult], of plan: DisposalPlan) {
        let planned = Set(plan.items.map(\.id))
        let ownResults = results.filter { planned.contains($0.id) }
        for r in ownResults { runResults[r.id] = r }
        applications.reconcileDisposedResources(ownResults)
    }

    // MARK: Helpers

    /// Every Cleanup item in tile order: area by area (the tiles, the stage rows), then catalog category order, then
    /// the scan's own order inside a category; anything in a category no area lists comes last, by category id.
    /// Plans are built from this, never from `CleanupStore.selectedCandidates`, which follows the order of its results
    /// dictionary (Swift seeds hashing per process, so the same scan planned in a different order on every launch).
    /// One order means the sheet, the run and its progress walk the areas as the screen lists them, and the same
    /// selection always makes the same plan.
    private var cleanupItemsInTileOrder: [JunkItem] {
        var ordered: [JunkItem] = []
        var listed = Set<String>()
        for area in Area.allCases where !area.reviewOnly {
            for row in categoryRows(area) where listed.insert(row.id).inserted {
                ordered += cleanup.items(in: row.id)
            }
        }
        for category in cleanup.results.keys.sorted() where !listed.contains(category) && !Self.isExcluded(category) {
            ordered += cleanup.items(in: category)
        }
        return ordered
    }

    private func resetRun() {
        runItems = [:]
        runResults = [:]
        runRefused = [:]
        activePlan = nil
        performanceReport = nil
        runStartedAt = nil
        runFinishedAt = nil
        runElapsed = 0
        diskFreeBefore = nil
        diskFreeAfter = nil
    }

    private func area(of candidate: Candidate) -> (Area, String?) {
        switch candidate.origin {
        case .junk(let category):
            let group = cleanup.definition(category)?.group ?? ""
            return (Area.containing(group: group) ?? .systemJunk, category)
        case .application, .leftover:
            return (.applications, nil)
        default:
            return (.clutter, nil)
        }
    }

    /// A category of the Trash itself (catalog group `trash`), as opposed to the 휴지통 area's app-data rows.
    private func isTrashCategory(_ category: String) -> Bool {
        cleanup.definition(category)?.group == GlintJunkCatalog.Group.trash
    }

    private func displayName(_ candidate: Candidate) -> String {
        if case .junk(let category) = candidate.origin,
           let item = cleanup.items(in: category).first(where: { $0.id == candidate.id }) {
            return item.displayName
        }
        return candidate.name
    }

    private func remember(_ plan: CheckupPlan) {
        for p in plan.filePlans {
            for item in p.items {
                let (a, category) = area(of: item.candidate)
                runItems[item.id] = RunItem(area: a, category: category, name: displayName(item.candidate),
                                            path: item.candidate.path, bytes: item.candidate.allocatedBytes)
            }
            for refused in p.refused where runItems[refused.candidateID] == nil {
                let source = cleanup.results.values.flatMap(\.items).first { $0.id == refused.candidateID }
                runRefused[refused.candidateID] = RunItem(area: source.map { area(of: $0.candidate).0 } ?? .clutter,
                                                          category: source?.category, name: source?.displayName ?? refused.path,
                                                          path: refused.path, bytes: source?.allocatedBytes ?? 0)
            }
            for c in p.needsAdmin where runItems[c.id] == nil {
                runRefused[c.id] = RunItem(area: area(of: c).0, category: nil, name: displayName(c), path: c.path, bytes: c.allocatedBytes)
            }
        }
    }

    private func makePlan(cleanup cleanupPlan: DisposalPlan?, clutter clutterPlan: DisposalPlan?,
                          applications appsPlan: UninstallPlan? = nil, performance performancePlan: PerformanceStore.Plan? = nil,
                          retry: Bool) -> CheckupPlan {
        var areas: [Area: CheckupPlan.AreaPlan] = [:]
        var categories: [Area: Set<String>] = [:]
        var permanentCount = 0, trashCount = 0
        var permanentBytes: ByteCount = 0, trashBytes: ByteCount = 0
        var emptyTrashCount = 0, emptyTrashBytes: ByteCount = 0
        var refused = 0
        for p in [cleanupPlan, clutterPlan, appsPlan?.userDisposal].compactMap({ $0 }) {
            refused += p.refused.count + p.needsAdmin.count
            for item in p.items {
                let (a, category) = area(of: item.candidate)
                var entry = areas[a] ?? .init(id: a, categoryCount: 0, itemCount: 0, bytes: 0, trashCount: 0)
                entry.itemCount += 1
                entry.bytes += item.candidate.allocatedBytes
                if case .moveToTrash = item.method {
                    entry.trashCount += 1
                    trashCount += 1
                    trashBytes += item.candidate.allocatedBytes
                } else {
                    permanentCount += 1
                    permanentBytes += item.candidate.allocatedBytes
                    if let category, isTrashCategory(category) {
                        emptyTrashCount += 1
                        emptyTrashBytes += item.candidate.allocatedBytes
                    }
                }
                if let category { categories[a, default: []].insert(category) }
                areas[a] = entry
            }
        }
        if let p = performancePlan, !p.isEmpty {
            areas[.performance] = .init(id: .performance, categoryCount: 0, itemCount: p.stepCount, bytes: 0, trashCount: 0)
            refused += p.refusedCount
        }
        let ordered = Area.allCases.compactMap { a -> CheckupPlan.AreaPlan? in
            guard var entry = areas[a] else { return nil }
            entry.categoryCount = categories[a]?.count ?? 0
            return entry
        }
        return CheckupPlan(id: cleanupPlan?.runID ?? clutterPlan?.runID ?? UUID(), cleanup: cleanupPlan, clutter: clutterPlan,
                           applications: appsPlan, performance: performancePlan,
                           isRetry: retry, areas: ordered, itemCount: permanentCount + trashCount + (performancePlan?.stepCount ?? 0),
                           estimatedBytes: permanentBytes + trashBytes, permanentCount: permanentCount,
                           permanentBytes: permanentBytes, trashCount: trashCount, trashBytes: trashBytes,
                           refusedCount: refused, emptyTrashCount: emptyTrashCount, emptyTrashBytes: emptyTrashBytes)
    }
}
