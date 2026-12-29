import Foundation
import GlintCore
import Observation

/// 공간 지도: pick a target, scan it into a FileTree, browse one level at a time, select rows, remove.
@Observable
public final class SpaceMapStore {
    public enum Phase: Equatable { case idle, scanning, map, removing, done }

    public private(set) var phase: Phase = .idle
    public private(set) var targets: [ScanTarget] = []
    public var chosenTarget: ScanTarget?
    public var chosenFolder: URL?
    public private(set) var progress: ScanProgress?
    public private(set) var failure: ScanFailure?
    public private(set) var navigation: MapNavigation?
    public private(set) var currentRows: [MapNode] = []
    public private(set) var breadcrumbs: [MapNode] = []
    public private(set) var rootNode: MapNode?
    public private(set) var usage: VolumeUsage?
    public private(set) var selected: Set<FileTree.NodeID> = []
    public private(set) var hovered: FileTree.NodeID?
    public private(set) var report: DisposalReport?
    public private(set) var itemResults: [DisposalItemResult] = []
    public private(set) var refused: [RefusedItem] = []
    public private(set) var removingProgress: DisposalProgress?
    public var rowLimit = 40

    /// The selected nodes themselves (any level), so the bar can say "폴더 2개" without the tree.
    public private(set) var selectedNodes: [FileTree.NodeID: MapNode] = [:]
    /// Full paths of the current level's rows and of the current folder (filled with every level).
    public private(set) var rowPaths: [FileTree.NodeID: String] = [:]
    /// When the map on screen was computed (the scan end), for "오후 3:07에 계산함".
    public private(set) var scannedAt: Date?
    /// The confirmation sheet's content: what will move to the Trash and what cannot (with reasons).
    public private(set) var review: SpaceMapReview?
    /// Rows the last confirmed plan left out (refused at review or plan time), shown on the done screen.
    public private(set) var skippedAtReview: [SpaceMapReview.Refused] = []
    /// Size of each planned item of the last run (a trashed item frees 0 bytes, so results carry no size of their own).
    public private(set) var movedBytes: [LocationKey: ByteCount] = [:]
    /// "정보" popover content, and the node it was loaded for. The popover names that node, never whatever the
    /// inspector points at by the time it shows (hover moves on while the info loads and while the popover is up).
    public private(set) var info: ItemInfo?
    public private(set) var infoNode: MapNode?
    public var infoNodeID: FileTree.NodeID? { infoNode?.id }
    /// Name of the target the current map was drawn from ("Macintosh HD", or the chosen folder's Finder name).
    public private(set) var mapTitle: String = ""
    /// Finder's names of the plain folders seen on this map ("Users" → "사용자"), read with each level (never during
    /// the scan) and kept for the session, so a selection made on another level is named the same way in the sheet.
    /// The model keeps the POSIX name: paths, kinds, symbols, the review's lookups and deletion all use it.
    public private(set) var displayNames: [FileTree.NodeID: String] = [:]
    /// The review the sheet's confirm accepted: the move starts once the sheet is gone (`startAcceptedReview`), so
    /// the removing screen, the bar and the toolbar change in one step instead of the bar trailing the sheet.
    public private(set) var acceptedReview: SpaceMapReview?
    /// On-screen names of the last run's items, by normalized path (the done screen's rows).
    public private(set) var runNames: [String: String] = [:]
    /// The level on screen. It changes in the same step as `currentRows`, `breadcrumbs` and `rowPaths`, so a level
    /// change is one transaction the map can animate (DESIGN.md §7).
    public private(set) var levelID: FileTree.NodeID?
    /// How the last level change moved: into a child folder, out to an ancestor, or a jump elsewhere.
    public private(set) var levelMotion = LevelMotion.jump
    /// Where the inspector target last came from: pointing at a bubble scrolls the list to its row.
    public private(set) var hoverOrigin: HoverOrigin = .list
    /// When the running (or last) scan started, for the bar's elapsed time.
    public private(set) var scanStartedAt: Date?
    /// The confirmation sheet's dry-run plan is being built (the bar's primary waits meanwhile).
    public private(set) var isPreparingReview = false
    /// Bumped whenever a dry run in flight stops mattering (a new scan, 다른 위치, a removal, leaving the module), so
    /// its review never lands on a screen it was not built for.
    @ObservationIgnored private var reviewToken = 0

    private let services: Services
    private var session: (any MapBrowsing)?
    private var scanRoot: AllowedRoot?
    private var task: Task<Void, Never>?
    private var ignore: IgnoreMatcher = .empty()
    /// Ancestors (breadcrumb ids) of each selected node at selection time: a folder inside a selected folder is
    /// already covered, and selecting a folder drops its selected descendants, so bytes are never counted twice.
    private var selectionAncestors: [FileTree.NodeID: [FileTree.NodeID]] = [:]
    /// Hash of the level's rows (ids, sizes, flags); keys the bubble cache, so returning to a level reuses its layout.
    private var rowsSignature = 0
    /// Bumped with every new session, so a level refresh that outlives its session never publishes.
    private var sessionGeneration = 0
    /// The running scan is still reading its volume's usage (the ring holds at 0 until the total is known or not).
    private var usagePending = false
    @ObservationIgnored private var bubbleCache: [FileTree.NodeID: (key: BubbleCacheKey, bubbles: [MapBubble])] = [:]

    private let defaults: UserDefaults?
    private static let growthKey = "space.growth.v1"
    public private(set) var growth: SpaceGrowth?
    public private(set) var baseline: SpaceGrowth.Snapshot?

