// GlintFeatures · ApplicationsStore: the 앱 module's state over the Applications engine (catalog, resources,
// leftovers, installers, uninstaller). Screens read this store and call its methods; they never call services.
//
// Phases: idle → scanning (catalog + overview) → browsing (groups, the app list; an app's resources load on
// selection) → removing → done. The confirmation sheet is shown over browsing (or done, for a force-quit retry):
// `plan…()` builds the dry run, `execute(_:)` / `trashInstallers(_:)` run it. Leftovers and installers come from the
// overview stream, apps from the catalog scan; both land progressively.
//
// Selection model:
//   * apps: `checkedApps` (the bar's "삭제"); each app's resource checkboxes default to
//     `AppResource.isPreselected(mode: .uninstall)` until the user changes one (`checkedResources`).
//   * leftovers: per group, defaulting to `isPreselected(mode: .leftovers)` (regenerable kinds only).
//   * installers: never preselected, one checkbox per file, no select-all.
// Every uninstall item goes to the Trash as the engines are wired, so Finder's Put Back restores a whole app; the
// screens still read each plan and result for items deleted for good, so none says "Trash" for an item that is gone.
import AppKit
import Foundation
import GlintCore
import Observation

@Observable
public final class ApplicationsStore {
    public enum Phase: Equatable { case idle, scanning, browsing, removing, done }

    /// What the current list selects, so the bar and the sheet know which plan to build.
    public enum SelectionKind: Hashable, Sendable { case apps, leftovers, installers }

    /// What the last removal session ran (the done screen's wording).
    public enum DoneMode: Equatable, Sendable { case uninstall, reset, leftovers, installers }

    /// One subject (app, leftover group, installer file) of the removal session, as the done screen lists it.
    public struct Outcome: Identifiable, Equatable, Sendable {
        public enum State: Equatable, Sendable {
            case done
            /// Nothing of the subject was touched; the reason is an `UninstallToken`.
            case skipped(String)
        }
        public var id: String
        public var name: String
        public var movedCount: Int
        public var movedBytes: ByteCount
        public var failedCount: Int
        public var state: State
        /// The app the subject was (nil for leftovers and installers), for a force-quit retry.
        public var app: InstalledApp?
        /// Of `movedCount` / `movedBytes`: the items deleted for good (outcome `.removed`, planned `.removePermanently`),
        /// which no Put Back restores. 0 as the engines are wired today (the live Uninstaller and the fake one both plan
        /// every uninstall item for the Trash); a plan with permanent items (tests) reaches it.
        public var removedCount = 0
        public var removedBytes: ByteCount = 0
    }

    public private(set) var phase: Phase = .idle
    public private(set) var apps: [InstalledApp] = []
    public private(set) var overview: AppsOverview?
    public private(set) var index: LibraryIndex? { didSet { modifiedByPath = nil } }
    public private(set) var scannedAt: Date?
    /// One per finished scan (set with `scannedAt`): the browse screen's reveal token (AppsRevealTokens.results), so
    /// two result sets never share an entrance, even two scans that finish within the same instant.
    public private(set) var resultSetID: UUID?
    public private(set) var failure: GlintError?
    /// Days without use after which an app counts as unused (the reference app uses six calendar months; D2 keeps 180 days).
    public var unusedDays = 180 {
        didSet { if oldValue != unusedDays { refreshUnusedApps() } }
    }
    private var scanIgnore: IgnoreMatcher = .empty()

    private func refreshUnusedApps() {
        guard var overview, overview.catalogComplete else { return }
        overview.unusedAppIDs = apps.filter { app in
            !(app.bundleID.map(scanIgnore.isIgnored(bundleID:)) ?? false)
                && app.isUnused(now: overview.scannedAt, thresholdDays: unusedDays)
        }.map(\.id)
        self.overview = overview
    }
    /// The catalog stream ended (.finished or .failed): the "앱 목록" stage is done.
    public private(set) var catalogFinished = false
    /// Overviews received after the one that completed the catalog (stage detection, AppsScanStage): the scanners
    /// yield the unused apps next (1), then the leftovers (2, sized at 3 on the live scanner), then the installers.
    public private(set) var overviewStepsAfterCatalog = 0
    /// Overviews the running (or last) scan has delivered. 0 from `scan()` until the new stream's first overview: in
    /// that window `apps` and `overview` still hold the previous scan's, so the scanning screen reads its progress
    /// through `appsThisScan` / `AppsScanProgress`, never them.
    public private(set) var overviewsThisScan = 0
    /// The last finished scan's findings, kept while a rescan runs: its overviews replace `apps` and `overview` as
    /// they land, so stopping it (`cancelScan()`) browses these again, never the rescan's partial overview (its
    /// leftovers and installers may not have landed yet, and the list would say there are none).
    @ObservationIgnored private var previousScan: FinishedScan?

    private struct FinishedScan {
        var apps: [InstalledApp]
        var overview: AppsOverview?
        var failure: GlintError?
    }
    /// The newest last-scans summary of this module (idle panel).
    public private(set) var lastScan: ModuleScanSummary?

    let services: Services
    private let defaults: UserDefaults
    private var scanTask: Task<Void, Never>?
    private var runTask: Task<Void, Never>?

    public init(services: Services, defaults: UserDefaults = .standard) {
        self.services = services
        self.defaults = defaults
        let stored = defaults.integer(forKey: PrefKey.unusedAppDays.rawValue)
        if stored > 0 { unusedDays = stored }
    }

    // MARK: - Scan

    /// Scans the catalog and the overview; apps appear with the first `.listed` event, sizes and signing as they land.
    public func scan() {
        guard phase != .scanning else { return }
        scanTask?.cancel()
        // Only a scan that finished leaves something to go back to (a first scan has no index, cancelScan goes idle).
        previousScan = scannedAt != nil && index != nil ? FinishedScan(apps: apps, overview: overview, failure: failure) : nil
        phase = .scanning
        failure = nil
        catalogFinished = false
        overviewStepsAfterCatalog = 0
        overviewsThisScan = 0
        abandonPlanning()
        resetBrowsing()
        let services = services
        let stored = defaults.integer(forKey: PrefKey.unusedAppDays.rawValue)
        if stored > 0 { unusedDays = stored }
        let unusedDays = unusedDays
        scanTask = Task { [weak self] in
            let ignore = (try? await services.ignoreList.load()) ?? .empty()
            let fullDiskAccess = await services.permissions.fullDiskAccess()
            var listed = false
            // The catalog and the overview stream side by side, both delivered on the main actor.
            // One pass: the overview stream carries the catalog (listed first, enriched when catalogComplete).
            for await overview in services.apps.overview(ignore: ignore, unusedDays: unusedDays, fullDiskAccess: fullDiskAccess) {
                guard let self, !Task.isCancelled else { return }
                self.overviewsThisScan += 1
                if !overview.apps.isEmpty {
                    self.apps = overview.apps
                    listed = true
                }
                if overview.catalogComplete {
                    if self.catalogFinished { self.overviewStepsAfterCatalog += 1 }
                    self.catalogFinished = true
                }
                if let error = overview.catalogFailure { self.failure = error }
                self.scanIgnore = ignore
                self.overview = overview
                if self.unusedDays != unusedDays { self.refreshUnusedApps() }
            }
            guard let self, !Task.isCancelled else { return }
            self.catalogFinished = true
            // A scan that listed no app (an empty catalog, or one that failed before its first listing) browses this
            // scan's nothing, never the previous scan's apps under the failure banner (its stages said "앱 없음").
            if !listed { self.apps = [] }
            // A stream that ended without one overview: no leftovers, installers or completeness of the previous scan
            // carry over (the badge and the browse header would show its amount as this scan's).
            if self.overviewsThisScan == 0 { self.overview = nil }
            self.index = try? await services.resources.buildIndex()
            self.previousScan = nil
            self.scannedAt = Date()
            self.resultSetID = UUID()
            self.ensureLeftoverHighlight()
            self.phase = .browsing
            await self.saveSummary()
        }
    }

