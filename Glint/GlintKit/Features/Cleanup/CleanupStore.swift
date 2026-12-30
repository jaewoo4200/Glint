import Foundation
import GlintCore
import Observation

/// The Cleanup module's state machine: idle → scanning → results → (review) → cleaning → done.
/// One store per window; owns the running scan or disposal task and cancels it when a new one starts.
/// Every number a screen shows comes from a property here (DESIGN.md §12.2): views never re-add.
@Observable
public final class CleanupStore {
    public enum Phase: Equatable {
        case idle
        case scanning
        case results
        case cleaning
        case done
    }

    /// Review table order (the panel header's sort menu and the table's size column).
    public enum SortKey: String, CaseIterable, Sendable {
        case size, name, date
    }

    public struct CategoryRow: Identifiable, Equatable {
        public var id: String
        public var group: String
        public var result: JunkCategoryResult?
        public var isScanning: Bool
        public var selectedBytes: ByteCount
        public var selectedCount: Int
        public var selection: SelectionState

        public var totalBytes: ByteCount { result?.totalBytes ?? 0 }
        public var itemCount: Int { result?.items.count ?? 0 }
        /// The category could not be read (Full Disk Access, plain permissions or a listing that failed): shown even
        /// with no items.
        public var isBlocked: Bool {
            result?.access == .tccDenied || result?.access == .posixDenied || result?.access == .unreadable
        }
    }

    /// One catalog group (시스템 정크, Xcode 정크, 개발자 캐시, 휴지통, 메일 · 기기 백업) with its categories.
    public struct GroupRow: Identifiable, Equatable {
        public var id: String
        public var categories: [CategoryRow]
        public var totalBytes: ByteCount
        public var itemCount: Int
        public var selectedBytes: ByteCount
        public var selectedCount: Int
        public var smartSelectedBytes: ByteCount
        public var smartSelectedCount: Int
        public var selection: SelectionState
    }

    public enum StageState: Equatable {
        case done(ByteCount)
        case active(ByteCount)
        case waiting
    }

    /// One arc of the scanning ring and one row of the stage list: a catalog group (the ring and the list can never
    /// disagree because both read this).
    public struct ScanStage: Identifiable, Equatable {
        public var id: String
        public var state: StageState
        /// 0...1, the arc fill: finished categories of the group, plus half a category while one is running.
        public var fraction: Double
    }

    /// One arc of the cleaning ring and one row of its stage list: a catalog group of the running plan, so the
    /// cleaning screen keeps the scan's "ring = stages" rule (both read this).
    public struct CleaningStage: Identifiable, Equatable {
        public var id: String
        /// Items of the plan in this group, and how many of them the run has finished (any outcome).
        public var total: Int
        public var completed: Int
        /// Freed plus moved to the Trash so far (the done rows' measure).
        public var bytes: ByteCount
        /// The run is on one of this group's items right now.
        public var isCurrent: Bool

        public var fraction: Double { total == 0 ? 1 : min(1, Double(completed) / Double(total)) }

        public var state: StageState {
            if completed >= total { return .done(bytes) }
            return completed > 0 || isCurrent ? .active(bytes) : .waiting
        }
    }

    /// Per-category outcome on the done screen. `bytes` = freed + moved to the Trash, so the rows add up to
    /// `report.freedBytes + report.trashedBytes`. `count` is the items disposed in full; an item removed only in part
    /// is `partialCount` (its freed bytes count, the item does not), one skipped or failed is `notDoneCount`.
    public struct DoneRow: Identifiable, Equatable {
        public var id: String
        public var count: Int
        public var bytes: ByteCount
        public var trashedCount: Int
        public var notDoneCount: Int
        public var partialCount = 0

        /// Every item of the category was disposed in full (the row's check; "N개 완료" counts these rows).
        public var isComplete: Bool { notDoneCount == 0 && partialCount == 0 }
    }

    /// What the confirmation sheet lists, computed from a dry-run plan.
    public struct PlanSummary: Equatable {
        public struct Category: Identifiable, Equatable {
            public var id: String
            public var count: Int
            public var bytes: ByteCount
            public var trashCount: Int
            /// Bytes of the items moved to the Trash (the rest is removed for good).
            public var trashBytes: ByteCount = 0
        }

        public var itemCount: Int
        public var bytes: ByteCount
        public var trashCount: Int
        public var trashBytes: ByteCount
        public var permanentCount: Int
        public var permanentBytes: ByteCount
        public var categories: [Category]
        public var refused: [RefusedItem]
        public var needsAdmin: [Candidate]
    }

    /// "다음에 해 볼 만한 것": a category whose items are still there because Glint never picks them on its own.
    public struct Suggestion: Identifiable, Equatable {
        public var id: String
        public var bytes: ByteCount
        public var itemCount: Int
    }

    public private(set) var phase: Phase = .idle
    public private(set) var progress: JunkScanProgress?
    public private(set) var results: [String: JunkCategoryResult] = [:] {
        didSet { resultsRevision &+= 1 }
    }
    public private(set) var finishedAt: Date?
    public private(set) var fullDiskAccess: FullDiskAccessStatus = .unknown
    public private(set) var lastError: GlintError?
    /// Selected items (by location key). Starts as the smart selection after a scan.
    public private(set) var selected: Set<LocationKey> = []
    public private(set) var cleaningProgress: DisposalProgress?
    public private(set) var report: DisposalReport?
    public private(set) var itemResults: [DisposalItemResult] = []
    public var includeTrashInRecommended: Bool
    public var preset: CleanupPreset
    public var alwaysTrash: Bool

    /// Results are on screen as the full review (left categories, right table) instead of the summary.
    public var showsReview = false
    /// The category whose items fill the review table (nil: the first visible one).
    public var selectedCategoryID: String?
    /// Toolbar search over the review table: name or path, case- and diacritic-insensitive.
    public var searchText = ""
    public var sortKey: SortKey = .size
    public var sortAscending = false
    /// The last finished Cleanup scan (last-scans document), for the idle screen.
    public private(set) var lastScan: ModuleScanSummary?
    /// Wall-clock start and end of the running / last scan (remaining-time estimate, "38초 걸림").
    public private(set) var scanStartedAt: Date?
    public private(set) var scanEndedAt: Date?
    /// The categories the scan on screen was asked for (set when a scan starts). While that scan or its results are
    /// up, rows, groups, stages and totals keep this scope: a category switched off in Settings meanwhile is never
    /// hidden from the tiles and the review while the selection, the bar and the plan still count it (§12.2). The
    /// idle screen and the next scan follow Settings.
    public private(set) var scannedCategoryIDs: [String]?
    /// The scan on screen was stopped before it read every category (중지 / Esc): the results say so, name the groups
    /// it never reached and mark the group it was cut off in (DESIGN.md §12.1: say what was done). Cleared by a new
    /// scan and 처음으로.
    public private(set) var scanWasStopped = false
    /// The start-up disk's free space (`VolumeUsage.free`, the sidebar footer's number) when the run started, and
    /// once the done screen re-read it after the hero's sequence: the done screen's "여유 공간 A → B" and its disk
    /// panel (§12.2: the footer's quantity, never the purgeable-inclusive "available for important usage" the
    /// disposal report measures). nil when the run was not started from this module's sheet (점검 drives it).
    public private(set) var diskFreeBefore: ByteCount?
    public private(set) var diskFreeAfter: ByteCount?

