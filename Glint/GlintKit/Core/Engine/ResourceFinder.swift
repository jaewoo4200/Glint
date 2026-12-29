// GlintCore engine · ResourceFinder: the live ResourceFinding over SafetyPolicy, LibraryIndexer and the classifier.
// Sizes come last and lazily (TreeSizer through descriptors, four at a time); consent-gated entries are listed by
// name and never opened without Full Disk Access.
import Darwin
import Foundation
import Synchronization

/// The last index for a short while: the overview scan and the screen both ask for one within seconds.
final class LibraryIndexCache: Sendable {
    let state = Mutex<(builtAt: Date, index: LibraryIndex, fullDiskAccess: FullDiskAccessStatus)?>(nil)
    static let lifetime: TimeInterval = 30
}

public struct ResourceFinder: ResourceFinding {
    public let policy: SafetyPolicy
    private let environment: EngineEnvironment
    private let indexer: LibraryIndexer
    private let cache = LibraryIndexCache()
    private let fullDiskAccess: @Sendable () async -> FullDiskAccessStatus
    private let appExists: @Sendable (BundleID) async -> Bool
    private let lastSeen: @Sendable () async -> [BundleID: Date]
    private let now: @Sendable () -> Date
    private let width: Int

    /// - Parameters:
    ///   - appExists: LaunchServices / Spotlight knows an app with this bundle id (Platform: AppLookupService).
    ///   - lastSeen: AppCatalogCache.lastSeen (an id seen within 30 days is never an orphan).
    public init(policy: SafetyPolicy, environment: EngineEnvironment, indexer: LibraryIndexer,
                fullDiskAccess: @escaping @Sendable () async -> FullDiskAccessStatus = { .unknown },
                appExists: @escaping @Sendable (BundleID) async -> Bool = { _ in false },
                lastSeen: @escaping @Sendable () async -> [BundleID: Date] = { [:] },
                now: @escaping @Sendable () -> Date = { Date() }, width: Int = 4) {
        self.policy = policy
        self.environment = environment
        self.indexer = indexer
        self.fullDiskAccess = fullDiskAccess
        self.appExists = appExists
        self.lastSeen = lastSeen
        self.now = now
        self.width = width
    }

    // The three entry points below are `@concurrent`: a store on the main actor awaits them, and without the
    // attribute (NonisolatedNonsendingByDefault) their listing, lstat and Spotlight work would run on the main thread.

    @concurrent
    public func buildIndex() async throws(GlintError) -> LibraryIndex {
        let access = await fullDiskAccess()
        let at = now()
        if let cached = cache.state.withLock({ $0 }), cached.fullDiskAccess == access,
           at.timeIntervalSince(cached.builtAt) < LibraryIndexCache.lifetime {
            return cached.index
        }
        let index = await indexer.build(fullDiskAccess: access, now: at)
        if !Task.isCancelled { cache.state.withLock { $0 = (at, index, access) } }
        return index
    }

    @concurrent
    public func resources(for app: InstalledApp, in index: LibraryIndex, catalog: [InstalledApp],
                          ignore: IgnoreMatcher) async -> [AppResource] {
        classifier(index: index, catalog: catalog, ignore: ignore)
            .resources(for: app, entries: index.entries, launchdJobs: index.launchdJobs, receipts: index.receipts)
    }

    @concurrent
    public func leftovers(in index: LibraryIndex, catalog: [InstalledApp], ignore: IgnoreMatcher) async -> [LeftoverGroup] {
        await LeftoverFinder.find(index: index, classifier: classifier(index: index, catalog: catalog, ignore: ignore),
                                  ignore: ignore, lastSeen: await lastSeen(), now: now(), appExists: appExists,
                                  containerOwnerID: Self.containerOwnerID)
    }

    public func sizes(of resources: [AppResource]) -> AsyncStream<ResourceSizeUpdate> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .utility) {
                await withTaskGroup(of: ResourceSizeUpdate?.self) { group in
                    var next = 0
                    let work = resources.filter { !$0.tccProtected }
                    func enqueue() {
                        guard next < work.count else { return }
                        let resource = work[next]
                        next += 1
                        group.addTask {
                            if Task.isCancelled { return nil }
                            return Self.size(of: resource).map { ResourceSizeUpdate(resourceID: resource.id, bytes: $0) }
                        }
                    }
                    for _ in 0..<min(self.width, work.count) { enqueue() }
                    for await update in group {
                        if let update { continuation.yield(update) }
                        enqueue()
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Pieces

    func classifier(index: LibraryIndex, catalog: [InstalledApp], ignore: IgnoreMatcher) -> ResourceClassifier {
        ResourceClassifier(catalog: catalog, access: index.access, ignore: ignore, guardian: guardian())
    }

    /// The deny list and the descendant check of the live policy, the live child listing and lstat.
    func guardian() -> ResourceGuard {
        let policy = policy
        return ResourceGuard(uid: getuid(), refusal: { path, _ in
            if let match = policy.denyMatch(forPath: path, diskMap: false) {
                switch match.reason {
                case .cloudSynced: return .cloudSynced
                case .ownData: return .ownData
                case .userContainerRoot: return .protectedUserData(path)
                default: return .denylisted(path)
                }
            }
            if let beneath = policy.protectedDescendant(ofPath: path, diskMap: true) { return .containsProtected(beneath) }
            return nil
        }, children: { entry in
            guard case .success(let listed) = LibraryIndexer.list(entry.url.path(percentEncoded: false), location: entry.location) else {
                return []
            }
            return listed
        }, fileModified: { path in
            var st = stat()
            guard lstat(path, &st) == 0, st.st_mode & S_IFMT == S_IFREG else { return nil }
            return Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec))
        })
    }

    /// Allocated bytes of one resource through descriptors; nil when it cannot be opened.
    static func size(of resource: AppResource) -> ByteCount? {
        if let bytes = resource.bytes, resource.kind == .bundle { return bytes }
        let path = ResourceClassifier.path(of: resource.url)
        let parent = (path as NSString).deletingLastPathComponent
        let leaf = (path as NSString).lastPathComponent
        guard case .opened(let dir, _) = Posix.openComponents(parent) else { return nil }
        switch TreeSizer.size(child: leaf, of: dir, isCancelled: { Task.isCancelled }) {
        case .success(let size): return size.allocatedBytes
        case .failure: return nil
        }
    }

    /// The bundle id a sandbox container was created for (containermanagerd's metadata), nil without access.
    static func containerOwnerID(_ entry: IndexEntry) -> BundleID? {
        let url = entry.url.appending(path: ".com.apple.containermanagerd.metadata.plist")
        guard let data = try? Data(contentsOf: url),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return (plist["MCMMetadataIdentifier"] as? String)?.lowercased()
    }
}