    public func cancelScan() {
        scanTask?.cancel()
        scanTask = nil
        // A stopped rescan browses the last finished scan again (its apps, leftovers, installers, completeness and
        // failure), not the partial overview the rescan had delivered so far.
        if let previous = previousScan {
            apps = previous.apps
            overview = previous.overview
            failure = previous.failure
            catalogFinished = true
        }
        previousScan = nil
        // Browsing needs the catalog and the library index; without both the screen goes back to idle.
        phase = apps.isEmpty || index == nil ? .idle : .browsing
        if phase == .browsing { ensureLeftoverHighlight() }
    }

    /// Waits for the running scan (and any removal run).
    public func awaitTask() async {
        await scanTask?.value
        await runTask?.value
    }

    public func startOver() {
        scanTask?.cancel()
        scanTask = nil
        abandonPlanning()
        cancelAllResourceLoads()
        phase = .idle
    }

    /// The newest summary of this module from last-scans.json.
    public func loadLastScan() async {
        let scans = (try? await services.lastScans.load()) ?? []
        lastScan = scans.filter { $0.module == .applications }.max { $0.finishedAt < $1.finishedAt }
    }

    /// last-scans.json: what the module can reclaim (leftovers + installers) and how many of those it found. Not after
    /// a failed catalog: the scan stopped before the leftovers and the installers, so its "0 B" would claim none.
    private func saveSummary() async {
        guard overview?.isComplete == true, !catalogFailed else { return }
        let summary = ModuleScanSummary(module: .applications, finishedAt: overview?.scannedAt ?? Date(),
                                        totalBytes: reclaimableBytes, itemCount: leftovers.count + installers.count)
        let others = ((try? await services.lastScans.load()) ?? []).filter { $0.module != .applications }
        try? await services.lastScans.save(others + [summary])
        lastScan = summary
    }

    // MARK: - Overview

    /// The apps this scan has delivered: empty until an overview of this scan lists some (a rescan's first frames
    /// must not count, size or check the previous scan's apps). The scanning screen and its bar count these.
    public var appsThisScan: [InstalledApp] {
        overviewsThisScan > 0 && overview?.apps.isEmpty == false ? apps : []
    }

    /// This scan's apps as browse's 전체 counts them (system apps only under 출처별 › 시스템, SYNTHESIS f.3): the
    /// scanning screen's ring, its 앱 목록 row and its bar say the same number the browse header says next (§12.2).
    public var countedAppsThisScan: [InstalledApp] { appsThisScan.filter { $0.removability != .system } }

    /// The catalog stage failed and the scan stopped there: the unused apps, the leftovers and the installers were
    /// never looked for, and no app size will be measured (the browse screen says "확인 못 함" / "크기 모름").
    public var catalogFailed: Bool { failure != nil }

    /// Apps the ignore list hides, Glint itself excluded; system apps are kept for the "시스템" filter.
    public var visibleApps: [InstalledApp] { apps.filter { $0.removability != .glintItself } }

    /// Unused apps the user could act on: system apps are never offered (they cannot be uninstalled).
    public var unusedApps: [InstalledApp] {
        guard let overview else { return [] }
        let ids = Set(overview.unusedAppIDs)
        return visibleApps.filter { ids.contains($0.id) && $0.removability != .system }
    }

    public var leftovers: [LeftoverGroup] { overview?.leftovers ?? [] }
    public var installers: [InstallerFile] { overview?.installers ?? [] }

    /// The sidebar badge and the Checkup tile: what the module can reclaim (leftovers + installers it could move).
    /// 0 while a scan runs: until the new stream's first overview the store still holds the previous scan's complete
    /// overview, and the badge (AppModel reads this behind `overview?.isComplete`) must not show it as this scan's.
    public var reclaimableBytes: ByteCount {
        phase == .scanning ? 0 : leftoversBytes + installersBytes
    }

    public var unusedBytes: ByteCount { unusedApps.reduce(0) { $0 + ($1.totalBytes ?? 0) } }
    public var leftoversBytes: ByteCount { leftovers.reduce(0) { $0 + $1.totalBytes } }
    public var installersBytes: ByteCount { installers.filter { $0.candidate != nil }.reduce(0) { $0 + $1.bytes } }

    public func isUnused(_ app: InstalledApp) -> Bool { overview?.unusedAppIDs.contains(app.id) ?? false }

    /// System apps and Glint itself are listed but never selectable (no uninstall, no reset, no related files).
    public func canSelect(_ app: InstalledApp) -> Bool {
        app.removability != .system && app.removability != .glintItself
    }

    // MARK: - Groups, search, sort

    public var group: AppGroup = .all {
        didSet {
            guard group != oldValue else { return }
            highlightedLeftoverID = nil
            if let id = highlightedAppID, !apps(in: group).contains(where: { $0.id == id }) {
                highlightedAppID = nil
                releaseResourceLoad(ifUnused: id)
            }
            ensureLeftoverHighlight()
        }
    }
    public var sortKey: AppSortKey = .size
    /// Toolbar search: app name, vendor or bundle id; leftover name or id; installer file name. In 잔여 파일 the
    /// detail follows the list: a search that filters out the highlighted group highlights the first one it keeps.
    public var searchText = "" {
        didSet {
            guard searchText != oldValue, group == .leftovers else { return }
            if let id = highlightedLeftoverID, !visibleLeftovers.contains(where: { $0.id == id }) { highlightedLeftoverID = nil }
            ensureLeftoverHighlight()
        }
    }

    public var selectionKind: SelectionKind {
        switch group {
        case .leftovers: .leftovers
        case .installers: .installers
        default: .apps
        }
    }

    /// App Store covers Mac and iOS App Store apps (one row).
    static func sourceKey(_ source: AppSource) -> AppSource { source == .iOSAppStore ? .appStore : source }

    /// The apps a group is made of (unfiltered, unsorted). Leftover and installer groups hold no apps.
    public func apps(in group: AppGroup) -> [InstalledApp] {
        switch group {
        case .all: apps.filter { $0.removability != .system }   // system apps only under 출처별 › 시스템 (SYNTHESIS f.3)
        case .unused: unusedApps
        case .selected: apps.filter { checkedApps.contains($0.id) }
        case .leftovers, .installers: []
        case .store(let source): apps.filter { Self.sourceKey($0.source) == Self.sourceKey(source) }
        case .vendor(let vendor): apps.filter { $0.vendor == vendor }
        }
    }

    /// Row counts of the group column (search does not change them).
    public func count(for group: AppGroup) -> Int {
        switch group {
        case .leftovers: leftovers.count
        case .installers: installers.count
        default: apps(in: group).count
        }
    }

    /// "출처별" rows: sources that have apps, App Store first, system last.
    public var sourceGroups: [AppSource] {
        let present = Set(apps.map { Self.sourceKey($0.source) })
        return [AppSource.appStore, .setapp, .steam, .direct, .system].filter(present.contains)
    }