    public init(services: Services, defaults: UserDefaults? = nil) {
        self.services = services
        self.defaults = defaults
        if let data = defaults?.data(forKey: Self.growthKey), data.count < 65_536 {
            baseline = try? JSONDecoder().decode(SpaceGrowth.Snapshot.self, from: data)
        }
    }

    func saveBaseline() {
        guard let snapshot = growth?.snapshot, let data = try? JSONEncoder().encode(snapshot) else { return }
        defaults?.set(data, forKey: Self.growthKey)
        baseline = snapshot
    }

    func forgetBaseline() {
        defaults?.removeObject(forKey: Self.growthKey)
        baseline = nil
    }

    // MARK: Targets

    public func loadTargets() {
        Task { [weak self] in await self?.refreshTargets() }
    }

    /// Awaitable form of `loadTargets()` (tests, volume changes).
    public func refreshTargets() async {
        targets = await services.volumes.scanTargets()
        await services.rootResolver.updateVolumes(targets)
        if let chosen = chosenTarget, let fresh = targets.first(where: { $0.id == chosen.id }) {
            chosenTarget = fresh
        } else {
            chosenTarget = targets.first { $0.isRootFileSystem } ?? targets.first
        }
    }

    public func choose(_ target: ScanTarget) {
        chosenTarget = target
        chosenFolder = nil
    }

    /// "폴더 선택…": the system open panel through the workspace service. The target follows the folder's volume.
    public func chooseFolder() async {
        guard let url = await services.workspace.chooseFolder() else { return }
        chosenFolder = url
        let path = url.standardizedFileURL.path(percentEncoded: false)
        let owner = targets
            .filter { t in
                let mount = t.url.standardizedFileURL.path(percentEncoded: false)
                return mount == "/" || path == mount || path.hasPrefix(mount.hasSuffix("/") ? mount : mount + "/")
            }
            .max { $0.url.path(percentEncoded: false).count < $1.url.path(percentEncoded: false).count }
        if let owner { chosenTarget = owner }
    }

    public func clearFolder() { chosenFolder = nil }

    /// A chosen folder as Finder names it ("다운로드"), for the start screen and the map's title.
    static func folderTitle(_ url: URL) -> String {
        let path = url.standardizedFileURL.path(percentEncoded: false)
        return SpaceMapText.folderDisplayName(path: path, posixName: url.lastPathComponent) ?? url.lastPathComponent
    }

    public var selectedBytes: ByteCount { currentRows.filter { selected.contains($0.id) }.reduce(0) { $0 + $1.bytes } }

    public var storage: StorageBreakdown? { usage.map { StorageBreakdown(usage: $0, selected: selectedBytesTotal) } }
    public private(set) var selectedBytesTotal: ByteCount = 0

    /// The selected rows' sizes as the map writes them (list, bubbles, inspector), so they visibly add up to the total
    /// beside them ("그중 선택" and the bar's amount; DESIGN.md §12.2: "선택 18.2 + 8.3 = 26.5 GB"): rounded on their
    /// own, 6.34 + 1.62 GB read 6.3 + 1.6 beside 8.0 GB, so they take one more decimal (`SpaceMapText.sizes`, as the
    /// sheet and the done screen do). Only the rows whose text changes are listed. Empty when the usual sizes already
    /// add up, when one row is selected, or when part of the selection lies on another level (this level then holds
    /// only some of the parts).
    public func selectionSizeTexts() -> [FileTree.NodeID: String] {
        guard selected.count > 1 else { return [:] }
        let onLevel = currentRows.compactMap { selected.contains($0.id) ? $0.id : nil }
        guard onLevel.count == selected.count else { return [:] }
        let bytes = onLevel.map { selectedNodes[$0]?.bytes ?? 0 }
        let texts = SpaceMapText.sizes(bytes, addingUpTo: selectedBytesTotal)
        var changed: [FileTree.NodeID: String] = [:]
        for (index, id) in onLevel.enumerated() where texts[index] != SpaceMapText.size(bytes[index]) {
            changed[id] = texts[index]
        }
        return changed
    }

    /// A row's size as the map writes it: its `selectionSizeTexts` form when it has one, else the usual one.
    public func sizeText(_ node: MapNode, in selectionTexts: [FileTree.NodeID: String]) -> String {
        selectionTexts[node.id] ?? SpaceMapText.size(node.bytes)
    }

    // MARK: Scan

    public func startScan() {
        guard let target = chosenTarget else { return }
        task?.cancel()
        phase = .scanning
        progress = nil
        failure = nil
        clearSelection()
        hovered = nil
        report = nil
        itemResults = []
        abandonReview()
        acceptedReview = nil
        dismissInfo()
        scanStartedAt = Date()
        usagePending = chosenFolder == nil
        let root: ScanRoot = if let folder = chosenFolder { .folder(folder) } else { target.root }
        mapTitle = chosenFolder.map(Self.folderTitle) ?? target.name
        let request = ScanRequest(root: root, ignore: ignore, deny: [])
        task = Task { [weak self] in
            guard let self else { return }
            do { ignore = try await services.ignoreList.load() } catch { ignore = .empty() }
            var req = request
            req.ignore = ignore
            req.fullDiskAccess = await services.permissions.fullDiskAccess()
            let measured = try? await services.volumes.usage(for: target.url)
            // A scan replaced meanwhile leaves the usage (and its pending flag) to the scan that replaced it.
            guard !Task.isCancelled else { return }
            usage = measured
            usagePending = false
            for await event in services.disk.scan(req) {
                if Task.isCancelled { break }
                switch event {
                case .progress(let p): progress = p
                case .failed(let f):
                    failure = f
                    phase = session == nil ? .idle : .map
                case .finished(let tree):
                    await openSession(tree, target: target, access: req.fullDiskAccess)
                }
            }
        }
    }

