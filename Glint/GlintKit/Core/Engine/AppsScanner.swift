// GlintCore engine · AppsScanner: the Applications overview (app count, unused apps, leftovers, installers), one
// producer so the Applications screens and the Checkup tile apply the same rules. Each emitted overview is fuller
// than the last; the final one has `isComplete`.
import Foundation

public struct AppsScanner: AppsScanning {
    private let catalog: any AppCataloging
    private let resources: any ResourceFinding
    private let installers: any InstallerFinding
    private let scopes: [InstallerScope]
    private let cache: (any DocumentStoring<AppCatalogCache>)?
    private let now: @Sendable () -> Date

    /// - Parameter cache: app-catalog-cache.json; after the catalog pass every listed id is marked seen now, which
    ///   is what keeps an app on an unplugged drive or a fresh reinstall from becoming "leftovers" for 30 days.
    public init(catalog: any AppCataloging, resources: any ResourceFinding, installers: any InstallerFinding,
                scopes: [InstallerScope] = InstallerScope.allCases, cache: (any DocumentStoring<AppCatalogCache>)? = nil,
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.catalog = catalog
        self.resources = resources
        self.installers = installers
        self.scopes = scopes
        self.cache = cache
        self.now = now
    }

    public func overview(ignore: IgnoreMatcher, unusedDays: Int,
                         fullDiskAccess: FullDiskAccessStatus) -> AsyncStream<AppsOverview> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await self.produce(ignore: ignore, unusedDays: unusedDays, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func produce(ignore: IgnoreMatcher, unusedDays: Int,
                         continuation: AsyncStream<AppsOverview>.Continuation) async {
        var apps: [InstalledApp] = []
        var overview = AppsOverview(appCount: 0, unusedAppIDs: [], leftovers: [], installers: [], isComplete: false,
                                    scannedAt: now())
        for await event in catalog.scan() {
            if Task.isCancelled { return }
            switch event {
            case .listed(let listed):
                apps = listed
                overview.appCount = listed.count
                overview.apps = listed
                continuation.yield(overview)
            case .updated(let app):
                if let i = apps.firstIndex(where: { $0.id == app.id }) { apps[i] = app }
            case .finished:
                break
            case .failed(let error):
                overview.catalogFailure = error
                overview.catalogComplete = true
                overview.isComplete = true
                continuation.yield(overview)
                return
            }
        }
        overview.apps = apps
        overview.catalogComplete = true
        continuation.yield(overview)
        let reference = now()
        await rememberSeen(apps, at: reference)
        overview.unusedAppIDs = apps.filter { app in
            !(app.bundleID.map(ignore.isIgnored(bundleID:)) ?? false) && app.isUnused(now: reference, thresholdDays: unusedDays)
        }.map(\.id)
        continuation.yield(overview)
        if Task.isCancelled { return }

        if let index = try? await resources.buildIndex() {
            var groups = await resources.leftovers(in: index, catalog: apps, ignore: ignore)
            overview.leftovers = groups
            continuation.yield(overview)
            var sizes: [LocationKey: ByteCount] = [:]
            for await update in resources.sizes(of: groups.flatMap(\.resources)) {
                sizes[update.resourceID] = update.bytes
            }
            groups = groups.map { LeftoverFinder.withSizes($0, sizes: sizes) }
            overview.leftovers = groups
            continuation.yield(overview)
        }
        if Task.isCancelled { return }

        overview.installers = await installers.installers(in: scopes, ignore: ignore)
        overview.isComplete = true
        overview.scannedAt = now()
        continuation.yield(overview)
    }

    /// Every bundle id and embedded id of the catalog is "seen now"; older entries are kept (they age out of the
    /// leftover rule on their own).
    private func rememberSeen(_ apps: [InstalledApp], at date: Date) async {
        guard let cache else { return }
        var document = (try? await cache.load()) ?? AppCatalogCache(apps: [], lastSeen: [:])
        for app in apps {
            for id in [app.bundleID].compactMap({ $0 }) + app.embeddedBundleIDs { document.lastSeen[id.lowercased()] = date }
        }
        document.apps = apps
        try? await cache.save(document)
    }
}