    /// "개발사별" rows: the five vendors with the most apps (ties by name).
    public var topVendors: [String] {
        var counts: [String: Int] = [:]
        for app in apps { if let v = app.vendor, !v.isEmpty { counts[v, default: 0] += 1 } }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .prefix(5).map(\.key)
    }

    public var isSearching: Bool { !searchText.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The toolbar search field has keyboard focus (the browse screen reports it): the bar's ⌘⌫ steps aside then, so
    /// the field deletes to the start of the line instead of the bar opening the confirmation sheet.
    var isEditingSearch = false

    private func matches(_ fields: [String?]) -> Bool {
        let query = searchText.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return true }
        return fields.contains { $0?.localizedStandardContains(query) ?? false }
    }

    /// The middle list for an app group: search applied, then the sort key.
    public var visibleAppRows: [InstalledApp] {
        let rows = apps(in: group).filter { matches([$0.name, $0.vendor, $0.bundleID]) }
        return Self.sorted(rows, by: sortKey)
    }

    static func sorted(_ rows: [InstalledApp], by key: AppSortKey) -> [InstalledApp] {
        func byName(_ a: InstalledApp, _ b: InstalledApp) -> Bool { a.name.localizedStandardCompare(b.name) == .orderedAscending }
        switch key {
        case .name:
            return rows.sorted(by: byName)
        case .size:
            return rows.sorted { a, b in
                let x = a.totalBytes ?? -1, y = b.totalBytes ?? -1
                return x != y ? x > y : byName(a, b)
            }
        case .lastUsed:
            // Least recently used first (what the module is for); unknown dates last.
            return rows.sorted { a, b in
                switch (lastUse(of: a), lastUse(of: b)) {
                case let (x?, y?): return x != y ? x < y : byName(a, b)
                case (.some, nil): return true
                case (nil, .some): return false
                case (nil, nil): return byName(a, b)
                }
            }
        }
    }

    /// Last use as the list shows it: Spotlight's last-used date, else the newest activity; nil = "알 수 없음".
    public static func lastUse(of app: InstalledApp) -> Date? { app.lastUsed ?? app.lastActivityEstimate }

    public var visibleLeftovers: [LeftoverGroup] {
        leftovers.filter { matches([$0.displayName, $0.id]) }.sorted { $0.totalBytes > $1.totalBytes }
    }

    public var visibleInstallers: [InstallerFile] {
        installers.filter { matches([$0.url.lastPathComponent, $0.matchingAppName]) }
    }

    // MARK: - Highlight and resources

    public private(set) var highlightedAppID: String?
    public private(set) var highlightedLeftoverID: String?
    public private(set) var resourcesByApp: [String: [AppResource]] = [:]
    public private(set) var loadingResources: Set<String> = []

    public var highlightedApp: InstalledApp? { highlightedAppID.flatMap { id in apps.first { $0.id == id } } }
    public var highlightedLeftover: LeftoverGroup? { highlightedLeftoverID.flatMap { id in leftovers.first { $0.id == id } } }

    /// Shows the app's related files on the right; they load (then size) on first selection. The app highlighted
    /// before stops loading unless it is checked (`releaseResourceLoad`).
    public func highlight(_ app: InstalledApp) {
        let previous = highlightedAppID
        highlightedAppID = app.id
        highlightedLeftoverID = nil
        releaseResourceLoad(ifUnused: previous)
        startLoadingResources(for: app)
    }

    public func highlight(_ group: LeftoverGroup) {
        let previous = highlightedAppID
        highlightedLeftoverID = group.id
        highlightedAppID = nil
        releaseResourceLoad(ifUnused: previous)
    }

    public func clearHighlight() {
        let previous = highlightedAppID
        highlightedAppID = nil
        highlightedLeftoverID = nil
        releaseResourceLoad(ifUnused: previous)
    }

    /// ↑ / ↓ in the app or leftover list: highlights the neighbour of the highlighted row in the list as shown (search
    /// and sort applied), or the first (↓) / last (↑) row when none is; stops at the ends. Returns the highlighted id
    /// (for scrolling it into view), nil when the list is empty or holds no rows that highlight (installers).
    @discardableResult
    public func moveHighlight(by step: Int) -> String? {
        func neighbour(_ ids: [String], of current: String?) -> Int? {
            guard !ids.isEmpty else { return nil }
            guard let i = current.flatMap({ ids.firstIndex(of: $0) }) else { return step > 0 ? 0 : ids.count - 1 }
            return min(max(i + step, 0), ids.count - 1)
        }
        switch selectionKind {
        case .apps:
            let rows = visibleAppRows
            guard let i = neighbour(rows.map(\.id), of: highlightedAppID) else { return nil }
            if rows[i].id != highlightedAppID { highlight(rows[i]) }
            return rows[i].id
        case .leftovers:
            let rows = visibleLeftovers
            guard let i = neighbour(rows.map(\.id), of: highlightedLeftoverID) else { return nil }
            if rows[i].id != highlightedLeftoverID { highlight(rows[i]) }
            return rows[i].id
        case .installers:
            return nil
        }
    }

    /// Space in the app or leftover list: the highlighted row's checkbox. false when there is nothing to toggle
    /// (no highlight, a system app, a group with no selectable file), so the key falls through.
    @discardableResult
    public func toggleHighlighted() -> Bool {
        switch selectionKind {
        case .apps:
            guard let app = highlightedApp, canSelect(app) else { return false }
            toggle(app)
        case .leftovers:
            guard let group = highlightedLeftover, leftoverCheckCounts(group).selectable > 0 else { return false }
            toggle(leftover: group)
        case .installers:
            return false
        }
        return true
    }

    /// 잔여 파일 always shows a group's files: opening the group (or coming back to it) highlights the first one, in
    /// the same update, so the detail never flashes the "choose a group" note before it.
    private func ensureLeftoverHighlight() {
        guard group == .leftovers, highlightedLeftoverID == nil, let first = visibleLeftovers.first else { return }
        highlight(first)
    }

    /// An app's related files, classified against the whole catalog (the screen sizes them with `sizes(of:)`).
    public func resources(for app: InstalledApp) async -> [AppResource] {
        guard let index else { return [] }
        let ignore = (try? await services.ignoreList.load()) ?? .empty()
        return await services.resources.resources(for: app, in: index, catalog: apps, ignore: ignore)
    }

    public func sizes(of resources: [AppResource]) -> AsyncStream<ResourceSizeUpdate> {
        services.resources.sizes(of: resources)
    }

    /// An app's files on their way in: `task` lists them into `resourcesByApp` (the panel shows them at once), then
    /// sizes them as they land. One per app; `id` tells a load from the one that replaced it, so a stopped load, or
    /// one started for a previous scan, never writes into the store.
    private struct ResourceLoad {
        let id: Int
        let task: Task<Void, Never>
    }

    @ObservationIgnored private var resourceLoads: [String: ResourceLoad] = [:]
    @ObservationIgnored private var resourceLoadSerial = 0

    /// Classifies and sizes the app's resources once per scan; sizes land as they arrive. Waits for the whole load
    /// (the one already running, if any); returns at once when the list is loaded. A dry run waits here too: the
    /// classifier sizes only the bundle, every other file's bytes come from the sizing walk, and a plan made before it
    /// lands would carry each folder's own entry size into the sheet and the done hero instead of its tree.
    public func loadResources(for app: InstalledApp) async {
        await startLoadingResources(for: app)?.task.value
    }