    /// Opens the map of a finished scan. Everything it waits for (the deletion root, the root node, the first level)
    /// is read before anything is published, and a 중지 (Esc) that lands meanwhile stands: `cancelScan` has already put
    /// the screen back (idle, or the map that was there), so the new map is dropped instead of flipping the screen to
    /// it. The publish itself has no await in it, so nothing can stop it halfway.
    private func openSession(_ tree: FileTree, target: ScanTarget, access: FullDiskAccessStatus) async {
        // The deletion root is the home folder (or the volume mount) regardless of the folder chosen for scanning.
        let kind: RootKind = if let id = target.identity?.volumeUUID, !target.isRootFileSystem { .diskMapVolume(volumeUUID: id) } else { .diskMapHome }
        // Roots are derived by the policy; the fake services carry their own. Ask the disk service for a session.
        // A view-only volume (Time Machine, another macOS install) has no deletion root of its own; it is still
        // browsable, with the home root standing in so every row there stays view-only (refused at review).
        var resolved = try? await makeRoot(kind)
        if resolved == nil, case .viewOnly = target.deletion { resolved = try? await makeRoot(.diskMapHome) }
        guard !Task.isCancelled else { return }
        guard let root = resolved else { failure = .rootUnreadable(posixCode: 0); phase = .idle; return }
        let s = services.disk.makeSession(tree, scanRoot: root, ignore: ignore)
        let top = await s.rootNode()
        let analysis = await SpaceGrowth.analyze(tree, volume: target.id, access: access)
        let level = await readLevel(tree.root, in: s, known: [:])
        guard !Task.isCancelled else { return }
        growth = analysis
        scanRoot = root
        session = s
        sessionGeneration += 1
        bubbleCache = [:]
        // A new map starts without a level to move from: its first level appears (entrance), it does not zoom.
        levelID = nil
        levelMotion = .jump
        navigation = MapNavigation(current: tree.root)
        rootNode = top
        scannedAt = Date()
        displayNames = [:]
        publish(level)
        phase = .map
        progress = nil
    }

    /// The disk service resolves roots through its own safety policy; the store only names the kind.
    private func makeRoot(_ kind: RootKind) async throws -> AllowedRoot {
        try await services.rootResolver.resolveRoot(kind).get()
    }

    /// Waits for the running scan or disposal task (점검 drives the module stores this way).
    public func awaitTask() async { await task?.value }

    public func cancelScan() {
        task?.cancel()
        task = nil
        phase = session == nil ? .idle : .map
        progress = nil
    }

    public func startOver() {
        task?.cancel()
        task = nil
        session = nil
        sessionGeneration += 1
        navigation = nil
        currentRows = []
        breadcrumbs = []
        growth = nil
        rootNode = nil
        rowPaths = [:]
        displayNames = [:]
        levelID = nil
        levelMotion = .jump
        rowsSignature = 0
        bubbleCache = [:]
        clearSelection()
        hovered = nil
        report = nil
        itemResults = []
        abandonReview()
        acceptedReview = nil
        skippedAtReview = []
        dismissInfo()
        scannedAt = nil
        phase = .idle
    }

    /// Share of the scan done, when it can be known: a whole-volume scan ends near the volume's used bytes. A scan
    /// without a total (a folder, or a volume whose usage could not be read) has no fraction (nil): the ring sweeps
    /// without one instead of faking progress by time, which would show unfinished work as nearly done (DESIGN.md
    /// §10.9). While the volume's usage is still being read the ring holds at 0, so it never flips sweep → arc.
    public var scanFraction: Double? {
        guard chosenFolder == nil else { return nil }
        guard let usage, usage.used > 0 else { return usagePending ? 0 : nil }
        guard let progress else { return 0 }
        return min(Double(progress.allocatedBytes) / Double(usage.used + usage.purgeable), 0.98)
    }

    /// Whole seconds since the scan started (the bar's "12초째").
    public func scanElapsedSeconds(now: Date = Date()) -> Int {
        guard let scanStartedAt else { return 0 }
        return max(Int(now.timeIntervalSince(scanStartedAt)), 0)
    }

    // MARK: Browsing

    /// Reads the level `navigation` points at, then publishes rows, breadcrumbs, paths and the level id together (no
    /// await between them), so the screen never renders new rows under old breadcrumbs and a level change is one
    /// transaction the map can animate. A refresh overtaken by a newer navigation (or a new session) publishes nothing.
    private func refreshLevel() async {
        guard let session, let navigation else { return }
        let target = navigation.current
        let generation = sessionGeneration
        let level = await readLevel(target, in: session, known: displayNames)
        guard generation == sessionGeneration, self.navigation?.current == target else { return }
        publish(level)
    }

    /// One level as read from a session, not yet on screen.
    private struct LevelRead {
        var target: FileTree.NodeID
        var rows: [MapNode]
        var crumbs: [MapNode]
        var paths: [FileTree.NodeID: String]
        var names: [FileTree.NodeID: String]
    }

    /// `known`: the names already read on this session's map (a new session knows none).
    private func readLevel(_ target: FileTree.NodeID, in session: any MapBrowsing,
                           known: [FileTree.NodeID: String]) async -> LevelRead {
        let rows = await session.children(of: target, limit: rowLimit).filter { !$0.extra.contains(.removed) }
        let crumbs = await session.ancestors(of: target)
        var paths: [FileTree.NodeID: String] = [:]
        var folders: [FolderName] = []
        for node in rows + crumbs where node.id != FileTree.none {
            guard let url = await session.url(of: node.id) else { continue }
            let path = url.path(percentEncoded: false)
            paths[node.id] = path
            if Self.isPlainFolder(node), known[node.id] == nil {
                folders.append(FolderName(id: node.id, path: path, posixName: node.name))
            }
        }
        let names = folders.isEmpty ? [:] : await Self.readFolderNames(folders)
        return LevelRead(target: target, rows: rows, crumbs: crumbs, paths: paths, names: names)
    }

