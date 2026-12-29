// GlintFakes · FakeWorld: the one in-memory machine every fake of a `Services.fake(...)` set shares.
//
// Public API:
//   FakeWorld(sample:failures:)       a Mutex-protected world built from a SampleData value
//   failures / setFailures(_:)        failure switches (FakeFailures), changeable at any time
//   now / advance(by:)                the controllable clock (starts at sample.reference; moves only when a fake
//                                     reports work or a test advances it)
//   item(at:) / children(of:) / size(of:)   the fake file tree as it is now
//   deletionRecords, ignoreRules, runningApps, registeredVolumes, calls, activeStreamCount   observation for tests
//                                     and debug panels
//   insert(_:) / simulateReplace(at:) / launch(_:) / quit(bundleID:) / simulateVolumeChange(_:)   outside events
//
// Nothing here touches a file, a process or the network. "Destructive" fake calls change this tree: a removed item
// is gone from every later scan, a trashed item moves into the volume's Trash (same inode) where the trash category
// finds it, and every disposal leaves the intent/result DeletionRecords the live engine writes.
import Foundation
import GlintCore
import Synchronization

/// The sample file system: items by path plus a sorted child index.
struct FakeFileSystem: Sendable {
    private(set) var items: [String: SampleItem] = [:]
    private var kids: [String: [String]] = [:]
    private var nextInode: UInt64 = 100_000
    let home: String
    let uid: UInt32
    let reference: Date

    init(items: [SampleItem], home: String, uid: UInt32, reference: Date) {
        self.home = home
        self.uid = uid
        self.reference = reference
        self.items["/"] = SampleItem(path: "/", kind: .directory, modified: reference.addingTimeInterval(-30 * 86_400),
                                     ownerUID: 0, inode: 2)
        for item in items { insert(item) }
    }

    struct Totals: Sendable, Hashable {
        var bytes: ByteCount = 0
        var files = 0
        var newest: Date?
    }

    func item(_ path: String) -> SampleItem? { items[path] }

    func childPaths(_ path: String) -> [String] { kids[path] ?? [] }

    func children(_ path: String) -> [SampleItem] { childPaths(path).compactMap { items[$0] } }

    /// The item and everything beneath it.
    func totals(_ path: String) -> Totals? {
        guard let item = items[path] else { return nil }
        var t = Totals(bytes: item.kind == .symlink ? 0 : item.bytes,
                       files: item.kind == .file || item.kind == .symlink ? 1 : item.files, newest: item.modified)
        for child in childPaths(path) {
            guard let c = totals(child) else { continue }
            t.bytes += c.bytes
            t.files += c.files
            if let n = c.newest, n > (t.newest ?? .distantPast) { t.newest = n }
        }
        return t
    }

    /// Preorder: the item first, then its subtree.
    func subtree(_ path: String) -> [SampleItem] {
        guard let item = items[path] else { return [] }
        return [item] + childPaths(path).flatMap { subtree($0) }
    }

    /// Adds or updates an item. Missing parents become plain directories; an existing path keeps its inode and
    /// children (an item declared after its children only fills in its own attributes).
    mutating func insert(_ item: SampleItem) {
        var item = item
        item.path = FakePath.normalized(item.path)
        guard item.path != "/" else { return }
        let parent = FakePath.parent(item.path) ?? "/"
        if items[parent] == nil {
            let owner: UInt32 = parent.hasPrefix(home + "/") || parent == home || parent.hasPrefix("/Volumes/") ? uid : 0
            insert(SampleItem(path: parent, kind: .directory, modified: reference.addingTimeInterval(-30 * 86_400),
                              ownerUID: owner, cloud: .local))
        }
        if let existing = items[item.path] {
            item.inode = existing.inode
        } else {
            if item.inode == 0 {
                item.inode = nextInode
                nextInode += 1
            }
            var siblings = kids[parent] ?? []
            let index = siblings.firstIndex { $0 > item.path } ?? siblings.endIndex
            siblings.insert(item.path, at: index)
            kids[parent] = siblings
        }
        items[item.path] = item
    }

    /// Removes the item and its subtree; returns what was removed (preorder).
    @discardableResult
    mutating func removeSubtree(_ path: String) -> [SampleItem] {
        let removed = subtree(path)
        guard !removed.isEmpty, path != "/" else { return [] }
        for item in removed {
            items[item.path] = nil
            kids[item.path] = nil
        }
        if let parent = FakePath.parent(path) { kids[parent]?.removeAll { $0 == path } }
        return removed
    }