    /// Starts the app's load unless it is loaded (the list stays for the scan: the cache) or loading; returns the
    /// running load, nil when the list is already there.
    @discardableResult
    private func startLoadingResources(for app: InstalledApp) -> ResourceLoad? {
        if let running = resourceLoads[app.id] { return running }
        guard resourcesByApp[app.id] == nil else { return nil }
        resourceLoadSerial &+= 1
        let id = resourceLoadSerial
        let appID = app.id
        loadingResources.insert(appID)
        let task = Task { [weak self] in
            guard let found = await self?.resources(for: app), let self, self.resourceLoads[appID]?.id == id else { return }
            var list = found
            self.resourcesByApp[appID] = list
            for await update in self.sizes(of: list) {
                guard self.resourceLoads[appID]?.id == id else { return }
                guard let i = list.firstIndex(where: { $0.id == update.resourceID }) else { continue }
                list[i].bytes = update.bytes
                self.resourcesByApp[appID] = list
            }
            guard self.resourceLoads[appID]?.id == id else { return }
            self.resourceLoads[appID] = nil
            self.loadingResources.remove(appID)
        }
        let load = ResourceLoad(id: id, task: task)
        resourceLoads[appID] = load
        return load
    }

    /// Stops an app's load and forgets its partial list (the next highlight, check or dry run loads it again).
    /// Cancelling the sizing task ends its stream, which cancels the tree walks behind it (ResourceFinder.sizes).
    private func cancelResourceLoad(_ appID: String) {
        guard let load = resourceLoads.removeValue(forKey: appID) else { return }
        load.task.cancel()
        loadingResources.remove(appID)
        resourcesByApp[appID] = nil
    }

    /// Every load stops: the lists they were filling belong to a scan the screen is leaving (a new scan, 처음으로).
    private func cancelAllResourceLoads() {
        for appID in Array(resourceLoads.keys) { cancelResourceLoad(appID) }
    }

    /// Stops the load of an app nobody looks at any more (not highlighted, not checked), so holding ↑ / ↓ through
    /// the list never piles up one sizing walk per app passed over; a finished list stays. Never while a dry run is
    /// in flight: it may be waiting for that app's files.
    private func releaseResourceLoad(ifUnused appID: String?) {
        guard let appID, appID != highlightedAppID, !checkedApps.contains(appID), !isPlanning else { return }
        cancelResourceLoad(appID)
    }

    public func resourceList(for appID: String) -> [AppResource] { resourcesByApp[appID] ?? [] }

    /// Shown but never checkable: refused by the safety rules, listed by name only (no Full Disk Access), or a
    /// report-only location (system / kernel extensions).
    public func isLocked(_ resource: AppResource) -> Bool {
        resource.refusal != nil || resource.tccProtected || resource.location?.isReportOnly == true
    }

    /// The modification date of a resource from the library index (top-level entries); bundles use the app's
    /// Info.plist date, receipts their install date. nil when the index does not know it.
    public func modifiedDate(of resource: AppResource, app: InstalledApp? = nil) -> Date? {
        if resource.kind == .bundle, let app { return app.cacheKey.infoPlistModified ?? app.dateAdded }
        if resource.kind == .pkgReceipt, let id = resource.evidence.first?.detail {
            return index?.receipts.receipts.first { $0.id == id }?.installDate
        }
        if modifiedByPath == nil {
            var map: [String: Date] = [:]
            for entry in index?.entries ?? [] {
                if let date = entry.modified { map[entry.url.path(percentEncoded: false)] = date }
            }
            modifiedByPath = map
        }
        return modifiedByPath?[resource.id]
    }

    @ObservationIgnored private var modifiedByPath: [String: Date]?

    // MARK: - App selection

    public private(set) var checkedApps: Set<String> = []
    /// Resource checkboxes the user changed, per app id; absent = the uninstall-mode preselection.
    private var checkedResources: [String: Set<LocationKey>] = [:]

    private func defaultResourceSelection(_ appID: String) -> Set<LocationKey> {
        Set(resourceList(for: appID).filter { $0.isPreselected(mode: .uninstall) && !isLocked($0) }.map(\.id))
    }

    public func isChecked(_ resource: AppResource, appID: String) -> Bool {
        (checkedResources[appID] ?? defaultResourceSelection(appID)).contains(resource.id)
    }

    public func isChecked(_ app: InstalledApp) -> Bool { checkedApps.contains(app.id) }

    /// The app's checkbox in the list (the bar's "삭제" acts on the checked apps).
    public func toggle(_ app: InstalledApp) {
        guard canSelect(app) else { return }
        if checkedApps.contains(app.id) {
            checkedApps.remove(app.id)
            releaseResourceLoad(ifUnused: app.id)
        } else {
            checkedApps.insert(app.id)
            startLoadingResources(for: app)
        }
    }

    /// A resource checkbox; checking one also checks its app, unchecking the last one unchecks it.
    public func toggle(_ resource: AppResource, of app: InstalledApp) {
        guard canSelect(app), !isLocked(resource) else { return }
        var set = checkedResources[app.id] ?? defaultResourceSelection(app.id)
        if set.contains(resource.id) { set.remove(resource.id) } else { set.insert(resource.id) }
        checkedResources[app.id] = set
        if set.isEmpty { checkedApps.remove(app.id) } else { checkedApps.insert(app.id) }
    }

    /// Bytes an app contributes to the selection: its total until its checkboxes change, then the checked rows.
    public func selectedBytes(of app: InstalledApp) -> ByteCount {
        guard let set = checkedResources[app.id] else { return app.totalBytes ?? 0 }
        return resourceList(for: app.id).filter { set.contains($0.id) }.reduce(0) { $0 + ($1.bytes ?? 0) }
    }

    /// Checked resources of an app and their bytes (the right panel's header line).
    public func checkedResourceSummary(for appID: String) -> (count: Int, bytes: ByteCount) {
        let rows = resourceList(for: appID).filter { isChecked($0, appID: appID) }
        return (rows.count, rows.reduce(0) { $0 + ($1.bytes ?? 0) })
    }

    public var selectedApps: [InstalledApp] { apps.filter { checkedApps.contains($0.id) } }
    public var selectedAppsBytes: ByteCount { selectedApps.reduce(0) { $0 + selectedBytes(of: $1) } }

    // MARK: - Leftover selection

    /// Per leftover group; absent = the leftovers-mode preselection (regenerable kinds only).
    private var checkedLeftovers: [String: Set<LocationKey>] = [:]

    private func leftoverSelection(_ group: LeftoverGroup) -> Set<LocationKey> {
        checkedLeftovers[group.id]
            ?? Set(group.resources.filter { $0.isPreselected(mode: .leftovers) && !isLocked($0) }.map(\.id))
    }

    public func isChecked(_ resource: AppResource, leftover group: LeftoverGroup) -> Bool {
        leftoverSelection(group).contains(resource.id)
    }

    public func toggle(_ resource: AppResource, leftover group: LeftoverGroup) {
        guard !isLocked(resource) else { return }
        var set = leftoverSelection(group)
        if set.contains(resource.id) { set.remove(resource.id) } else { set.insert(resource.id) }
        checkedLeftovers[group.id] = set
    }