    /// A folder that is neither a package (its localized name may drop the extension), a synthetic row nor the scan
    /// root ("/", named after the volume).
    private static func isPlainFolder(_ node: MapNode) -> Bool {
        node.kind.contains(.directory) && !node.kind.contains(.package) && node.synthetic == nil
            && !node.kind.contains(.aggregate) && !node.name.isEmpty && node.name != "/"
    }

    private struct FolderName: Sendable {
        var id: FileTree.NodeID
        var path: String
        var posixName: String
    }

    /// Finder's names of `folders` (the POSIX name where Finder keeps it), read off the main actor: a level has at
    /// most `rowLimit` rows, and a slow volume must not stall the screen.
    @concurrent private static func readFolderNames(_ folders: [FolderName]) async -> [FileTree.NodeID: String] {
        var names: [FileTree.NodeID: String] = [:]
        for folder in folders {
            names[folder.id] = SpaceMapText.folderDisplayName(path: folder.path, posixName: folder.posixName)
                ?? folder.posixName
        }
        return names
    }

    /// Rows, breadcrumbs, paths and the level id in one step (no await between them).
    private func publish(_ level: LevelRead) {
        let motion = levelID == nil ? LevelMotion.jump : Self.levelMotion(from: breadcrumbs.map(\.id), to: level.crumbs.map(\.id))
        currentRows = level.rows
        breadcrumbs = level.crumbs
        rowPaths = level.paths
        displayNames.merge(level.names) { _, new in new }
        rowsSignature = Self.signature(level.rows)
        if levelID != level.target {
            levelMotion = motion
            levelID = level.target
        }
        if let hovered, !level.rows.contains(where: { $0.id == hovered }) { self.hovered = nil }
    }

    /// Into a child (the new path extends the old one), out to an ancestor (the old path extends the new one), or a jump.
    static func levelMotion(from old: [FileTree.NodeID], to new: [FileTree.NodeID]) -> LevelMotion {
        guard let previous = old.last, !new.isEmpty else { return .jump }
        if new.count > old.count, Array(new.prefix(old.count)) == old {
            return LevelMotion(direction: .into, pivot: new[old.count], previous: previous)
        }
        if old.count > new.count, Array(old.prefix(new.count)) == new {
            return LevelMotion(direction: .outOf, pivot: old[new.count], previous: previous)
        }
        return LevelMotion(direction: .jump, pivot: nil, previous: previous)
    }

    private static func signature(_ rows: [MapNode]) -> Int {
        var hasher = Hasher()
        for row in rows { hasher.combine(row) }
        return hasher.finalize()
    }

    /// Where the last level change pivots, in unit coordinates of the bubble field: for a move into a folder, that
    /// folder's bubble on the previous level; for a move out, the folder that was left, as a bubble of the new level.
    /// Nil when that folder was not drawn as its own bubble (the change then zooms about the centre). Reads the layout
    /// cache only: call it after `bubbles(width:height:)` for the level on screen.
    public func levelPivot() -> (x: Double, y: Double)? {
        guard let pivot = levelMotion.pivot,
              let level = levelMotion.direction == .into ? levelMotion.previous : levelID,
              let entry = bubbleCache[level], entry.key.width > 0, entry.key.height > 0,
              let bubble = entry.bubbles.first(where: { $0.node?.id == pivot }) else { return nil }
        return (bubble.x / entry.key.width, bubble.y / entry.key.height)
    }

    /// The folder on screen.
    public var currentFolder: MapNode? { breadcrumbs.last ?? rootNode }

    public func canOpen(_ node: MapNode) -> Bool {
        node.kind.contains(.directory) && node.synthetic == nil && node.id != FileTree.none
            && !node.kind.contains(.mountPoint) && !node.kind.contains(.dataless) && !node.kind.contains(.package)
            && !node.extra.contains(.needsFullDiskAccess)
    }

    /// Opens a folder of the level. Opening the folder already on its way to the screen (a third click, or a second
    /// Return on the old level's bubble before the new level publishes) adds no second history entry, so the first
    /// ⌘[ always goes back.
    public func open(_ node: MapNode) {
        guard canOpen(node), node.id != navigation?.current else { return }
        navigation?.open(node.id)
        hovered = nil
        Task { await refreshLevel() }
    }

    public var canGoBack: Bool { navigation?.canGoBack ?? false }
    public var canGoForward: Bool { navigation?.canGoForward ?? false }
    public var canGoUp: Bool { breadcrumbs.count > 1 }

    public func goBack() { navigation?.goBack(); hovered = nil; Task { await refreshLevel() } }
    public func goForward() { navigation?.goForward(); hovered = nil; Task { await refreshLevel() } }
    public func goUp() {
        guard let parent = breadcrumbs.dropLast().last else { return }
        navigation?.open(parent.id)
        hovered = nil
        Task { await refreshLevel() }
    }
    public func jump(to node: MapNode) {
        guard node.id != navigation?.current else { return }
        navigation?.open(node.id)
        hovered = nil
        Task { await refreshLevel() }
    }

    /// Awaitable navigation for tests and scripted flows.
    func openAndWait(_ node: MapNode) async {
        guard canOpen(node), node.id != navigation?.current else { return }
        navigation?.open(node.id)
        await refreshLevel()
    }

    func goBackAndWait() async { navigation?.goBack(); await refreshLevel() }
    func goForwardAndWait() async { navigation?.goForward(); await refreshLevel() }