    /// Moves a subtree to `destination` (inodes kept, as a same-volume rename does).
    mutating func move(_ path: String, to destination: String) {
        let moved = removeSubtree(path)
        for var item in moved {
            item.path = destination + item.path.dropFirst(path.count)
            insert(item)
        }
    }

    /// A different object at the same path: new inode, new birth and modification time.
    mutating func replace(_ path: String, at date: Date) {
        guard var item = items[path] else { return }
        item.inode = nextInode
        nextInode += 1
        item.created = date
        item.modified = date
        items[path] = item
    }

    /// Takes up to `bytes` away from an item's own content (a walker that stopped halfway). Returns what went.
    mutating func shrink(_ path: String, by bytes: ByteCount) -> ByteCount {
        guard var item = items[path] else { return 0 }
        let taken = min(max(bytes, 0), item.bytes)
        item.bytes -= taken
        item.files = max(0, item.files / 2)
        items[path] = item
        return taken
    }
}

public final class FakeWorld: Sendable {
    /// Side effects without state of their own, recorded in order.
    public enum Call: Sendable, Hashable {
        case openFullDiskAccessSettings, openLoginItemsSettings, openNotificationSettings, relaunch, chooseFolder
        case revealInFinder([URL])
        case quickLook([URL])
        case toolRun(ToolCommand)
        case helper(HelperRequest)
    }

    struct State: Sendable {
        var fs: FakeFileSystem
        var failures: FakeFailures
        var now: Date
        var uuidCounter: UInt64 = 0
        var deletionRecords: [DeletionRecord] = []
        var ignoreRules: [IgnoreRule]
        var runningApps: [SampleRunningApp]
        var toolRows: [SampleToolRow]
        var launchdJobs: [SampleLaunchdJob]
        var chosenFolder: String?
        var unmounted: Set<String> = []
        var registeredVolumes: [ScanTarget] = []
        var calls: [Call] = []
        var activeProducers = 0
        var subscribers: [Int: AsyncStream<VolumeChange>.Continuation] = [:]
        var nextSubscriber = 0
        var disposalBusy = false
        var pendingDisposalRuns = 0
        var uninstalledAppIDs: Set<String> = []
        var appChanges: [[URL]] = []
        var disabledLaunchdLabels: Set<String>
        var removedClassicLoginItems: Set<UInt32> = []
        /// Where each item moved to a Trash came from: original path -> its place in the Trash.
        var trashMoves: [String: String] = [:]
        var vitals: SystemVitals
        var noticeAuthorization: UserNoticeAuthorization = .notDetermined
        var postedNotices: [UserNotice] = []
        var processes: [ProcessLoad]
        var helperStatus: HelperStatus = .notRegistered
        var purgeableOverride: [String: ByteCount] = [:]
        var connectedDevices: [ConnectedDevice] = ConnectedDevice.samples
    }

    /// The sample this world started from (catalog, volumes, user); the live state is read through the accessors.
    public let sample: SampleData
    private let state: Mutex<State>
    /// Tapped notices (the live centre's relay: a tap before any listener is held for the first one).
    let noticeRelay = NoticeActivationRelay()

    public init(sample: SampleData = .standard, failures: FakeFailures = []) {
        self.sample = sample
        state = Mutex(State(fs: FakeFileSystem(items: sample.items, home: sample.home, uid: sample.uid,
                                               reference: sample.reference),
                            failures: failures, now: sample.reference, ignoreRules: sample.ignoreRules,
                            runningApps: sample.runningApps, toolRows: sample.toolRows,
                            launchdJobs: sample.launchdJobs, chosenFolder: sample.chosenFolder,
                            disabledLaunchdLabels: sample.disabledLaunchdLabels,
                            vitals: SystemVitals.sample(now: sample.reference),
                            processes: ProcessLoad.sampleProcesses(uid: sample.uid, home: sample.home)))
    }

    // MARK: Notices (alerts)

    public var noticeAuthorization: UserNoticeAuthorization { state.withLock { $0.noticeAuthorization } }

    public func setNoticeAuthorization(_ authorization: UserNoticeAuthorization) {
        state.withLock { $0.noticeAuthorization = authorization }
    }