    /// The group's checkbox: everything selectable, or nothing.
    public func toggle(leftover group: LeftoverGroup) {
        let selectable = Set(group.resources.filter { !isLocked($0) }.map(\.id))
        checkedLeftovers[group.id] = leftoverSelection(group) == selectable ? [] : selectable
    }

    /// (checked, selectable) resource counts of a group, for its tri-state checkbox.
    public func leftoverCheckCounts(_ group: LeftoverGroup) -> (checked: Int, selectable: Int) {
        let selection = leftoverSelection(group)
        let selectable = group.resources.filter { !isLocked($0) }
        return (selectable.filter { selection.contains($0.id) }.count, selectable.count)
    }

    public func selectedBytes(of group: LeftoverGroup) -> ByteCount {
        let selection = leftoverSelection(group)
        return group.resources.filter { selection.contains($0.id) }.reduce(0) { $0 + ($1.bytes ?? 0) }
    }

    public var selectedLeftoverItemCount: Int { leftovers.reduce(0) { $0 + leftoverSelection($1).count } }
    public var selectedLeftoverBytes: ByteCount { leftovers.reduce(0) { $0 + selectedBytes(of: $1) } }

    // MARK: - Installer selection

    public private(set) var checkedInstallers: Set<LocationKey> = []

    /// Installers are never preselected and never bulk-selected; refused files cannot be checked.
    public func toggle(_ installer: InstallerFile) {
        guard installer.candidate != nil, installer.refusal == nil else { return }
        if checkedInstallers.contains(installer.id) { checkedInstallers.remove(installer.id) } else { checkedInstallers.insert(installer.id) }
    }

    public var selectedInstallers: [InstallerFile] { installers.filter { checkedInstallers.contains($0.id) } }

    /// The installers table's row selection (not its checkboxes): the toolbar's "Finder에서 보기" reveals these, as
    /// it reveals the highlighted app or leftover group in the other lists.
    public var selectedInstallerRowIDs: Set<LocationKey> = []

    /// What "Finder에서 보기" reveals in 설치 파일: the selected rows, else the checked files.
    public var installerURLsToReveal: [URL] {
        let rows = installers.filter { selectedInstallerRowIDs.contains($0.id) }
        return (rows.isEmpty ? selectedInstallers : rows).map(\.url)
    }

    public var selectedInstallerBytes: ByteCount { selectedInstallers.reduce(0) { $0 + $1.bytes } }

    // MARK: - Bar totals (one number everywhere)

    /// Selected count and bytes of the current list's kind.
    public var barCount: Int { selectedCount(selectionKind) }

    /// Checked apps, leftover files or installer files.
    public func selectedCount(_ kind: SelectionKind) -> Int {
        switch kind {
        case .apps: checkedApps.count
        case .leftovers: selectedLeftoverItemCount
        case .installers: checkedInstallers.count
        }
    }

    /// Every checkbox the plans read, for a dry run that must still match the selection when it lands.
    private struct SelectionSignature: Equatable {
        var apps: Set<String>
        var resources: [String: Set<LocationKey>]
        var leftovers: [String: Set<LocationKey>]
        var installers: Set<LocationKey>
    }

    private var selectionSignature: SelectionSignature {
        SelectionSignature(apps: checkedApps, resources: checkedResources, leftovers: checkedLeftovers,
                           installers: checkedInstallers)
    }

    public var barBytes: ByteCount {
        switch selectionKind {
        case .apps: selectedAppsBytes
        case .leftovers: selectedLeftoverBytes
        case .installers: selectedInstallerBytes
        }
    }

    /// "선택 해제" of the current list's kind.
    public func clearSelection() {
        switch selectionKind {
        case .apps:
            let unchecked = checkedApps
            checkedApps = []
            checkedResources = [:]
            for id in unchecked { releaseResourceLoad(ifUnused: id) }
        case .leftovers:
            for group in leftovers { checkedLeftovers[group.id] = [] }
        case .installers:
            checkedInstallers = []
        }
    }

    private func resetBrowsing() {
        // The search first: its didSet may highlight a group, which the lines below clear with the rest.
        searchText = ""
        checkedApps = []
        checkedResources = [:]
        checkedLeftovers = [:]
        checkedInstallers = []
        selectedInstallerRowIDs = []
        cancelAllResourceLoads()
        resourcesByApp = [:]
        highlightedAppID = nil
        highlightedLeftoverID = nil
    }

    // MARK: - Plans (dry runs for the confirmation sheet)

    /// The uninstall / reset / leftover plan shown in the confirmation sheet; nothing runs until `execute`.
    public func plan(_ selections: [UninstallSelection], mode: UninstallMode) async -> UninstallPlan {
        await services.uninstaller.makePlan(selections, mode: mode)
    }

    /// Checked resources of each app, listed and sized first if needed: a load already running is waited for to its
    /// end, so an app whose files are still being found is never left out of the plan, and every planned file carries
    /// its walked size (the bar, the sheet and the done hero say one number). The bar's spinner covers the wait.
    public func selections(for appIDs: [String]) async -> [UninstallSelection] {
        var out: [UninstallSelection] = []
        for id in appIDs {
            guard let app = apps.first(where: { $0.id == id }), canSelect(app) else { continue }
            await loadResources(for: app)
            let checked = resourceList(for: id).filter { isChecked($0, appID: id) }
            guard !checked.isEmpty else { continue }
            out.append(UninstallSelection(subject: .app(app), resources: checked))
        }
        return out
    }

    /// The plan waiting in the confirmation sheet; the screen presents it, nothing runs until the user confirms.
    var pending: AppsPendingPlan?

    /// A dry run for the confirmation sheet is in flight: another request (the bar, the panel's buttons, Delete, a
    /// retry) is ignored until it lands.
    public private(set) var isPlanning = false
    /// The dry run has taken long enough to say so: the bar's primary shows its spinner (GlintBarAction.isBusy). Set
    /// only after `planningNoticeDelay`, so a quick dry run never flickers the bar.
    public private(set) var showsPlanning = false
    static let planningNoticeDelay: Duration = .milliseconds(250)
    /// The dry run the store waits for. A new request, a new scan, 처음으로 and leaving the screen each change it, so a
    /// plan (or its delayed notice) that comes back for an older state is dropped.
    @ObservationIgnored private var planningToken = 0

    /// The bar's "삭제": the checked apps, into the sheet.
    func requestUninstall() {
        requestSheet(emptying: .apps) { AppsPendingPlan(kind: .uninstall(await $0.planUninstall(), forceQuit: false)) }
    }

    /// The right panel's "삭제" / "초기화" for one app, into the sheet.
    func requestPlan(for app: InstalledApp, mode: UninstallMode) {
        requestSheet { AppsPendingPlan(kind: .uninstall(await $0.plan(for: app, mode: mode), forceQuit: false)) }
    }

    /// 잔여 파일 "휴지통으로 옮기기", into the sheet.
    func requestLeftovers() {
        requestSheet(emptying: .leftovers) { AppsPendingPlan(kind: .uninstall(await $0.planLeftovers(), forceQuit: false)) }
    }

    /// 설치 파일 "휴지통으로 옮기기", into the sheet.
    func requestInstallers() {
        requestSheet(emptying: .installers) { AppsPendingPlan(kind: .installers(await $0.planInstallers())) }
    }