    /// The row the pointer last rested on (bubble or list row). It stays until another row is pointed at or the level
    /// changes, so the inspector and its buttons never jump while the pointer travels to them (DESIGN.md §4.5).
    public func hover(_ id: FileTree.NodeID?, from origin: HoverOrigin = .list) {
        if hovered != id { hovered = id }
        if hoverOrigin != origin { hoverOrigin = origin }
    }

    /// The "작은 항목 N개" bubble is pointed at (it has no row of its own).
    public func hoverSmallItems() { hover(Self.smallBucketID, from: .map) }

    /// A click on a bubble or a list row (DESIGN.md §10.8). `clickCount` 1 is a single click, 2 or more the later
    /// clicks of a double click, 0 the keyboard or VoiceOver pressing the control. A folder is inspected by a click and
    /// opened by a double click, so the clicks of a double click never toggle it on the way in; anything else toggles
    /// on a click (a double click adds nothing). Keyboard and VoiceOver toggle folders and files alike; they open a
    /// folder with Return or the "들어가기" action. A folder that can be opened but not selected (protected, or inside a
    /// selected folder) opens on their press instead: the press always does something the hint names.
    public func activate(_ node: MapNode, clickCount: Int, from origin: HoverOrigin = .list) {
        hover(node.id, from: origin)
        if clickCount >= 2 {
            if canOpen(node) { open(node) }
            return
        }
        if clickCount == 1, canOpen(node) { return }
        switch pressAction(node) {
        case .toggle: toggle(node)
        case .open: open(node)   // clickCount 0 only: a click on an openable folder returned above
        case .none: break
        }
    }

    /// What a keyboard or VoiceOver press does to `node` (the hint says it): toggle, open, or nothing.
    public enum PressAction: Equatable, Sendable { case toggle, open, none }

    public func pressAction(_ node: MapNode) -> PressAction {
        if canSelect(node) || isSelected(node) { return .toggle }
        return canOpen(node) ? .open : .none
    }

    public var isSmallHovered: Bool { hovered == Self.smallBucketID }

    public var hoveredNode: MapNode? { hovered.flatMap { id in currentRows.first { $0.id == id } } }

    /// What the inspector strip describes: the hovered row, else the last selected row of this level, else the folder.
    public var inspectedNode: MapNode? {
        if let hoveredNode { return hoveredNode }
        if let picked = currentRows.last(where: { selected.contains($0.id) }) { return picked }
        return currentFolder
    }

    public func path(of node: MapNode) -> String? { rowPaths[node.id] }

    /// What a row is called on screen: Finder's name of a folder macOS localizes, else `SpaceMapText.name`.
    public func displayName(_ node: MapNode) -> String {
        displayNames[node.id] ?? SpaceMapText.name(node, rootTitle: mapTitle)
    }

    /// A finished run's item as the map named it (its file name when the map never showed it).
    public func runName(path: String) -> String {
        runNames[Self.normalized(path)] ?? (path as NSString).lastPathComponent
    }

    /// The node is the scanned volume itself (not a folder scan): its size includes the purgeable space.
    public func isVolumeRoot(_ node: MapNode) -> Bool {
        chosenFolder == nil && node.id == rootNode?.id
    }

    /// "정리 가능 12.9 GB 포함" for the volume root's size (`SpaceMapText.purgeableNote`), nil elsewhere.
    public func rootSizeNote(_ node: MapNode) -> String? {
        guard isVolumeRoot(node), let usage else { return nil }
        return SpaceMapText.purgeableNote(usage.purgeable)
    }

    /// What a whole-volume scan measures toward (used + purgeable, as `scanFraction` and the volume root count), nil
    /// for a folder scan or a volume whose usage could not be read.
    public var scanTotalBytes: ByteCount? {
        guard chosenFolder == nil, let usage, usage.used > 0 else { return nil }
        return usage.used + usage.purgeable
    }

    public func url(of node: MapNode) async -> URL? { await session?.url(of: node.id) }
    public func info(of node: MapNode) async -> ItemInfo? { await session?.info(of: node.id) }

    /// "Finder에서 보기".
    public func revealInFinder(_ node: MapNode) async {
        guard node.synthetic == nil, node.id != FileTree.none, let url = await url(of: node) else { return }
        await services.workspace.revealInFinder([url])
    }

    /// "정보": the in-app info popover (no Finder Get Info Apple Event).
    public func showInfo(_ node: MapNode) async {
        guard node.synthetic == nil, node.id != FileTree.none else { return }
        let loaded = await info(of: node)
        // The info and the node it describes land together (no await between them).
        info = loaded
        infoNode = loaded == nil ? nil : node
    }

    public func dismissInfo() { info = nil; infoNode = nil }

    // MARK: Selection

    public func isSelected(_ node: MapNode) -> Bool { selected.contains(node.id) }

    /// Inside a folder that is already selected: shown as covered, never selectable on its own.
    public func isCoveredBySelection(_ node: MapNode) -> Bool {
        breadcrumbs.contains { selected.contains($0.id) }
    }

    public func canSelect(_ node: MapNode) -> Bool { node.isSelectable && !isCoveredBySelection(node) }

    public func setSelected(_ node: MapNode, _ on: Bool) {
        if on {
            guard canSelect(node), !selected.contains(node.id) else { return }
            // Selecting a folder drops anything selected inside it (it is part of the folder now).
            for (id, ancestors) in selectionAncestors where ancestors.contains(node.id) { deselect(id) }
            selected.insert(node.id)
            selectedNodes[node.id] = node
            selectionAncestors[node.id] = breadcrumbs.map(\.id)
            selectedBytesTotal += node.bytes
        } else {
            deselect(node.id)
        }
    }