    /// Every notice FakeUserNotices delivered and has not withdrawn, one per kind, oldest first.
    public var postedNotices: [UserNotice] { state.withLock { $0.postedNotices } }

    func recordNotice(_ notice: UserNotice) {
        state.withLock { s in
            s.postedNotices.removeAll { $0.kind == notice.kind }
            s.postedNotices.append(notice)
        }
    }

    func withdrawNotice(_ kind: UserNoticeKind) {
        state.withLock { $0.postedNotices.removeAll { $0.kind == kind } }
    }

    func noticeActivations() -> AsyncStream<UserNoticeKind> {
        noticeRelay.subscribe()
    }

    /// FakeUserNotices.install() ran (the app's launch step).
    public var noticeResponderInstalled: Bool { noticeRelay.isInstalled }

    /// The user tapped the delivered notice of `kind`: every open `activations()` stream receives it; with none open
    /// (Glint launched by the tap) the latest tap is held for the first stream, once.
    public func simulateNoticeActivation(_ kind: UserNoticeKind) {
        noticeRelay.deliver(kind)
    }

    // MARK: Privileged helper (DECISIONS D8-1) and purgeable space (D8-3)

    public var helperStatus: HelperStatus { state.withLock { $0.helperStatus } }

    public func setHelperStatus(_ status: HelperStatus) {
        state.withLock { $0.helperStatus = status }
    }

    /// The user's switch in Login Items: `.requiresApproval` → `.enabled` (unless `.helperApprovalRefused`).
    public func approveHelper() {
        guard !has(.helperApprovalRefused) else { return }
        state.withLock { if $0.helperStatus == .requiresApproval { $0.helperStatus = .enabled } }
    }

    func setLaunchdLoaded(label: String, loaded: Bool) {
        state.withLock { s in
            if loaded { s.disabledLaunchdLabels.remove(label) } else { s.disabledLaunchdLabels.insert(label) }
        }
    }

    /// The start-up volume's purgeable bytes as the sample declares them, less what recovery already freed.
    func purgeableBytes(onVolumeAt path: String) -> ByteCount {
        let volume = volume(containing: path)
        return state.withLock { $0.purgeableOverride[volume.mount] } ?? volume.purgeable
    }

    func shrinkPurgeable(onVolumeAt path: String, by bytes: ByteCount) {
        let volume = volume(containing: path)
        state.withLock { s in
            let current = s.purgeableOverride[volume.mount] ?? volume.purgeable
            s.purgeableOverride[volume.mount] = max(0, current - bytes)
        }
    }

    // MARK: Processes (성능 › 무거운 프로세스)

    /// The rows FakeProcessMonitor reports (apps among them only while they are in `runningApps`).
    public var processes: [ProcessLoad] { state.withLock { $0.processes } }

    public func setProcesses(_ processes: [ProcessLoad]) {
        state.withLock { $0.processes = processes }
    }

    // MARK: Vitals (the menu bar window)

    /// Memory, CPU, battery and network as FakeSystemVitals reports them (sampledAt follows the world's clock).
    public var vitals: SystemVitals { state.withLock { $0.vitals } }

    public func setVitals(_ vitals: SystemVitals) {
        state.withLock { $0.vitals = vitals }
    }

    /// The paired Bluetooth devices FakeConnectedDevices reports (ConnectedDevice.samples at first).
    public var connectedDevices: [ConnectedDevice] { state.withLock { $0.connectedDevices } }

    public func setConnectedDevices(_ devices: [ConnectedDevice]) {
        state.withLock { $0.connectedDevices = devices }
    }

    // MARK: Switches and clock

    public var failures: FakeFailures { state.withLock { $0.failures } }

    /// Changes the switches. Turning `.volumeDisappears` on (off) sends `.unmounted` (`.mounted`) of the backup
    /// SSD to every open `VolumeProviding.changes()` stream.
    public func setFailures(_ failures: FakeFailures) {
        let (old, subscribers) = state.withLock { s in
            let old = s.failures
            s.failures = failures
            return (old, Array(s.subscribers.values))
        }
        guard old.contains(.volumeDisappears) != failures.contains(.volumeDisappears),
              let volume = disappearingVolume else { return }
        let change: VolumeChange = failures.contains(.volumeDisappears) ? .unmounted(volume.url) : .mounted(volume.url)
        for s in subscribers { s.yield(change) }
    }

    func has(_ failure: FakeFailures) -> Bool { failures.contains(failure) }