    /// The Delete key in a list: what the bar's primary would do when something is checked; in the app list with
    /// nothing checked, the highlighted app's uninstall. Always into the confirmation sheet, never a removal.
    func requestDeleteFromKeyboard() {
        guard phase == .browsing, pending == nil else { return }
        switch selectionKind {
        case .apps:
            if !checkedApps.isEmpty {
                requestUninstall()
            } else if let app = highlightedApp, canSelect(app) {
                requestPlan(for: app, mode: .uninstall)
            }
        case .leftovers:
            if selectedLeftoverItemCount > 0 { requestLeftovers() }
        case .installers:
            if !checkedInstallers.isEmpty { requestInstallers() }
        }
    }

    /// A skipped app again, force quitting it first (the sheet says so), into the sheet.
    func requestRetry(for appID: String) {
        // The session's own selection of that app, not the checkboxes: nothing on screen changes it.
        requestSheet(followsSelection: false) { store in
            await store.retryPlan(for: appID).map { AppsPendingPlan(kind: .uninstall($0, forceQuit: true)) }
        }
    }

    /// Runs one dry run for the sheet. The sheet opens only if the screen it was asked from is still there: a new
    /// scan, 처음으로 or another module meanwhile drop it (nothing moves without a confirm, so nothing is lost).
    ///
    /// The checkboxes stay live while the dry run is out (the bar shows busy only after `planningNoticeDelay`): a plan
    /// made for a selection that changed meanwhile is made again for the one on screen, as ClutterStore.requestPlan
    /// does, so the sheet never lists an app, group or file the user has unchecked since. `emptying`: the bar's
    /// request for that kind of list, dropped (no sheet) when its selection is empty by the time the plan lands.
    private func requestSheet(emptying kind: SelectionKind? = nil, followsSelection: Bool = true,
                              _ make: @escaping (ApplicationsStore) async -> AppsPendingPlan?) {
        guard phase == .browsing || phase == .done, pending == nil, !isPlanning else { return }
        let asked = phase
        let token = beginPlanning()
        var selection = selectionSignature
        Task {
            var item = await make(self)
            while followsSelection, token == planningToken, selectionSignature != selection {
                selection = selectionSignature
                if let kind, selectedCount(kind) == 0 { break }
                item = await make(self)
            }
            guard endPlanning(token), phase == asked, let item else { return }
            if let kind, selectedCount(kind) == 0 { return }
            pending = item
        }
    }

    /// Drops the dry run in flight, if any, and the plan waiting for the sheet: the screen went away (another module)
    /// or the list it was made from did (a new scan, 처음으로).
    func abandonPlanning() {
        planningToken &+= 1
        isPlanning = false
        showsPlanning = false
        pending = nil
    }

    private func beginPlanning() -> Int {
        planningToken &+= 1
        let token = planningToken
        isPlanning = true
        Task {
            try? await Task.sleep(for: Self.planningNoticeDelay)
            // Only this dry run's notice: a later one has its own token, so this sleeper never flags it early.
            if token == planningToken, isPlanning { showsPlanning = true }
        }
        return token
    }

    /// Ends the dry run `token` started. False when it is no longer the one the store waits for (then it touches
    /// nothing: the newer state owns the planning flags).
    private func endPlanning(_ token: Int) -> Bool {
        guard token == planningToken else { return false }
        planningToken &+= 1
        isPlanning = false
        showsPlanning = false
        return true
    }

    /// The sheet's confirm: runs exactly the plan it showed.
    func confirm(_ item: AppsPendingPlan) {
        pending = nil
        switch item.kind {
        case .uninstall(let plan, let forceQuit): execute(plan, forceQuitFirst: forceQuit)
        case .installers(let plan): trashInstallers(plan)
        }
    }

    /// The bar's "삭제": every checked app with its checked resources.
    public func planUninstall() async -> UninstallPlan {
        let ids = Self.sorted(selectedApps, by: .name).map(\.id)
        return await plan(await selections(for: ids), mode: .uninstall)
    }

    /// The right panel's "삭제" or "초기화" for one app (reset keeps the bundle, launchd jobs, helpers and receipts).
    public func plan(for app: InstalledApp, mode: UninstallMode) async -> UninstallPlan {
        await plan(await selections(for: [app.id]), mode: mode)
    }

    /// The bar's "휴지통으로 옮기기" in 잔여 파일: every group with a checked resource.
    public func planLeftovers() async -> UninstallPlan {
        let selections = leftovers.compactMap { group -> UninstallSelection? in
            let checked = group.resources.filter { isChecked($0, leftover: group) }
            return checked.isEmpty ? nil : UninstallSelection(subject: .leftover(group), resources: checked)
        }
        return await plan(selections, mode: .leftovers)
    }

    /// The bar's "휴지통으로 옮기기" in 설치 파일: the checked files through the shared disposal engine.
    public func planInstallers() async -> DisposalPlan {
        let candidates = selectedInstallers.compactMap(\.candidate)
        return await services.disposal.plan(candidates, module: .applications, settings: DisposalSettings())
    }

    /// A skipped app again, with the same files (the sheet says it will be force quit first).
    public func retryPlan(for appID: String) async -> UninstallPlan? {
        guard let entry = sessionSelections[appID] else { return nil }
        return await plan([entry.selection], mode: entry.mode)
    }

    // MARK: - Run

    public private(set) var stage: UninstallStage?
    public private(set) var removingProgress: DisposalProgress?
    public private(set) var report: UninstallReport?
    public private(set) var skipped: [SkippedApp] = []
    /// The plan being run (or last run), for the removing screen's stage list.
    public private(set) var activePlan: UninstallPlan?
    public private(set) var activeInstallerPlan: DisposalPlan?
    public private(set) var installerReport: DisposalReport?

    /// The session the done screen shows (a force-quit retry adds to it).
    public private(set) var doneMode: DoneMode?
    public private(set) var outcomes: [Outcome] = []
    /// Items that stayed where they were (refused or failed at execute), by subject.
    public private(set) var failedItems: [(subjectID: String, result: DisposalItemResult)] = []
    public private(set) var notes: [String] = []
    /// Apps force quit during this session (for the done facts).
    public private(set) var forceQuitApps: [String] = []
    @ObservationIgnored private var sessionSelections: [String: (selection: UninstallSelection, mode: UninstallMode)] = [:]

    /// The removing bar's "항목 N개 중 M개 옮김": every item the sheet promised (the Trash stage's items and the
    /// administrator-owned ones, which go to the Trash too: the 재검증 row and the sheet's "모두 N개 항목" count both),
    /// and of them those already moved: the Trash stage's own progress, plus the administrator items once their stage
    /// is behind the run (that step reports no progress of its own), less those of an app the run skipped.
    public var removingItemCounts: (completed: Int, total: Int) {
        Self.removingItemCounts(plan: activePlan, installerPlan: activeInstallerPlan, progress: removingProgress,
                                stage: stage, skipped: skipped)
    }

    static func removingItemCounts(plan: UninstallPlan?, installerPlan: DisposalPlan?, progress: DisposalProgress?,
                                   stage: UninstallStage?, skipped: [SkippedApp]) -> (completed: Int, total: Int) {
        let privileged = plan?.privileged ?? []
        let trashTotal = plan?.userDisposal.items.count ?? installerPlan?.items.count ?? progress?.total ?? 0
        let pastPrivileged = stage == .trashing || stage == .forgettingReceipts || stage == .rescanning
        let skippedIDs = Set(skipped.map(\.appID))
        let privilegedDone = pastPrivileged ? privileged.filter { !skippedIDs.contains($0.appID) }.count : 0
        return ((progress?.completed ?? 0) + privilegedDone, trashTotal + privileged.count)
    }