    private func deselect(_ id: FileTree.NodeID) {
        guard selected.remove(id) != nil else { return }
        selectedBytesTotal -= selectedNodes[id]?.bytes ?? 0
        selectedNodes[id] = nil
        selectionAncestors[id] = nil
    }

    public func toggle(_ node: MapNode) { setSelected(node, !isSelected(node)) }

    /// ⌘A ("모두 선택" in the list header): every row of this level that select-all may take (local, selectable).
    public func selectAllVisible(_ on: Bool) {
        for row in currentRows where row.isInSelectAll { setSelected(row, on) }
    }

    /// Some row of this level would still be added by `selectAllVisible(true)`.
    public var canSelectAllVisible: Bool {
        currentRows.contains { $0.isInSelectAll && canSelect($0) && !isSelected($0) }
    }

    public func clearSelection() {
        selected = []
        selectedNodes = [:]
        selectionAncestors = [:]
        selectedBytesTotal = 0
    }

    /// Selected items are all folders (packages count as items).
    public var selectionIsFolders: Bool {
        !selectedNodes.isEmpty && selectedNodes.values.allSatisfy { $0.kind.contains(.directory) && !$0.kind.contains(.package) }
    }

    /// Rows of this level that cannot be selected for a reason worth a badge (synthetic buckets do not count).
    public var protectedRows: [MapNode] { currentRows.filter(Self.isProtectedRow) }

    static func isProtectedRow(_ node: MapNode) -> Bool {
        !node.isSelectable && node.synthetic == nil && !node.kind.contains(.aggregate) && node.id != FileTree.none
    }

    // MARK: Bubbles

    /// The level as bubbles in a `width` × `height` field (points): area ∝ bytes, children whose radius would be under
    /// `minRadius` folded into one "작은 항목 N개" bubble (DESIGN.md §10.8), so every drawn bubble carries a label.
    /// The aggregate row stays one bubble ("기타 N개"). A wide (or tall) field is filled, not left with a square in the
    /// middle (BubbleSpread). Cached per level, rows and size: going back to a level reuses its layout. The cache is
    /// keyed by the published `levelID` (the level `currentRows` belong to), not by `navigation.current`, which moves
    /// as soon as a folder opens: in the gap before the new rows land the field still asks for the old level, which
    /// is then a cache hit instead of a pack stored under the new level's id.
    public func bubbles(width: Double, height: Double, minRadius: Double = 30, gap: Double = 6) -> [MapBubble] {
        guard let level = levelID, width > 0, height > 0 else { return [] }
        let key = BubbleCacheKey(rows: rowsSignature, width: width, height: height, minRadius: minRadius, gap: gap)
        if let cached = bubbleCache[level], cached.key == key { return cached.bubbles }
        let computed = Self.layoutBubbles(rows: currentRows, width: width, height: height, minRadius: minRadius, gap: gap,
                                          packer: services.bubbles)
        bubbleCache[level] = (key, computed)
        return computed
    }

    /// The square form (tests, square fields).
    public func bubbles(side: Double, minRadius: Double = 30, gap: Double = 6) -> [MapBubble] {
        bubbles(width: side, height: side, minRadius: minRadius, gap: gap)
    }

    /// The level's last computed bubbles (whatever size the view asked for), without computing anything.
    public func cachedBubbles() -> [MapBubble] {
        guard let level = levelID else { return [] }
        return bubbleCache[level]?.bubbles ?? []
    }

    static let smallBucketID: FileTree.NodeID = FileTree.none - 1

    /// The square packing of the short side, spread over the whole field (radii grow by one common factor, so areas
    /// stay ∝ bytes and every bubble stays at least `minRadius`).
    static func layoutBubbles(rows: [MapNode], width: Double, height: Double, minRadius: Double, gap: Double,
                              packer: any BubbleLayoutComputing) -> [MapBubble] {
        let square = layoutBubbles(rows: rows, side: min(width, height), minRadius: minRadius, gap: gap, packer: packer)
        guard abs(width - height) >= 1 else { return square }
        let spread = BubbleSpread.fit(square.map { BubbleSpread.Circle(x: $0.x, y: $0.y, r: $0.r) },
                                      width: width, height: height, gap: gap)
        return zip(square, spread).map { bubble, circle in
            var b = bubble
            b.x = circle.x
            b.y = circle.y
            b.r = circle.r
            return b
        }
    }

    static func layoutBubbles(rows: [MapNode], side: Double, minRadius: Double, gap: Double,
                              packer: any BubbleLayoutComputing) -> [MapBubble] {
        let byID = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var shown = rows.filter { $0.bytes > 0 }
        var small: [MapNode] = []
        var layout = BubbleLayout(bubbles: [], enclosing: BubbleCircle(x: side / 2, y: side / 2, r: side / 2))
        // Fold until every node bubble is big enough to carry a label (a few passes at most: folding only grows
        // the bubbles that stay).
        for _ in 0..<8 {
            var inputs = shown.map { BubbleInput(id: $0.id, bytes: $0.bytes) }
            let smallBytes = small.reduce(ByteCount(0)) { $0 + $1.bytes }
            if smallBytes > 0 { inputs.append(BubbleInput(id: smallBucketID, bytes: smallBytes)) }
            let options = BubbleLayoutOptions(side: side, maxBubbles: inputs.count + 1, minFraction: 0, padding: gap,
                                              nestDepth: 0, labelMinRadius: minRadius)
            layout = packer.layout(inputs, options: options)
            let tooSmall: Set<FileTree.NodeID> = Set(layout.bubbles.compactMap { b in
                guard case .node(let id) = b.kind, id != smallBucketID, b.circle.r < minRadius else { return nil }
                return id
            })
            if tooSmall.isEmpty { break }
            small += shown.filter { tooSmall.contains($0.id) }
            shown.removeAll { tooSmall.contains($0.id) }
        }
        return layout.bubbles.compactMap { b -> MapBubble? in
            let circle = b.circle
            switch b.kind {
            case .node(let id) where id == smallBucketID:
                // An unlabelled bubble is never drawn: when even the bucket is too small, the list carries it alone.
                guard circle.r >= minRadius else { return nil }
                return MapBubble(id: "small", content: .small(count: small.count, ids: small.map(\.id)),
                                 bytes: b.bytes, x: circle.x, y: circle.y, r: circle.r)
            case .node(let id):
                guard let node = byID[id] else { return nil }
                return MapBubble(id: "node-\(id)", content: .node(node), bytes: b.bytes, x: circle.x, y: circle.y, r: circle.r)
            case .other(let count, let bytes):
                guard circle.r >= minRadius else { return nil }
                return MapBubble(id: "other", content: .small(count: count, ids: []), bytes: bytes,
                                 x: circle.x, y: circle.y, r: circle.r)
            }
        }
    }