    @ObservationIgnored var didMeasure: ((Int64, Int64) -> Void)?
    @ObservationIgnored var sampleFree: (() async -> ByteCount?)?
    private let services: Services
    private let defaults: UserDefaults
    private var task: Task<Void, Never>?
    private let catalog: [JunkCategoryDefinition]
    /// Allocated bytes of every item of the current run's plans (a Trash move reports 0 freed bytes).
    private(set) var excludedCount = 0
    var plannedTotal: ByteCount { plannedBytes.values.reduce(0, +) }
    private var plannedBytes: [LocationKey: ByteCount] = [:]
    /// Catalog group and path of every item of the running plan (the cleaning ring and its stage list).
    private var plannedGroups: [LocationKey: (group: String, path: String)] = [:]
    /// Bumped on every change of `results` (the review table's caches key on it).
    @ObservationIgnored private var resultsRevision = 0
    /// The review table's listed items per category, kept until the results, the search or the order change.
    @ObservationIgnored private var visibleCache: [String: (key: VisibleKey, items: [JunkItem])] = [:]
    /// Formatted review-table rows by item, made once per result set (a check only rebuilds the flag).
    @ObservationIgnored private var tableRowCache: [LocationKey: CleanupTableRow] = [:]
    @ObservationIgnored private var tableRowRevision = -1
    /// Bumped when the categories switched off in Settings change. The set lives in UserDefaults, which observation
    /// does not see, so `disabledCategories` reads this to make the idle screen redraw.
    private var disabledRevision = 0
    @ObservationIgnored private var lastDisabled: Set<String> = []
    @ObservationIgnored nonisolated(unsafe) private var defaultsObserver: (any NSObjectProtocol)?

    private struct VisibleKey: Equatable {
        var query: String
        var sortKey: SortKey
        var ascending: Bool
        var revision: Int
    }