    public var now: Date { state.withLock { $0.now } }

    public func advance(by duration: Duration) {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        state.withLock { $0.now = $0.now.addingTimeInterval(seconds) }
    }

    /// Deterministic v4-shaped UUIDs: 00000000-0000-4000-8000-000000000001, ...002, ...
    func nextUUID() -> UUID {
        let n = state.withLock {
            $0.uuidCounter += 1
            return $0.uuidCounter
        }
        return UUID(uuidString: String(format: "00000000-0000-4000-8000-%012llX", n))!
    }

    // MARK: The file tree

    public func item(at path: String) -> SampleItem? {
        let p = FakePath.normalized(path)
        return state.withLock { $0.fs.item(p) }
    }

    public func children(of path: String) -> [SampleItem] {
        let p = FakePath.normalized(path)
        return state.withLock { $0.fs.children(p) }
    }

    /// The item and everything beneath it (crossing into mounted volumes below it, like `du` without -x).
    public func size(of path: String) -> (bytes: ByteCount, files: Int)? {
        let p = FakePath.normalized(path)
        return state.withLock { $0.fs.totals(p) }.map { ($0.bytes, $0.files) }
    }

    func totals(_ path: String) -> FakeFileSystem.Totals? { state.withLock { $0.fs.totals(path) } }

    /// A consistent copy of the tree for one scan.
    var fileSystem: FakeFileSystem { state.withLock { $0.fs } }

    /// Effective cloud state: the item's own, or `.synced` when an ancestor syncs with iCloud.
    func cloudState(of path: String) -> CloudState? {
        state.withLock { s in
            guard let item = s.fs.item(path) else { return nil }
            if item.cloud != .local { return item.cloud }
            var p = FakePath.parent(path)
            while let current = p {
                if s.fs.item(current)?.cloud == .synced { return .synced }
                p = FakePath.parent(current)
            }
            return .local
        }
    }

    public func insert(_ item: SampleItem) { state.withLock { $0.fs.insert(item) } }

    /// Someone replaced the item behind Glint's back: same path, new inode and dates. Disposal revalidation then
    /// refuses it with `.changed("inode")` and the map's `candidates(for:)` too.
    public func simulateReplace(at path: String) {
        let p = FakePath.normalized(path)
        state.withLock { s in
            let now = s.now
            s.fs.replace(p, at: now)
        }
    }

    @discardableResult
    func remove(_ path: String) -> ByteCount {
        state.withLock { s in
            let freed = s.fs.totals(path)?.bytes ?? 0
            s.fs.removeSubtree(path)
            return freed
        }
    }

    func shrink(_ path: String, by bytes: ByteCount) -> ByteCount { state.withLock { $0.fs.shrink(path, by: bytes) } }

    func move(_ path: String, to destination: String) { state.withLock { $0.fs.move(path, to: destination) } }

    /// The Trash folder of the volume holding `path`: ~/.Trash, or <mount>/.Trashes/<uid>.
    func trashFolder(for path: String) -> String {
        let volume = volume(containing: path)
        return volume.isStartup ? sample.home + "/.Trash" : volume.mount + "/.Trashes/\(sample.uid)"
    }

    /// Moves an item into its volume's Trash under its own name (" 1", " 2"... before the extension when taken)
    /// and returns where it went. An item already directly in that Trash stays where it is.
    func moveToTrash(_ path: String) -> String {
        let folder = trashFolder(for: path)
        return state.withLock { s in
            if FakePath.parent(path) == folder { return path }
            if s.fs.item(folder) == nil {
                s.fs.insert(SampleItem(path: folder, kind: .directory, modified: s.now, ownerUID: sample.uid))
            }
            let leaf = FakePath.name(path)
            let ext = (leaf as NSString).pathExtension
            let stem = ext.isEmpty ? leaf : (leaf as NSString).deletingPathExtension
            var target = folder + "/" + leaf
            var n = 1
            while s.fs.item(target) != nil {
                target = folder + "/" + stem + " \(n)" + (ext.isEmpty ? "" : "." + ext)
                n += 1
            }
            s.fs.move(path, to: target)
            s.trashMoves[EngineEnvironment.normalized(path)] = target
            return target
        }
    }

    // MARK: Volumes

    /// The volume whose mount point is the longest prefix of `path`.
    func volume(containing path: String) -> SampleVolume {
        sample.volumes.filter { FakePath.isWithin(path, $0.mount) }
            .max { FakePath.components($0.mount).count < FakePath.components($1.mount).count }
            ?? sample.volumes[0]
    }