    // MARK: Removal

    /// Candidates for the review sheet, with the refusals the sheet lists as "cannot remove".
    public func reviewCandidates() async -> (admitted: [Candidate], refused: [RefusedItem]) {
        await reviewCandidates(for: Array(selected))
    }

    /// Same, for any rows (a protected row comes back refused with its reason).
    public func reviewCandidates(for ids: [FileTree.NodeID]) async -> (admitted: [Candidate], refused: [RefusedItem]) {
        guard let session else { return ([], []) }
        let r = await session.candidates(for: ids)
        refused = r.refused
        return r
    }

    public func plan(for candidates: [Candidate]) async -> DisposalPlan {
        await services.disposal.plan(candidates, module: .spaceMap, settings: DisposalSettings(alwaysTrash: true))
    }

    /// Builds the confirmation sheet: candidates → plan (a dry run), with every refusal named in Korean. A second press
    /// while it runs is ignored. The map and the list stay live meanwhile: a selection changed while the dry run works
    /// (a bubble, a checkbox, ⌘A, 모두 해제) is planned again, so the sheet lists exactly what is selected when it
    /// opens, and a selection emptied meanwhile opens no sheet. A dry run overtaken by a new scan, 다른 위치, a removal
    /// or leaving the module (`abandonReview`) publishes nothing (ClutterStore.requestPlan's rule).
    public func prepareReview() async {
        guard phase == .map, review == nil, acceptedReview == nil, !selected.isEmpty, !isPreparingReview else {
            return
        }
        reviewToken &+= 1
        let token = reviewToken
        let generation = sessionGeneration
        isPreparingReview = true
        var asked = selected
        var built = await buildReview(for: asked)
        while token == reviewToken, selected != asked, !selected.isEmpty {
            asked = selected
            built = await buildReview(for: asked)
        }
        // Overtaken: the newer state owns the flag (a later dry run may be running under it).
        guard token == reviewToken else { return }
        isPreparingReview = false
        guard phase == .map, generation == sessionGeneration, !selected.isEmpty else { return }
        review = built
    }

    /// Drops the dry run in flight, if any, and a sheet not yet confirmed: the map it was built from is gone (a new
    /// scan, 다른 위치) or the module was left. Nothing moves without a confirm, so nothing is lost.
    public func abandonReview() {
        reviewToken &+= 1
        isPreparingReview = false
        review = nil
    }

    /// One dry run for `selection`: candidates → plan, with every refusal named.
    private func buildReview(for selection: Set<FileTree.NodeID>) async -> SpaceMapReview {
        let ids = selection.sorted { (selectedNodes[$0]?.bytes ?? 0) > (selectedNodes[$1]?.bytes ?? 0) }
        let names = Dictionary(uniqueKeysWithValues: ids.compactMap { id in
            selectedNodes[id].map { (id, displayName($0)) }
        })
        var pathToNode: [String: FileTree.NodeID] = [:]
        for id in ids { if let url = await session?.url(of: id) { pathToNode[Self.normalized(url.path(percentEncoded: false))] = id } }
        let candidates = await reviewCandidates(for: ids)
        let plan = await plan(for: candidates.admitted)
        func name(for path: String) -> String {
            pathToNode[Self.normalized(path)].flatMap { names[$0] } ?? (path as NSString).lastPathComponent
        }
        let admitted = plan.items.map { item in
            SpaceMapReview.Admitted(id: item.id, name: name(for: item.candidate.path), path: item.candidate.path,
                                    bytes: item.candidate.allocatedBytes,
                                    permanent: item.method == .removePermanently)
        }
        var refusedRows = (candidates.refused + plan.refused).map { r in
            SpaceMapReview.Refused(id: r.candidateID, name: name(for: r.path), path: r.path,
                                   reason: SpaceMapText.refusal(r.refusal))
        }
        refusedRows += plan.needsAdmin.map { c in
            SpaceMapReview.Refused(id: c.id, name: name(for: c.path), path: c.path, reason: L("관리자 권한이 필요해 여기서는 옮기지 않아요", "Admin access required. Not moved here."))
        }
        var seen = Set<String>()
        refusedRows = refusedRows.filter { seen.insert($0.id).inserted }
        return SpaceMapReview(plan: plan, admitted: admitted, refused: refusedRows, pathToNode: pathToNode)
    }

    public func cancelReview() { review = nil }

    /// The sheet's confirm: runs exactly the plan the sheet showed (`acceptReview`, then `startAcceptedReview`).
    public func confirmReview() {
        acceptReview()
        startAcceptedReview()
    }