    public init(services: Services, defaults: UserDefaults = .standard) {
        self.services = services
        self.defaults = defaults
        catalog = services.junk.catalog
        includeTrashInRecommended = defaults.bool(forKey: PrefKey.includeTrashInRecommended.rawValue)
        preset = CleanupPreset.read(defaults)
        alwaysTrash = defaults.object(forKey: PrefKey.alwaysTrash.rawValue) as? Bool ?? true
        lastDisabled = Self.readDisabled(defaults, catalog)
        // Settings › 스캔 범위 writes the switched-off categories straight to UserDefaults (posted on the writer's thread).
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                                  queue: nil) { [weak self] _ in
            let store = self
            Task { @MainActor in store?.disabledMayHaveChanged() }
        }
    }

    deinit {
        if let defaultsObserver { NotificationCenter.default.removeObserver(defaultsObserver) }
    }

    // MARK: Catalog and settings

    /// Categories switched off in Settings (UserDefaults is the source; `disabledRevision` makes reads observable).
    public var disabledCategories: Set<String> {
        get {
            _ = disabledRevision
            return Self.readDisabled(defaults, catalog)
        }
        set {
            CleanupScanScope.write(newValue, to: defaults, catalog: catalog)
            disabledMayHaveChanged()
        }
    }

    private static func readDisabled(_ defaults: UserDefaults, _ catalog: [JunkCategoryDefinition]) -> Set<String> {
        CleanupScanScope.disabled(defaults, catalog: catalog)
    }

    /// Re-reads the switched-off set after any defaults change and bumps the revision only when it changed, so the
    /// idle screen's scope and its "설정에서 끈 카테고리" follow Settings at once (results keep their scan's scope).
    private func disabledMayHaveChanged() {
        let now = Self.readDisabled(defaults, catalog)
        guard now != lastDisabled else { return }
        lastDisabled = now
        disabledRevision &+= 1
    }

    public var enabledCategories: [JunkCategoryDefinition] {
        let disabled = disabledCategories
        return catalog.filter { def in
            guard !disabled.contains(def.id) else { return false }
            if preset == .advanced { return true }
            if case .tool = def.disposal { return false }
            return def.group != GlintJunkCatalog.Group.trash && def.helperKind == nil
        }
    }

    /// Categories switched off in Settings, in catalog order (idle screen).
    public var disabledDefinitions: [JunkCategoryDefinition] {
        let disabled = disabledCategories
        return catalog.filter { disabled.contains($0.id) }
    }

    /// The scope the screens describe: the scan's while it or its results are up (`scannedCategoryIDs`), else what
    /// Settings has switched on (the idle screen, the next scan).
    private var scopeCategories: [JunkCategoryDefinition] {
        guard phase != .idle, let ids = scannedCategoryIDs else { return enabledCategories }
        let scanned = Set(ids)
        return catalog.filter { scanned.contains($0.id) }
    }

    public var groups: [String] {
        var seen: [String] = []
        for def in scopeCategories where !seen.contains(def.group) { seen.append(def.group) }
        return seen
    }

    public func definition(_ id: String) -> JunkCategoryDefinition? { catalog.first { $0.id == id } }

    public func categories(inGroup group: String) -> [JunkCategoryDefinition] {
        scopeCategories.filter { $0.group == group }
    }

    /// Enabled categories that read nothing without Full Disk Access (the idle screen's permission panel).
    public var categoriesNeedingFullDiskAccess: [JunkCategoryDefinition] {
        enabledCategories.filter(\.requiresFullDiskAccess)
    }

    // MARK: Copy (Korean names, symbols and the one-line reasons; CleanupCopy holds the tables)

    public func title(forCategory id: String) -> String { CleanupCopy.categoryTitle(id) }
    public func symbol(forCategory id: String) -> String { CleanupCopy.categorySymbol(id) }
    /// Why the category is safe to clean and what it leaves alone (review panel header).
    public func description(forCategory id: String) -> String { CleanupCopy.categoryDescription(id) }
    public func title(forGroup id: String) -> String { CleanupCopy.groupTitle(id) }
    public func symbol(forGroup id: String) -> String { CleanupCopy.groupSymbol(id) }
    /// The idle scope line of a group, from the categories the next scan reads (a category switched off in Settings
    /// is never named; switched on, it is).
    public func detail(forGroup id: String) -> String {
        CleanupCopy.groupDetail(id, enabled: Set(categories(inGroup: id).map(\.id)))
    }

    // MARK: Derived numbers

    private var allItems: [JunkItem] {
        scopeCategories.flatMap { results[$0.id]?.items ?? [] }
    }

    public var totalBytes: ByteCount { results.values.reduce(0) { $0 + $1.totalBytes } }
    public var totalItems: Int { results.values.reduce(0) { $0 + $1.items.count } }
    public var selectedBytes: ByteCount {
        results.values.reduce(0) { sum, r in sum + r.items.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.allocatedBytes } }
    }
    public var selectedCount: Int { selected.count }
    public var selectedCategoryCount: Int {
        results.values.filter { r in r.items.contains { selected.contains($0.id) } }.count
    }
    public var smartSelectedBytes: ByteCount { results.values.reduce(0) { $0 + $1.smartSelectedBytes } }
    public var smartSelectedCount: Int { results.values.reduce(0) { $0 + $1.items.filter(\.isSmartSelected).count } }
    public var smartSelectedCategoryCount: Int {
        results.values.filter { $0.items.contains(where: \.isSmartSelected) }.count
    }
    /// The current selection is exactly the smart one (the review's "Select" menu shows a check).
    public var isSmartSelection: Bool { selected == Set(allItems.filter(\.isSmartSelected).map(\.id)) }

    public var rows: [CategoryRow] {
        scopeCategories.map { def in
            let r = results[def.id]
            let items = r?.items ?? []
            let chosen = items.filter { selected.contains($0.id) }
            let state: SelectionState = items.isEmpty || chosen.isEmpty ? .none : (chosen.count == items.count ? .all : .some)
            return CategoryRow(id: def.id, group: def.group, result: r, isScanning: phase == .scanning && r == nil,
                               selectedBytes: chosen.reduce(0) { $0 + $1.allocatedBytes }, selectedCount: chosen.count,
                               selection: state)
        }
    }

    public func row(_ id: String) -> CategoryRow? { rows.first { $0.id == id } }

    /// Rows the review lists: categories with items, plus the ones that could not be read (they say why).
    public var visibleRows: [CategoryRow] { rows.filter { $0.itemCount > 0 || $0.isBlocked } }

    /// Scanned categories that found nothing (the review says how many it left out).
    public var emptyCategoryCount: Int { rows.filter { $0.result != nil && $0.itemCount == 0 && !$0.isBlocked }.count }

    public var groupRows: [GroupRow] {
        let all = rows
        return groups.map { group in
            let categories = all.filter { $0.group == group }
            let items = categories.flatMap { $0.result?.items ?? [] }
            let chosen = items.filter { selected.contains($0.id) }
            let smart = items.filter(\.isSmartSelected)
            let state: SelectionState = chosen.isEmpty ? .none : (chosen.count == items.count ? .all : .some)
            return GroupRow(id: group, categories: categories,
                            totalBytes: categories.reduce(0) { $0 + $1.totalBytes }, itemCount: items.count,
                            selectedBytes: chosen.reduce(0) { $0 + $1.allocatedBytes }, selectedCount: chosen.count,
                            smartSelectedBytes: smart.reduce(0) { $0 + $1.allocatedBytes }, smartSelectedCount: smart.count,
                            selection: state)
        }
    }

    /// The groups the results grid shows: with items, or with a category that could not be read (its tile says why).
    /// Empty: the scan found nothing to clean (the results screen shows its empty state, the bar offers 완료).
    public var listedGroups: [GroupRow] {
        groupRows.filter { $0.itemCount > 0 || $0.categories.contains(where: \.isBlocked) }
    }

    public func items(in category: String) -> [JunkItem] { results[category]?.items ?? [] }

    public func items(withIDs ids: Set<LocationKey>) -> [JunkItem] { allItems.filter { ids.contains($0.id) } }

    /// The category shown in the review table: the chosen one while it is listed, else the first listed one.
    public var currentCategoryID: String? {
        let visible = visibleRows
        if let id = selectedCategoryID, visible.contains(where: { $0.id == id }) { return id }
        return visible.first?.id
    }

    /// Left-column subtitle (DESIGN.md §10.4): "10개 중 8개 선택", "자동 선택 안 함", "실행 중이면 건너뜀".
    public func subtitle(for row: CategoryRow) -> String? {
        if row.itemCount == 0, row.result?.access == .tccDenied { return L("전체 디스크 접근 권한 필요", "Full Disk Access needed") }
        if row.itemCount == 0, row.result?.access == .posixDenied { return L("읽을 권한 없음", "No read access") }
        if row.itemCount == 0, row.result?.access == .unreadable { return L("목록을 읽지 못했어요", "Couldn’t read list") }
        if isSearching { return L("검색 결과 \(CleanupFormat.count(matchCount(in: row.id)))개", "\(CleanupFormat.count(matchCount(in: row.id))) matches") }
        switch row.selection {
        case .some: return L("\(CleanupFormat.count(row.itemCount))개 중 \(CleanupFormat.count(row.selectedCount))개 선택", "\(CleanupFormat.count(row.selectedCount)) of \(CleanupFormat.count(row.itemCount)) selected")
        case .all: return nil
        case .none:
            if CleanupCopy.neverAutoSelects(definition(row.id)) { return L("자동 선택 안 함", "Not preselected") }
            if items(in: row.id).contains(where: { $0.uncheckedReason == .ownerRunning }) { return L("실행 중이면 건너뜀", "Skip if running") }
            return nil
        }
    }

    // MARK: Search and sort

    public var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    /// The review table's rows: the category's items matching the search, in the chosen order.
    /// Kept per category until the results, the search or the order change, so a check (which re-renders the table)
    /// never filters and sorts the category again.
    public func visibleItems(in category: String) -> [JunkItem] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Reading the results here also registers the view's dependency on them when the cache answers.
        var list = items(in: category)
        let key = VisibleKey(query: query, sortKey: sortKey, ascending: sortAscending, revision: resultsRevision)
        if let hit = visibleCache[category], hit.key == key { return hit.items }
        if !query.isEmpty {
            list = list.filter { $0.displayName.localizedStandardContains(query) || $0.candidate.path.localizedStandardContains(query) }
        }
        list = CleanupTableOrder.sorted(list, by: sortKey, ascending: sortAscending)
        visibleCache[category] = (key, list)
        return list
    }

    /// The review table's rows for a category: the listed items with their texts (path, size, date, badge) formatted
    /// once per result set; a check only rebuilds the flag of its row.
    func tableRows(in category: String) -> [CleanupTableRow] {
        if tableRowRevision != resultsRevision {
            tableRowCache = [:]
            tableRowRevision = resultsRevision
        }
        return visibleItems(in: category).map { item in
            let checked = selected.contains(item.id)
            if let row = tableRowCache[item.id] { return row.checked == checked ? row : row.with(checked: checked) }
            let row = CleanupTableRow.make(item, checked: checked)
            tableRowCache[item.id] = row
            return row
        }
    }

    /// Items of the category that match the search (left column subtitle while searching).
    public func matchCount(in category: String) -> Int { isSearching ? visibleItems(in: category).count : items(in: category).count }

    /// Sort menu: size and date default to biggest / newest first, names to 가나다 order.
    public func setSort(_ key: SortKey) {
        sortKey = key
        sortAscending = key == .name
    }

    // MARK: Scan

    public func startScan() {
        task?.cancel()
        // The menu bar (점검) can start a scan while a dry run is out or the sheet is up: both describe the old scan.
        abandonPlanning()
        results = [:]
        visibleCache = [:]
        selected = []
        diskFreeBefore = nil
        diskFreeAfter = nil
        report = nil
        itemResults = []
        plannedBytes = [:]
        plannedGroups = [:]
        progress = nil
        lastError = nil
        showsReview = false
        selectedCategoryID = nil
        searchText = ""
        scanStartedAt = Date()
        scanEndedAt = nil
        scanWasStopped = false
        heldPhase = nil
        confirmedPlan = nil
        let scope = enabledCategories.map(\.id)
        scannedCategoryIDs = scope
        phase = .scanning
        let request = JunkScanRequest(categories: scope, ignore: .empty(),
                                      fullDiskAccess: fullDiskAccess, includeTrashInRecommended: preset == .advanced && includeTrashInRecommended)
        task = Task { [weak self] in
            guard let self else { return }
            fullDiskAccess = await services.permissions.fullDiskAccess()
            let ignore: IgnoreMatcher
            do { ignore = try await services.ignoreList.load() } catch let error as GlintError {
                lastError = error
                ignore = .empty()
            } catch {
                lastError = .ignoreListUnavailable(path: "")
                ignore = .empty()
            }
            var request = request
            request.ignore = ignore
            request.fullDiskAccess = fullDiskAccess
            for await event in services.junk.scan(request) {
                if Task.isCancelled { break }
                switch event {
                case .categoryStarted: break
                case .progress(let p): progress = p
                case .categoryFinished(let r):
                    results[r.id] = r
                    for item in r.items where item.isSmartSelected { selected.insert(item.id) }
                case .finished(let r):
                    finishedAt = r.finishedAt
                    scanEndedAt = Date()
                    holdFinishedScreen(.scanning)
                    phase = .results
                    progress = nil
                    let summary = ModuleScanSummary(module: .cleanup, finishedAt: r.finishedAt, totalBytes: r.totalBytes,
                                                    itemCount: r.categories.reduce(0) { $0 + $1.items.count })
                    lastScan = summary
                    try? await services.lastScans.save(Self.merge(await (try? services.lastScans.load()) ?? [], summary))
                }
            }
            if phase == .scanning { phase = results.isEmpty ? .idle : .results }
        }
    }

    /// Waits for the running scan or disposal task (점검 drives the module stores this way).
    public func awaitTask() async { await task?.value }

    public func cancelScan() {
        let stoppedEarly = phase == .scanning
        task?.cancel()
        task = nil
        abandonPlanning()
        scanWasStopped = stoppedEarly && !results.isEmpty
        phase = results.isEmpty ? .idle : .results
        progress = nil
        scanEndedAt = Date()
    }

    /// Groups of the stopped scan it never reached (no category of theirs came back): the results name them.
    public var unscannedGroups: [String] {
        guard scanWasStopped else { return [] }
        return groups.filter { group in !categories(inGroup: group).contains { results[$0.id] != nil } }
    }

    /// Groups the stopped scan was cut off in: some of their categories came back, not all (their tile says so).
    public var partlyScannedGroups: Set<String> {
        guard scanWasStopped else { return [] }
        return Set(groups.filter { group in
            let defs = categories(inGroup: group)
            let read = defs.filter { results[$0.id] != nil }.count
            return read > 0 && read < defs.count
        })
    }

    public func startOver() {
        task?.cancel()
        task = nil
        abandonPlanning()
        results = [:]
        visibleCache = [:]
        scannedCategoryIDs = nil
        selected = []
        diskFreeBefore = nil
        diskFreeAfter = nil
        report = nil
        itemResults = []
        plannedBytes = [:]
        plannedGroups = [:]
        progress = nil
        cleaningProgress = nil
        showsReview = false
        selectedCategoryID = nil
        searchText = ""
        heldPhase = nil
        confirmedPlan = nil
        scanWasStopped = false
        phase = .idle
    }

    /// Reads the last Cleanup summary from the last-scans document (idle screen).
    public func loadLastScan() async {
        let all = (try? await services.lastScans.load()) ?? []
        lastScan = all.filter { $0.module == .cleanup }.max { $0.finishedAt < $1.finishedAt }
    }

    // MARK: Scan progress (ring + stage rows + found-so-far numeral)

    /// Found so far: finished categories plus the running category's running total.
    public var foundSoFarBytes: ByteCount {
        var sum = totalBytes
        if let p = progress, results[p.category] == nil { sum += p.bytesFound }
        return sum
    }

    public var foundSoFarCount: Int {
        var sum = totalItems
        if let p = progress, results[p.category] == nil { sum += p.itemsFound }
        return sum
    }

    public var scanStages: [ScanStage] {
        groups.map { group in
            let defs = categories(inGroup: group)
            let finished = defs.filter { results[$0.id] != nil }
            let bytes = finished.reduce(0) { $0 + (results[$1.id]?.totalBytes ?? 0) }
            let running = progress.flatMap { p in defs.contains { $0.id == p.category } && results[p.category] == nil ? p : nil }
            if !defs.isEmpty, finished.count == defs.count { return ScanStage(id: group, state: .done(bytes), fraction: 1) }
            if finished.isEmpty, running == nil { return ScanStage(id: group, state: .waiting, fraction: 0) }
            let fraction = (Double(finished.count) + (running == nil ? 0 : 0.5)) / Double(max(defs.count, 1))
            return ScanStage(id: group, state: .active(bytes + (running?.bytesFound ?? 0)), fraction: fraction)
        }
    }

    /// Overall scan fraction over categories (0...1).
    public var scanFraction: Double {
        let defs = scopeCategories
        guard !defs.isEmpty else { return 0 }
        let finished = defs.filter { results[$0.id] != nil }.count
        let running = progress.map { results[$0.category] == nil } ?? false
        return min(1, (Double(finished) + (running ? 0.5 : 0)) / Double(defs.count))
    }

    public var finishedStageCount: Int { scanStages.filter { $0.fraction >= 1 }.count }

    /// The group being read right now (scanning title).
    public var activeGroup: String? {
        if let p = progress, let def = definition(p.category) { return def.group }
        return scanStages.first { $0.fraction < 1 }?.id
    }

    /// Seconds left, from the wall-clock pace so far; nil until there is enough to estimate.
    public func remainingSeconds(now: Date = Date()) -> Int? {
        guard let start = scanStartedAt else { return nil }
        let fraction = scanFraction
        guard fraction >= 0.05, fraction < 1 else { return nil }
        let elapsed = now.timeIntervalSince(start)
        return max(1, Int((elapsed * (1 - fraction) / fraction).rounded()))
    }

    /// Wall-clock length of the last scan in whole seconds.
    public var scanDurationSeconds: Int? {
        guard let start = scanStartedAt, let end = scanEndedAt else { return nil }
        return max(1, Int(end.timeIntervalSince(start).rounded()))
    }

    // MARK: Selection

    public func isSelected(_ item: JunkItem) -> Bool { selected.contains(item.id) }

    public func setSelected(_ item: JunkItem, _ on: Bool) {
        if on { selected.insert(item.id) } else { selected.remove(item.id) }
    }

    public func toggle(_ item: JunkItem) { setSelected(item, !isSelected(item)) }

    /// Tri-state category click: anything selected → clear all; nothing → select all.
    public func toggleCategory(_ id: String) {
        let items = items(in: id)
        if items.contains(where: { selected.contains($0.id) }) {
            for i in items { selected.remove(i.id) }
        } else {
            for i in items { selected.insert(i.id) }
        }
    }

    public func setCategory(_ id: String, selected on: Bool) {
        for i in items(in: id) { if on { selected.insert(i.id) } else { selected.remove(i.id) } }
    }

    /// Tri-state group click, same rule as a category: anything selected → clear the group; nothing → select it all.
    public func toggleGroup(_ group: String) {
        let items = categories(inGroup: group).flatMap { self.items(in: $0.id) }
        if items.contains(where: { selected.contains($0.id) }) {
            for i in items { selected.remove(i.id) }
        } else {
            for i in items { selected.insert(i.id) }
        }
    }

    public func applySmartSelection() {
        selected = Set(results.values.flatMap(\.items).filter(\.isSmartSelected).map(\.id))
    }

    /// The results tile's include toggle reads the selection itself, so the results screen, its bar, the review and
    /// the run all speak of one selection: a group is included while anything in it is selected.
    public func isGroupIncluded(_ group: String) -> Bool {
        categories(inGroup: group).contains { def in items(in: def.id).contains { selected.contains($0.id) } }
    }

    /// Include toggle of a results tile, Checkup's rule: in = the group's smart selection, out = nothing of the group.
    /// A group Glint never picks on its own (휴지통, 기기 백업) has nothing to include this way: its tile says
    /// "직접 골라 주세요" and its toggle opens the review, where the user checks items one by one. Selecting a whole
    /// Trash from the grid would also take what Glint itself moved there in the last 30 days, which the catalog's
    /// `.notTrashedByGlintWithin(days: 30)` rule protects.
    public func setGroupIncluded(_ group: String, _ on: Bool) {
        let items = categories(inGroup: group).flatMap { self.items(in: $0.id) }
        if on {
            for i in items where i.isSmartSelected { selected.insert(i.id) }
        } else {
            for i in items { selected.remove(i.id) }
        }
    }

    public func selectAll(_ on: Bool) {
        selected = on ? Set(results.values.flatMap(\.items).map(\.id)) : []
    }

    /// "똑똑하게" in the review's select menu: the smart selection for the listed (search-matching) items.
    public func applySmartSelection(in category: String) {
        for i in visibleItems(in: category) { setSelected(i, i.isSmartSelected) }
    }

    /// "모두 선택" / "모두 해제" for the listed (search-matching) items of one category.
    public func selectAll(_ on: Bool, in category: String) {
        for i in visibleItems(in: category) { setSelected(i, on) }
    }

    /// "큰 것부터 N개": the N largest listed items of the category, nothing else in it.
    public func selectLargest(_ count: Int, in category: String) {
        let listed = visibleItems(in: category)
        let largest = Set(listed.sorted { $0.allocatedBytes != $1.allocatedBytes ? $0.allocatedBytes > $1.allocatedBytes : $0.id < $1.id }
            .prefix(max(count, 0)).map(\.id))
        for i in listed { setSelected(i, largest.contains(i.id)) }
    }

    /// The checked items in catalog order (group by group, category by category), so a run disposes one group after
    /// another in the order the cleaning screen lists them (§10.9: the ring and the stage list say the same thing);
    /// helper-routed items (the last group) go last, as the engine sends them in one batch at the end.
    public var selectedCandidates: [Candidate] {
        let ordered = catalog.compactMap { results[$0.id] }
        let known = Set(catalog.map(\.id))
        let rest = results.values.filter { !known.contains($0.id) }.sorted { $0.id < $1.id }
        return (ordered + rest).flatMap(\.items).filter { selected.contains($0.id) }.map(\.candidate)
    }

    // MARK: Finder, ignore list, permissions

    /// Reveals the items that are files; a tool row (a snapshot) has no file and is left out (`canReveal`).
    public func revealInFinder(_ items: [JunkItem]) async {
        let files = items.filter(canReveal)
        guard !files.isEmpty else { return }
        await services.workspace.revealInFinder(files.map { URL(filePath: $0.candidate.path) })
    }

    /// Quick Look of the highlighted review rows (Space, double-click, "훑어보기"): read-only, never a disposal.
    /// Tool rows have nothing to preview and are left out.
    public func quickLook(_ items: [JunkItem]) async {
        let files = items.filter(canReveal)
        guard !files.isEmpty else { return }
        await services.workspace.quickLook(files.map { URL(filePath: $0.candidate.path) })
    }

    /// Adds path rules for the items (Settings › 무시 목록 lists them under 정리) and drops them from the results.
    public func addToIgnoreList(_ items: [JunkItem]) async {
        guard !items.isEmpty else { return }
        do {
            try await services.ignoreList.add(items.map { IgnoreRule(addedFrom: .cleanup, target: .path($0.id)) })
        } catch {
            lastError = error
            return
        }
        drop(Set(items.map(\.id)))
    }

    @discardableResult
    public func openFullDiskAccessSettings() async -> Bool {
        await services.workspace.openFullDiskAccessSettings()
    }

    /// The deletion log the run wrote (one JSON line per item), for the done screen's audit panel.
    public var deletionLogURL: URL { Self.deletionLogURL(for: report?.finishedAt ?? Date()) }

    /// The month's log file by the writer's own rule (JSONLDeletionLog: Gregorian, local time zone), whatever
    /// calendar the Mac is set to: a Buddhist or Japanese calendar would otherwise name a file that does not exist.
    static func deletionLogURL(for date: Date) -> URL {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: date)
        return AppPaths.deletionLog(year: c.year ?? 0, month: c.month ?? 0)
    }

    public func revealAuditLog() async {
        await services.workspace.revealInFinder([deletionLogURL])
    }

    // MARK: Clean

    /// The plan waiting in the confirmation sheet (`merging`: a retry from the done screen). Nothing runs until
    /// the user confirms it there.
    var pending: CleanupPendingPlan?
    /// A dry run is being made for the sheet (the bar's 정리 shows a spinner meanwhile).
    public private(set) var isPlanning = false
    /// The plan the sheet confirmed, waiting for the sheet to leave: the run starts from the sheet's onDismiss
    /// (`runConfirmed()`), so the sheet and the bar never move at once.
    private(set) var confirmedPlan: CleanupPendingPlan?
    /// The dry run the store waits for. A newer request, a new scan, 처음으로, a stopped scan or the screen leaving
    /// moves it on; a dry run that lands with an older token touches nothing.
    @ObservationIgnored private var planningToken = 0

    /// What a dry run was asked on. Its sheet opens only while the store still shows that (the same phase, scan and
    /// run), never over a screen the plan no longer describes.
    private struct PlanScreen: Equatable {
        var phase: Phase
        var scanStartedAt: Date?
        var runFinishedAt: Date?
    }

    private var planScreen: PlanScreen {
        PlanScreen(phase: phase, scanStartedAt: scanStartedAt, runFinishedAt: report?.finishedAt)
    }

    /// From the first press of 정리 / 다시 시도 until the confirmed run has started (dry run, sheet, the sheet's exit),
    /// another press is ignored: two plans never race for the sheet, and a second confirm can never cancel a run
    /// that has started (시작한 정리는 끝까지 진행해요).
    var canRequestPlan: Bool { !isPlanning && pending == nil && confirmedPlan == nil }

    /// Results and review "정리": the checked items (the results tiles include and exclude by checking), into the sheet.
    func requestSelectionPlan() {
        guard canRequestPlan, !selected.isEmpty else { return }
        requestPlan(merging: false, followsSelection: true) { await $0.plan() }
    }

    /// Done screen "다시 시도": one item, into the sheet.
    func requestRetry(_ result: DisposalItemResult) {
        guard canRequestPlan, canRetry(result) else { return }
        requestPlan(merging: true, followsSelection: false) { await $0.planRetry(result) }
    }

    /// `followsSelection`: a plan of the selection. The tiles and the checkboxes stay live while the dry run works,
    /// so a selection changed meanwhile is planned again (the sheet lists exactly what is checked when it opens) and
    /// a selection emptied meanwhile opens no sheet. Internal so tests can hand in a dry run that waits (the fakes
    /// answer at once).
    func requestPlan(merging: Bool, followsSelection: Bool, _ make: @escaping (CleanupStore) async -> DisposalPlan?) {
        planningToken &+= 1
        let token = planningToken
        let screen = planScreen
        isPlanning = true
        Task {
            var asked = selected
            var plan = await make(self)
            while followsSelection, token == planningToken, selected != asked, !selected.isEmpty {
                asked = selected
                plan = await make(self)
            }
            // Abandoned or superseded: the newer state owns the planning flags.
            guard token == planningToken else { return }
            isPlanning = false
            guard let plan, planScreen == screen, !followsSelection || !selected.isEmpty else { return }
            pending = CleanupPendingPlan(plan: plan, merging: merging)
        }
    }

    /// Drops the dry run in flight and the plan waiting for the sheet: a new scan, 처음으로, a stopped scan or the
    /// screen leaving (CleanupScreen.onDisappear) leaves them describing a list that is gone, and a sheet must not
    /// greet the user over another screen or on the way back. A confirmed plan is left alone (the sheet's exit still
    /// runs it). Nothing is disposed without a confirm, so nothing is lost.
    func abandonPlanning() {
        planningToken &+= 1
        isPlanning = false
        pending = nil
    }

    /// The sheet's confirm: takes the plan off the sheet (which then leaves) and keeps it for `runConfirmed()`.
    func acceptPending() {
        guard let pending else { return }
        confirmedPlan = pending
        self.pending = nil
    }

    /// The sheet has left (its onDismiss, or the screen leaving with it): runs the plan it confirmed, if any.
    /// `diskFreeBefore`: the start-up disk's free space as the footer shows it now (the done screen's "before").
    func runConfirmed(diskFreeBefore: ByteCount? = nil) {
        guard let plan = confirmedPlan else { return }
        confirmedPlan = nil
        confirm(plan, diskFreeBefore: diskFreeBefore)
    }

    /// Runs a plan the sheet showed and the user confirmed.
    func confirm(_ pending: CleanupPendingPlan, diskFreeBefore: ByteCount? = nil) {
        clean(pending.plan, merging: pending.merging, diskFreeBefore: diskFreeBefore)
    }

    /// Dry run shown in the confirmation sheet.
    public func plan() async -> DisposalPlan {
        await protectedPlan(selectedCandidates)
    }

    /// Dry run of the smart selection (results screen "정리"), whatever the review selection is.
    public func planSmartSelection() async -> DisposalPlan {
        await plan(for: allItems.filter(\.isSmartSelected))
    }

    public func plan(for items: [JunkItem]) async -> DisposalPlan {
        await protectedPlan(items.map(\.candidate))
    }

    private func protectedPlan(_ candidates: [Candidate]) async -> DisposalPlan {
        var blocked = [RefusedItem]()
        let approved = candidates.compactMap { candidate -> Candidate? in
            guard let method = preset.allowedMethod(for: candidate) else {
                blocked.append(RefusedItem(candidateID: candidate.id, path: candidate.path,
                                           refusal: .protectedUserData("cleanupPreset")))
                return nil
            }
            var item = candidate
            item.preferredDisposal = method
            return item
        }
        var plan = await services.disposal.plan(approved, module: .cleanup,
                                                settings: DisposalSettings(alwaysTrash: alwaysTrash))
        plan.refused += blocked
        return plan
    }

    /// "다시 시도" on a done-screen row: a fresh plan for that one item (still shown in the sheet first).
    public func planRetry(_ result: DisposalItemResult) async -> DisposalPlan? {
        guard canRetry(result), let item = allItems.first(where: { $0.id == result.id }) else { return nil }
        return await plan(for: [item])
    }

    public func canRetry(_ result: DisposalItemResult) -> Bool {
        if case .refused(.vanished) = result.failure { return false }
        return allItems.contains { $0.id == result.id }
    }

    public func summary(of plan: DisposalPlan) -> PlanSummary {
        var order: [String] = []
        var byCategory: [String: PlanSummary.Category] = [:]
        var trashCount = 0, permanentCount = 0
        var trashBytes: ByteCount = 0, permanentBytes: ByteCount = 0
        for item in plan.items {
            let bytes = item.candidate.allocatedBytes
            let toTrash: Bool
            if case .moveToTrash = item.method { toTrash = true } else { toTrash = false }
            if toTrash { trashCount += 1; trashBytes += bytes } else { permanentCount += 1; permanentBytes += bytes }
            let id = Self.category(of: item.candidate.origin) ?? "other"
            if byCategory[id] == nil { order.append(id); byCategory[id] = .init(id: id, count: 0, bytes: 0, trashCount: 0) }
            byCategory[id]?.count += 1
            byCategory[id]?.bytes += bytes
            if toTrash {
                byCategory[id]?.trashCount += 1
                byCategory[id]?.trashBytes += bytes
            }
        }
        let catalogOrder = catalog.map(\.id)
        let categories = order.sorted { (catalogOrder.firstIndex(of: $0) ?? .max) < (catalogOrder.firstIndex(of: $1) ?? .max) }
            .compactMap { byCategory[$0] }
        return PlanSummary(itemCount: plan.items.count, bytes: plan.estimatedBytes, trashCount: trashCount,
                           trashBytes: trashBytes, permanentCount: permanentCount, permanentBytes: permanentBytes,
                           categories: categories, refused: plan.refused, needsAdmin: plan.needsAdmin)
    }

    /// Runs a confirmed plan. `merging`: a retry from the done screen; its results replace the earlier ones in the
    /// same report so the done screen keeps one story (and keeps the first run's `diskFreeBefore`; the free space is
    /// read again after it). `diskFreeBefore`: the footer's free space when a new run starts.
    public func clean(_ plan: DisposalPlan, merging: Bool = false, diskFreeBefore: ByteCount? = nil) {
        task?.cancel()
        if !merging { self.diskFreeBefore = diskFreeBefore }
        diskFreeAfter = nil
        let previousReport = merging ? report : nil
        let previousResults = merging ? itemResults : []
        if !merging {
            plannedBytes = [:]
            excludedCount = plan.refused.count + plan.needsAdmin.count
        }
        for item in plan.items { plannedBytes[item.id] = item.candidate.allocatedBytes }
        plannedGroups = [:]
        for item in plan.items {
            if let category = Self.category(of: item.candidate.origin), let group = definition(category)?.group {
                plannedGroups[item.id] = (group, item.candidate.path)
            }
        }
        showsReview = false
        heldPhase = nil
        phase = .cleaning
        itemResults = []
        cleaningProgress = DisposalProgress(completed: 0, total: plan.items.count, freedBytes: 0, trashedBytes: 0)
        task = Task { [weak self] in
            guard let self else { return }
            let observedBefore = await sampleFree?()
            if !merging, sampleFree != nil { self.diskFreeBefore = observedBefore }
            guard !Task.isCancelled else { return }
            for await event in services.disposal.execute(plan) {
                switch event {
                case .started: break
                case .progress(let p): cleaningProgress = p
                case .item(let r):
                    itemResults.append(r)
                    if r.outcome == .removed || r.outcome == .trashed { selected.remove(r.id) }
                case .finished(let r):
                    if let previousReport {
                        report = Self.merge(previousReport, r)
                        let retried = Set(r.results.map(\.id))
                        itemResults = previousResults.map { old in retried.contains(old.id) ? (r.results.first { $0.id == old.id } ?? old) : old }
                    } else {
                        report = r
                    }
                    removeDisposed(r)
                    if let sampleFree {
                        diskFreeAfter = await sampleFree()
                        if let observedBefore, let diskFreeAfter { didMeasure?(observedBefore, diskFreeAfter) }
                    }
                    guard !Task.isCancelled else { return }
                    holdFinishedScreen(.cleaning)
                    phase = .done
                }
            }
            if phase == .cleaning {
                holdFinishedScreen(.cleaning)
                phase = .done
            }
        }
    }

    /// The done screen calls this once `AppModel.refreshDisk()` returned the start-up disk's new free space.
    public func recordDiskFreeAfter(_ bytes: ByteCount?) { diskFreeAfter = bytes }

    // MARK: Finish hold (CleanupScreen)

    /// Set by the screen while it is on display and Reduce Motion is off: a scan or run that finishes then keeps its
    /// screen for `Motion.progress`, so its ring is seen to close before the next screen comes in. Only the store
    /// reads it (no view depends on it).
    @ObservationIgnored var holdsFinishedScreens = false
    /// The phase whose screen is still on display during that hold (scanning or cleaning), nil otherwise. Set in the
    /// same mutation that ends the phase, so the shell bar (ShellBarState.cleanup) keeps describing the held screen
    /// and both change together; the screen clears it when the hold ends, and a change of the screen it would show
    /// (anything else) cancels the hold. Presentation state only: the module's stage and badge read `phase`.
    var heldPhase: Phase?

    private func holdFinishedScreen(_ phase: Phase) {
        if holdsFinishedScreens { heldPhase = phase }
    }

    /// The running plan per catalog group, in catalog order (cleaning ring segments and stage rows).
    public var cleaningStages: [CleaningStage] {
        var stages: [String: CleaningStage] = [:]
        let currentPath = cleaningProgress?.currentPath
        for (_, planned) in plannedGroups {
            var stage = stages[planned.group] ?? CleaningStage(id: planned.group, total: 0, completed: 0, bytes: 0, isCurrent: false)
            stage.total += 1
            if planned.path == currentPath { stage.isCurrent = true }
            stages[planned.group] = stage
        }
        for r in itemResults {
            guard let group = plannedGroups[r.id]?.group, var stage = stages[group] else { continue }
            stage.completed += 1
            switch r.outcome {
            case .removed, .partial: stage.bytes += r.freedBytes
            case .trashed: stage.bytes += plannedBytes[r.id] ?? 0
            case .skipped, .failed: break
            }
            stages[group] = stage
        }
        let order = catalog.map(\.group)
        return stages.values.sorted { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
    }

    /// Drops removed items from the results so a "review remaining" view is accurate.
    private func removeDisposed(_ report: DisposalReport) {
        drop(Set(report.results.filter { $0.outcome == .removed || $0.outcome == .trashed }.map(\.id)))
    }

    /// Removes items from the results (disposed or ignored) and recomputes the category totals.
    private func drop(_ gone: Set<LocationKey>) {
        guard !gone.isEmpty else { return }
        for (id, var r) in results where r.items.contains(where: { gone.contains($0.id) }) {
            r.items.removeAll { gone.contains($0.id) }
            r.totalBytes = r.items.reduce(0) { $0 + $1.allocatedBytes }
            r.smartSelectedBytes = r.items.filter(\.isSmartSelected).reduce(0) { $0 + $1.allocatedBytes }
            results[id] = r
        }
        selected.subtract(gone)
    }

    public var failedResults: [DisposalItemResult] { itemResults.filter { $0.outcome == .failed || $0.outcome == .partial } }

    /// Everything the run did not dispose: failed, partial and skipped items (the done screen names each one).
    public var notDisposedResults: [DisposalItemResult] {
        (report?.results ?? itemResults).filter { $0.outcome == .failed || $0.outcome == .partial || $0.outcome == .skipped }
    }

    /// What was not disposed, in the failure rows' words (§12.2: one outcome, one word everywhere): "1개 건너뜀",
    /// "1개 일부만 지움", "2개 건너뜀 · 1개 일부만 지움"; nil when everything was disposed. The done hero's facts, the
    /// result panel's header and the bar's tail all read this.
    public var notDisposedSummary: String? {
        let left = notDisposedResults
        guard !left.isEmpty else { return nil }
        let partial = left.filter { $0.outcome == .partial }.count
        let skipped = left.count - partial
        var parts: [String] = []
        if skipped > 0 { parts.append(L("\(CleanupFormat.count(skipped))개 건너뜀", "\(CleanupFormat.count(skipped)) skipped")) }
        if partial > 0 { parts.append(L("\(CleanupFormat.count(partial))개 일부만 지움", "\(CleanupFormat.count(partial)) partly removed")) }
        return parts.joined(separator: " · ")
    }

    public var disposedCount: Int {
        (report?.results ?? itemResults).filter { $0.outcome == .removed || $0.outcome == .trashed }.count
    }

    public var doneRows: [DoneRow] {
        var rows: [String: DoneRow] = [:]
        for r in report?.results ?? itemResults {
            let id = Self.category(of: r.origin) ?? "other"
            var row = rows[id] ?? DoneRow(id: id, count: 0, bytes: 0, trashedCount: 0, notDoneCount: 0)
            switch r.outcome {
            case .removed:
                row.count += 1
                row.bytes += r.freedBytes
            case .trashed:
                row.count += 1
                row.trashedCount += 1
                row.bytes += plannedBytes[r.id] ?? 0
            case .partial:
                row.partialCount += 1
                row.bytes += r.freedBytes
            case .skipped, .failed:
                row.notDoneCount += 1
            }
            rows[id] = row
        }
        let order = catalog.map(\.id)
        return rows.values.filter { $0.count > 0 || $0.bytes > 0 || $0.partialCount > 0 }
            .sorted { (order.firstIndex(of: $0.id) ?? .max) < (order.firstIndex(of: $1.id) ?? .max) }
    }

    /// Category of a result row (done screen, failed rows).
    public func category(of result: DisposalItemResult) -> String? { Self.category(of: result.origin) }

    /// Why an item was not disposed, in one Korean sentence.
    public func failureText(_ result: DisposalItemResult) -> String { CleanupCopy.failureText(result) }

    /// Display name of a result row: the item's name as the scan showed it (a simulator's name rather than its UDID
    /// folder), else the leaf of its path.
    public func displayName(of result: DisposalItemResult) -> String {
        for row in rows {
            if let item = row.result?.items.first(where: { $0.candidate.path == result.path }) { return CleanupCopy.itemName(item) }
        }
        return result.path.split(separator: "/").last.map(String.init) ?? result.path
    }

    /// What is still in the results after a run and is never picked automatically (done screen suggestions).
    public var suggestions: [Suggestion] {
        rows.compactMap { row -> Suggestion? in
            guard let items = row.result?.items else { return nil }
            let left = items.filter { !selected.contains($0.id) && !$0.isSmartSelected }
            guard !left.isEmpty else { return nil }
            return Suggestion(id: row.id, bytes: left.reduce(0) { $0 + $1.allocatedBytes }, itemCount: left.count)
        }
        .sorted { $0.bytes > $1.bytes }
    }

    /// Back from done to the review of what is left (optionally on one category).
    public func reviewRemaining(category: String? = nil) {
        guard !results.isEmpty else { return }
        phase = .results
        showsReview = true
        selectedCategoryID = category
        searchText = ""
    }

    private static func category(of origin: CandidateOrigin) -> String? {
        if case .junk(let category) = origin { return category }
        return nil
    }

    private static func merge(_ summaries: [ModuleScanSummary], _ new: ModuleScanSummary) -> [ModuleScanSummary] {
        summaries.filter { $0.module != new.module } + [new]
    }

    private static func merge(_ old: DisposalReport, _ new: DisposalReport) -> DisposalReport {
        let retried = Set(new.results.map(\.id))
        let results = old.results.map { o in retried.contains(o.id) ? (new.results.first { $0.id == o.id } ?? o) : o }
            + new.results.filter { n in !old.results.contains { $0.id == n.id } }
        return DisposalReport(runID: old.runID, module: old.module, startedAt: old.startedAt, finishedAt: new.finishedAt,
                              results: results, freedBytes: old.freedBytes + new.freedBytes,
                              trashedBytes: old.trashedBytes + new.trashedBytes,
                              availableImportantBefore: old.availableImportantBefore,
                              availableImportantAfter: new.availableImportantAfter ?? old.availableImportantAfter)
    }
}