    /// The volume `.volumeDisappears` takes away: the first external volume Disk Map may change.
    var disappearingVolume: SampleVolume? { sample.volumes.first { $0.hasEligibleTrash } }

    func isMounted(_ volume: SampleVolume) -> Bool {
        if volume.isStartup { return true }
        let (failures, unmounted) = state.withLock { ($0.failures, $0.unmounted) }
        if failures.contains(.volumeDisappears), volume.mount == disappearingVolume?.mount { return false }
        return !unmounted.contains(volume.mount)
    }

    /// The targets last handed to `RootResolving.updateVolumes`, as the live policy registers them. Until a store
    /// registers volumes, `.diskMapVolume(uuid)` roots do not resolve (like the live policy, which starts with none).
    public var registeredVolumes: [ScanTarget] { state.withLock { $0.registeredVolumes } }

    func registerVolumes(_ targets: [ScanTarget]) { state.withLock { $0.registeredVolumes = targets } }

    /// Whether `path` sits on a volume that is mounted right now.
    func isReachable(_ path: String) -> Bool { isMounted(volume(containing: path)) }

    /// Bytes of the items on `volume` (mount points of other volumes below it are not counted).
    func usedBytes(on volume: SampleVolume) -> ByteCount {
        state.withLock { s in
            var bytes = s.fs.totals(volume.mount)?.bytes ?? 0
            for other in sample.volumes where other.mount != volume.mount
                && FakePath.isStrictlyWithin(other.mount, volume.mount) {
                bytes -= s.fs.totals(other.mount)?.bytes ?? 0
            }
            return bytes
        }
    }

    func usage(of volume: SampleVolume) -> VolumeUsage {
        let purgeable = purgeableBytes(onVolumeAt: volume.mount)
        let recovered = volume.purgeable - purgeable
        let available = max(0, volume.capacity - usedBytes(on: volume) - volume.otherVolumes - volume.unscanned + recovered)
        return VolumeUsage(total: volume.capacity, available: available,
                           availableImportant: available + purgeable, availableOpportunistic: available)
    }

    /// Mount / unmount from outside (a drive plugged in or ejected). Unmounted sample volumes disappear from
    /// `scanTargets()` and become unreachable; every open `changes()` stream receives the event.
    public func simulateVolumeChange(_ change: VolumeChange) {
        let subscribers = state.withLock { s in
            switch change {
            case .mounted(let url): s.unmounted.remove(FakePath.normalized(url))
            case .unmounted(let url): s.unmounted.insert(FakePath.normalized(url))
            }
            return Array(s.subscribers.values)
        }
        for s in subscribers { s.yield(change) }
    }

    /// A monitor stream fed by `simulateVolumeChange` and `.volumeDisappears`; never finishes on its own.
    func volumeChanges() -> AsyncStream<VolumeChange> {
        let (stream, continuation) = AsyncStream.makeStream(of: VolumeChange.self, bufferingPolicy: .unbounded)
        let id = state.withLock { s in
            let id = s.nextSubscriber
            s.nextSubscriber += 1
            s.subscribers[id] = continuation
            return id
        }
        continuation.onTermination = { [weak self] _ in
            _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
        }
        return stream
    }

    // MARK: Records, rules, apps, tools

    public var deletionRecords: [DeletionRecord] { state.withLock { $0.deletionRecords } }

    func appendRecord(_ record: DeletionRecord) { state.withLock { $0.deletionRecords.append(record) } }

    public var ignoreRules: [IgnoreRule] { state.withLock { $0.ignoreRules } }

    func setIgnoreRules(_ rules: [IgnoreRule]) { state.withLock { $0.ignoreRules = rules } }

    /// The rules as a loaded matcher (what a scan or a disposal batch would use).
    var ignoreMatcher: IgnoreMatcher {
        state.withLock { IgnoreMatcher(rules: $0.ignoreRules, loadedAt: $0.now) }
    }

    public var runningApps: [SampleRunningApp] { state.withLock { $0.runningApps } }

    public func launch(_ app: SampleRunningApp) {
        state.withLock { s in
            if !s.runningApps.contains(app) { s.runningApps.append(app) }
        }
    }

    public func quit(bundleID: String) {
        state.withLock { $0.runningApps.removeAll { $0.bundleID.lowercased() == bundleID.lowercased() } }
    }