    /// The confirm button: the sheet closes and keeps its plan. The screen stays the map (the bar and the toolbar with
    /// it) until the sheet is gone; the bar's primary ignores presses meanwhile (`prepareReview`).
    public func acceptReview() {
        guard let review else { return }
        self.review = nil
        acceptedReview = review
    }

    /// Runs the accepted plan, from the sheet's onDismiss (or when the module is left first): the removing screen,
    /// its bar and the emptied toolbar arrive together.
    public func startAcceptedReview() {
        guard let review = acceptedReview else { return }
        acceptedReview = nil
        skippedAtReview = review.refused
        guard phase == .map, !review.plan.items.isEmpty else { return }
        let named = review.admitted.map { ($0.path, $0.name) } + review.refused.map { ($0.path, $0.name) }
        runNames = Dictionary(named.map { (Self.normalized($0.0), $0.1) }, uniquingKeysWith: { a, _ in a })
        remove(review.plan, pathToNode: review.pathToNode)
    }

    public func remove(_ plan: DisposalPlan) {
        runNames = [:]
        remove(plan, pathToNode: [:])
    }

    private func remove(_ plan: DisposalPlan, pathToNode: [String: FileTree.NodeID]) {
        task?.cancel()
        abandonReview()
        phase = .removing
        itemResults = []
        report = nil
        movedBytes = Dictionary(plan.items.map { ($0.id, $0.candidate.allocatedBytes) }, uniquingKeysWith: { a, _ in a })
        removingProgress = DisposalProgress(completed: 0, total: plan.items.count, freedBytes: 0, trashedBytes: 0)
        let fallbackIDs = Array(selected)
        task = Task { [weak self] in
            guard let self else { return }
            for await event in services.disposal.execute(plan) {
                switch event {
                case .started: break
                case .progress(let p): removingProgress = p
                case .item(let r): itemResults.append(r)
                case .finished(let r):
                    report = r
                    // Only what actually left is subtracted from the map; failed rows keep their size.
                    let gonePaths = r.results.filter { $0.outcome == .removed || $0.outcome == .trashed }.map { Self.normalized($0.path) }
                    let goneIDs = pathToNode.isEmpty ? fallbackIDs : gonePaths.compactMap { pathToNode[$0] }
                    await session?.markRemoved(goneIDs)
                    clearSelection()
                    if let target = chosenTarget { usage = try? await services.volumes.usage(for: target.url) }
                    await refreshLevel()
                    rootNode = await session?.rootNode()
                    phase = .done
                }
            }
            if phase == .removing { phase = .done }
        }
    }

    public func backToMap() { phase = session == nil ? .idle : .map }

    /// Rows of the finished run that did not leave (failed, skipped or partial).
    public var failedResults: [DisposalItemResult] {
        (report?.results ?? itemResults).filter { $0.outcome == .failed || $0.outcome == .skipped || $0.outcome == .partial }
    }

    public var movedResults: [DisposalItemResult] {
        (report?.results ?? itemResults).filter { $0.outcome == .trashed || $0.outcome == .removed }
    }

    static func normalized(_ path: String) -> String {
        var p = (path as NSString).standardizingPath
        while p.count > 1 && p.hasSuffix("/") { p.removeLast() }
        return p
    }
}

struct BubbleCacheKey: Equatable {
    var rows: Int
    var width: Double
    var height: Double
    var minRadius: Double
    var gap: Double
}

/// Which way the map moved between two levels (DESIGN.md §7: the new level zooms in from the opened folder's bubble,
/// or settles back around the folder that was left).
public enum LevelDirection: Equatable, Sendable { case into, outOf, jump }

public struct LevelMotion: Equatable, Sendable {
    public var direction: LevelDirection
    /// The folder the zoom pivots on: `into`, the child of the previous level that leads to the new one (a bubble of
    /// the previous level); `outOf`, the child of the new level that held the previous one (a bubble of the new level).
    public var pivot: FileTree.NodeID?
    /// The level shown before the change.
    public var previous: FileTree.NodeID?

    public static let jump = LevelMotion(direction: .jump, pivot: nil, previous: nil)
}

/// Where the inspector's target was pointed at.
public enum HoverOrigin: Equatable, Sendable { case map, list }

/// One drawn bubble in layout space (points of the field the caller asked for).
public struct MapBubble: Identifiable, Hashable, Sendable {
    public enum Content: Hashable, Sendable {
        /// A row of the level (the aggregate row included: it reads "기타 N개").
        case node(MapNode)
        /// Rows too small for a labelled bubble: "작은 항목 N개".
        case small(count: Int, ids: [FileTree.NodeID])
    }

    public var id: String
    public var content: Content
    public var bytes: ByteCount
    public var x: Double
    public var y: Double
    public var r: Double

    public var node: MapNode? { if case .node(let n) = content { n } else { nil } }
}

/// What the confirmation sheet lists.
public struct SpaceMapReview: Identifiable, Sendable {
    public struct Admitted: Identifiable, Hashable, Sendable {
        public var id: LocationKey
        public var name: String
        public var path: String
        public var bytes: ByteCount
        public var permanent: Bool
    }

    public struct Refused: Identifiable, Hashable, Sendable {
        public var id: LocationKey
        public var name: String
        public var path: String
        public var reason: String
    }

    public var id: UUID { plan.runID }
    public var plan: DisposalPlan
    public var admitted: [Admitted]
    public var refused: [Refused]
    var pathToNode: [String: FileTree.NodeID]

    public var bytes: ByteCount { plan.estimatedBytes }
    public var hasPermanent: Bool { admitted.contains(where: \.permanent) }
}