    /// The run the done screen shows (the plan's id): its reveal and completion sequence play once per run, so a
    /// force-quit retry plays again and a sidebar return shows the result at rest.
    public var lastRunID: UUID? { activePlan?.runID ?? activeInstallerPlan?.runID }

    /// When the session's last run ended (its month names the deletion log the run wrote to) and how long the
    /// session's runs took together (a force-quit retry adds its own, not the time spent deciding on it).
    public private(set) var runFinishedAt: Date?
    public private(set) var doneDuration: TimeInterval = 0
    @ObservationIgnored private var runStartedAt: Date?

    /// Free space for important use (volumeAvailableCapacityForImportantUsage) before the session's first run and after
    /// its last, as the disposal engine measured them (nil when it did not): the hero's "여유 공간 A → B" (§10.11).
    /// A force-quit retry keeps the session's "before" and brings its own "after".
    public private(set) var doneFreeBefore: ByteCount?
    public private(set) var doneFreeAfter: ByteCount?
    @ObservationIgnored private var runIsRetry = false

    /// This month's deletion log (AppPaths.deletionLog, one file a month): every item the runs moved was written to it
    /// before it moved, through the same disposal engine as every other module. The done screen's "감사 기록".
    public var deletionLogURL: URL {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: runFinishedAt ?? Date())
        return AppPaths.deletionLog(year: c.year ?? 2026, month: c.month ?? 1)
    }

    public func revealDeletionLog() async {
        await services.workspace.revealInFinder([deletionLogURL])
    }

    /// Moved bytes of the session: the sum of the per-subject rows (the hero, the bar and the rows agree).
    public var doneBytes: ByteCount { outcomes.reduce(0) { $0 + $1.movedBytes } }
    public var doneSubjectCount: Int { outcomes.filter { $0.state == .done }.count }
    public var doneSkipped: [Outcome] { outcomes.filter { $0.state != .done } }
    public var doneItemCount: Int { outcomes.reduce(0) { $0 + $1.movedCount } }
    /// Of the session's moved items: those deleted for good (not in the Trash, no Put Back).
    public var doneRemovedCount: Int { outcomes.reduce(0) { $0 + $1.removedCount } }
    public var doneRemovedBytes: ByteCount { outcomes.reduce(0) { $0 + $1.removedBytes } }
    /// Of the session's moved bytes: what sits in the Trash (freed when it is emptied).
    public var doneTrashedBytes: ByteCount { doneBytes - doneRemovedBytes }

    /// Runs a confirmed uninstall plan (any mode). `forceQuitFirst`: the retry path, force quitting the plan's apps.
    public func execute(_ plan: UninstallPlan, forceQuitFirst: Bool = false) {
        guard phase == .browsing || phase == .done else { return }
        beginRun(retry: phase == .done)
        doneMode = switch plan.mode {
        case .uninstall: .uninstall
        case .reset: .reset
        case .leftovers: .leftovers
        }
        activePlan = plan
        activeInstallerPlan = nil
        for selection in plan.selections { sessionSelections[Self.subjectID(selection.subject)] = (selection, plan.mode) }
        let services = services
        runTask = Task { [weak self] in
            if forceQuitFirst {
                for app in plan.toQuit {
                    _ = await self?.forceQuit(app)
                }
            }
            var report: UninstallReport?
            for await event in services.uninstaller.execute(plan) {
                guard let self else { return }
                switch event {
                case .stage(let s): self.stage = s
                case .appSkipped(let s): self.skipped.append(s)
                case .disposal(let d): if case .progress(let p) = d { self.removingProgress = p }
                case .finished(let r):
                    report = r
                    self.report = r
                }
            }
            guard let self else { return }
            if let report { self.finish(plan, report: report) }
            self.endRun()
            self.phase = .done
        }
    }

    /// Force quits an app (the skipped-app retry). Returns what happened.
    @discardableResult
    public func forceQuit(_ app: InstalledApp) async -> QuitOutcome {
        let outcome = await services.processes.forceQuit(bundle: app.url)
        if outcome == .quit, !forceQuitApps.contains(app.id) { forceQuitApps.append(app.id) }
        return outcome
    }

    /// Runs a confirmed installer plan through the shared disposal engine (everything to the Trash).
    public func trashInstallers(_ plan: DisposalPlan) {
        guard phase == .browsing || phase == .done else { return }
        beginRun(retry: false)
        doneMode = .installers
        activePlan = nil
        activeInstallerPlan = plan
        stage = .trashing
        removingProgress = DisposalProgress(completed: 0, total: plan.items.count, freedBytes: 0, trashedBytes: 0)
        let services = services
        runTask = Task { [weak self] in
            var final: DisposalReport?
            for await event in services.disposal.execute(plan) {
                guard let self else { return }
                switch event {
                case .started: break
                case .progress(let p): self.removingProgress = p
                case .item: break
                case .finished(let r): final = r
                }
            }
            guard let self else { return }
            self.installerReport = final
            if let final { self.finishInstallers(plan, report: final) }
            self.endRun()
            self.phase = .done
        }
    }

    private func beginRun(retry: Bool) {
        if !retry {
            outcomes = []
            failedItems = []
            notes = []
            forceQuitApps = []
            sessionSelections = [:]
            doneDuration = 0
            doneFreeBefore = nil
            doneFreeAfter = nil
        }
        runIsRetry = retry
        runStartedAt = Date()
        phase = .removing
        stage = nil
        removingProgress = nil
        report = nil
        installerReport = nil
        skipped = []
    }

    /// The run's free-space measurements into the session's: the first run's "before", the newest "after".
    private func recordFreeSpace(_ report: DisposalReport) {
        if !runIsRetry { doneFreeBefore = report.availableImportantBefore }
        if let after = report.availableImportantAfter { doneFreeAfter = after }
    }

    private func endRun() {
        let now = Date()
        if let start = runStartedAt { doneDuration += max(now.timeIntervalSince(start), 0) }
        runStartedAt = nil
        runFinishedAt = now
    }

    static func subjectID(_ subject: UninstallSubject) -> String {
        switch subject {
        case .app(let app): app.id
        case .leftover(let group): group.id
        }
    }

    static func subjectName(_ subject: UninstallSubject) -> String {
        switch subject {
        case .app(let app): app.name
        case .leftover(let group): group.displayName
        }
    }

    private func finish(_ plan: UninstallPlan, report: UninstallReport) {
        recordFreeSpace(report.disposal)
        // Planned bytes per candidate (the disposal engine trashes exactly what it planned).
        var plannedBytes: [LocationKey: ByteCount] = [:]
        for item in plan.userDisposal.items { plannedBytes[item.id] = item.candidate.allocatedBytes }
        for item in plan.privileged { plannedBytes[item.candidate.id] = item.candidate.allocatedBytes }
        var owner: [LocationKey: String] = [:]
        for selection in plan.selections {
            let id = Self.subjectID(selection.subject)
            for resource in selection.resources { owner[resource.id] = id }
        }
        let results = report.disposal.results + report.privilegedResults
        let moved = results.filter { $0.outcome == .trashed || $0.outcome == .removed }
        let skippedByID = Dictionary(report.skippedApps.map { ($0.appID, $0.reason) }, uniquingKeysWith: { a, _ in a })
        let retried = Set(plan.selections.map { Self.subjectID($0.subject) })
        failedItems.removeAll { retried.contains($0.subjectID) }

        for selection in plan.selections {
            let id = Self.subjectID(selection.subject)
            let mine = moved.filter { owner[$0.id] == id }
            let failed = results.filter { owner[$0.id] == id && $0.outcome != .trashed && $0.outcome != .removed }
            failedItems += failed.map { (id, $0) }
            let app: InstalledApp? = if case .app(let a) = selection.subject { a } else { nil }
            let removed = mine.filter { $0.outcome == .removed }
            let outcome = Outcome(id: id, name: Self.subjectName(selection.subject), movedCount: mine.count,
                                  movedBytes: mine.reduce(0) { $0 + (plannedBytes[$1.id] ?? 0) },
                                  failedCount: failed.count,
                                  state: skippedByID[id].map(Outcome.State.skipped) ?? .done, app: app,
                                  removedCount: removed.count,
                                  removedBytes: removed.reduce(0) { $0 + (plannedBytes[$1.id] ?? 0) })
            if let i = outcomes.firstIndex(where: { $0.id == id }) { outcomes[i] = outcome } else { outcomes.append(outcome) }
        }
        for note in report.notes where !notes.contains(note) { notes.append(note) }

        // The lists follow what really moved.
        let movedIDs = Set(moved.map(\.id))
        let completed = Set(report.completedApps)
        switch plan.mode {
        case .uninstall, .reset:
            var removedApps: Set<String> = []
            for selection in plan.selections {
                guard case .app(let app) = selection.subject, completed.contains(app.id) else { continue }
                if plan.mode == .uninstall, selection.resources.contains(where: { $0.kind == .bundle && movedIDs.contains($0.id) }) {
                    removedApps.insert(app.id)
                }
                // A load still sizing the pre-run list would write it back: it stops first, then the list goes.
                cancelResourceLoad(app.id)
                resourcesByApp[app.id] = nil
                checkedResources[app.id] = nil
            }
            apps.removeAll { removedApps.contains($0.id) }
            checkedApps.subtract(completed)
            if let id = highlightedAppID, removedApps.contains(id) { highlightedAppID = nil }
            if var o = overview, !removedApps.isEmpty {
                o.unusedAppIDs.removeAll { removedApps.contains($0) }
                o.appCount = max(o.appCount - removedApps.count, 0)
                overview = o
            }
        case .leftovers:
            guard var o = overview else { break }
            o.leftovers = o.leftovers.compactMap { group in
                guard completed.contains(group.id) else { return group }
                var g = group
                g.resources.removeAll { movedIDs.contains($0.id) }
                guard !g.resources.isEmpty else { return nil }
                g.totalBytes = g.resources.reduce(0) { $0 + ($1.bytes ?? 0) }
                g.regenerableBytes = g.resources.filter { $0.kind.isRegenerable }.reduce(0) { $0 + ($1.bytes ?? 0) }
                return g
            }
            for id in completed { checkedLeftovers[id] = nil }
            if let id = highlightedLeftoverID, !o.leftovers.contains(where: { $0.id == id }) { highlightedLeftoverID = nil }
            overview = o
            ensureLeftoverHighlight()
        }
    }

    /// Checkup can remove a cache also found as an app leftover. Reflect successful removals without a rescan
    /// that would discard the user's remaining selections. Partial/failed removals stay visible for review.
    func reconcileDisposedResources(_ results: [DisposalItemResult]) {
        let paths = results.filter { $0.outcome == .removed || $0.outcome == .trashed }.map(\.path)
        guard !paths.isEmpty, var overview else { return }
        overview.leftovers = overview.leftovers.compactMap { group in
            var group = group
            group.resources.removeAll { resource in
                let path = resource.url.path(percentEncoded: false)
                return paths.contains { path == $0 || path.hasPrefix($0 + "/") }
            }
            let remaining = Set(group.resources.map(\.id))
            if let selected = checkedLeftovers[group.id] { checkedLeftovers[group.id] = selected.intersection(remaining) }
            guard !group.resources.isEmpty else { return nil }
            group.totalBytes = group.resources.reduce(0) { $0 + ($1.bytes ?? 0) }
            group.regenerableBytes = group.resources.filter { $0.kind.isRegenerable }.reduce(0) { $0 + ($1.bytes ?? 0) }
            return group
        }
        self.overview = overview
        if let id = highlightedLeftoverID, !overview.leftovers.contains(where: { $0.id == id }) { highlightedLeftoverID = nil }
        ensureLeftoverHighlight()
    }

    private func finishInstallers(_ plan: DisposalPlan, report: DisposalReport) {
        recordFreeSpace(report)
        let byID = Dictionary(report.results.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var moved: Set<LocationKey> = []
        for item in plan.items {
            let result = byID[item.id]
            let ok = result?.outcome == .trashed || result?.outcome == .removed
            if ok { moved.insert(item.id) } else if let result { failedItems.append((item.id, result)) }
            let removed = ok && result?.outcome == .removed
            outcomes.append(Outcome(id: item.id, name: item.candidate.name, movedCount: ok ? 1 : 0,
                                    movedBytes: ok ? item.candidate.allocatedBytes : 0, failedCount: ok ? 0 : 1,
                                    state: .done, app: nil, removedCount: removed ? 1 : 0,
                                    removedBytes: removed ? item.candidate.allocatedBytes : 0))
        }
        for refused in plan.refused {
            failedItems.append((refused.candidateID, DisposalItemResult(id: refused.candidateID, origin: .installer(.dmg), path: refused.path,
                                                                     method: .moveToTrash, outcome: .skipped, freedBytes: 0,
                                                                     failure: .refused(refused.refusal))))
        }
        checkedInstallers.subtract(moved)
        selectedInstallerRowIDs.subtract(moved)
        if var o = overview {
            o.installers.removeAll { moved.contains($0.id) }
            overview = o
        }
    }

    /// Back to the list after a run (the list already reflects what moved). An app the run reset stays highlighted
    /// with its list dropped (`finish`): it loads again, so the panel never says it has no files.
    public func backToBrowsing() {
        ensureLeftoverHighlight()
        if let app = highlightedApp { startLoadingResources(for: app) }
        phase = .browsing
    }

    // MARK: - Workspace (through the store)

    public func revealInFinder(_ urls: [URL]) async {
        guard !urls.isEmpty else { return }
        await services.workspace.revealInFinder(urls)
    }

    @discardableResult
    public func openLoginItemsSettings() async -> Bool { await services.workspace.openLoginItemsSettings() }

    @discardableResult
    public func openFullDiskAccessSettings() async -> Bool { await services.workspace.openFullDiskAccessSettings() }

    // MARK: - Icons

    /// Cached per app id; a cached nil means the bundle is not on this disk.
    @ObservationIgnored private var icons: [String: NSImage?] = [:]

    /// The app's Finder icon (cached), or nil when the bundle is not on this disk (the screens draw a placeholder
    /// glyph then: the generic application bitmap read as a broken blank square).
    public func icon(for app: InstalledApp) -> NSImage? {
        if let cached = icons[app.id] { return cached }
        let path = app.url.path(percentEncoded: false)
        let image: NSImage? = FileManager.default.fileExists(atPath: path) ? NSWorkspace.shared.icon(forFile: path) : nil
        icons[app.id] = .some(image)
        return image
    }
}