    var toolRows: [SampleToolRow] { state.withLock { $0.toolRows } }

    func removeToolRows(ids: Set<String>) { state.withLock { $0.toolRows.removeAll { ids.contains($0.device.id) } } }

    var launchdJobs: [SampleLaunchdJob] { state.withLock { $0.launchdJobs } }

    func setLaunchdJob(_ job: SampleLaunchdJob, loaded: Bool) {
        state.withLock { s in
            s.launchdJobs.removeAll { $0.label == job.label && $0.domain == job.domain }
            if loaded { s.launchdJobs.append(job) }
        }
    }

    var chosenFolder: String? { state.withLock { $0.chosenFolder } }

    /// launchd's disabled list (System Settings switched these off).
    public var disabledLaunchdLabels: Set<String> { state.withLock { $0.disabledLaunchdLabels } }

    /// Classic session login items still registered (sample list minus what a fake run unregistered).
    ///
    /// As LaunchServices does, an entry's URL is resolved anew every time the list is read: an entry whose target
    /// went to the Trash follows it there, and one whose target is gone for good has no URL any more. (A list that
    /// kept the old URL would hide exactly the bug the live uninstall had: matching the URL of before the move.)
    public var classicLoginItems: [ClassicLoginItem] {
        state.withLock { s in
            sample.classicLoginItems.filter { !s.removedClassicLoginItems.contains($0.itemID) }.map { entry in
                guard let url = entry.url, let path = ClassicLoginItemTarget.standardizedPath(url),
                      s.fs.item(path) == nil else { return entry }
                // The most specific recorded move wins (a helper trashed on its own before its app was).
                let moved = s.trashMoves.filter { path == $0.key || path.hasPrefix($0.key + "/") }.max { $0.key.count < $1.key.count }
                let now = moved.map { $0.value + path.dropFirst($0.key.count) }
                let resolved = now.flatMap { s.fs.item($0) == nil ? nil : URL(filePath: $0, directoryHint: .isDirectory) }
                return ClassicLoginItem(itemID: entry.itemID, name: entry.name, url: resolved)
            }
        }
    }

    func removeClassicLoginItem(_ id: UInt32) { state.withLock { _ = $0.removedClassicLoginItems.insert(id) } }

    // MARK: Observation

    public var calls: [Call] { state.withLock { $0.calls } }

    func record(_ call: Call) { state.withLock { $0.calls.append(call) } }

    /// Fake stream producers still running plus open monitor streams. 0 once every stream finished or was
    /// cancelled.
    public var activeStreamCount: Int { state.withLock { $0.activeProducers + $0.subscribers.count } }

    func producerStarted() { state.withLock { $0.activeProducers += 1 } }
    func producerEnded() { state.withLock { $0.activeProducers -= 1 } }

    // MARK: Applications

    /// Apps whose bundle an uninstall removed (dropped from the fake catalog from then on).
    public var uninstalledAppIDs: Set<String> { state.withLock { $0.uninstalledAppIDs } }

    func markUninstalled(_ appID: String) { state.withLock { _ = $0.uninstalledAppIDs.insert(appID) } }

    /// An app folder changed from outside (FSEvents in the live catalog): every later `AppCataloging.changes()`
    /// stream delivers the batch.
    public func simulateAppChange(_ urls: [URL]) { state.withLock { $0.appChanges.append(urls) } }

    var appChanges: [[URL]] { state.withLock { $0.appChanges } }

    /// True once nothing is left at `path` (removed, trashed away or never there).
    public func isRemoved(_ path: String) -> Bool { item(at: path) == nil }

    // MARK: Single flight for disposal

    func tryBeginDisposal() -> Bool {
        state.withLock { s in
            guard !s.disposalBusy else { return false }
            s.disposalBusy = true
            return true
        }
    }

    func endDisposal() { state.withLock { $0.disposalBusy = false } }

    /// Counted when `execute` makes its stream, before the producer runs, so `waitUntilIdle()` cannot slip
    /// through the gap before a run claims the slot.
    func disposalRequested() { state.withLock { $0.pendingDisposalRuns += 1 } }
    func disposalEnded() { state.withLock { $0.pendingDisposalRuns -= 1 } }
    var hasPendingDisposals: Bool { state.withLock { $0.pendingDisposalRuns > 0 || $0.disposalBusy } }
}
