// GlintFakes · apps: catalog, library index and resources, leftovers, installers, the apps overview, process control,
// the privileged route and the uninstaller, all over the fake world.
//
// Public API:
//   FakeAppCatalog(world:timing:)        AppCataloging: sample.apps minus uninstalled, sizes from the tree
//   FakeResourceFinder(world:timing:)    ResourceFinding: the live ResourceClassifier / LeftoverFinder over an index
//                                        built from the tree (FDA-gated locations by name only)
//   FakeInstallerFinder(world:)          InstallerFinding: .dmg/.pkg/.zip under ~/Downloads and ~/Desktop (depth 3)
//   FakeAppsScanner(world:timing:)       AppsScanning: four overviews, the last complete
//   FakeAppProcessControl(world:)        AppProcessControlling over FakeWorld.runningApps (`.appWillNotQuit`)
//   FakePrivilegedRemover(world:)        PrivilegedRemoving: root-owned allow-listed items into the fake Trash
//   FakeUninstaller(world:timing:)       Uninstalling: bootout → quit → privileged → trash → forget → report
import Foundation
import GlintCore

public struct FakeAppCatalog: AppCataloging {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    /// The catalog as it stands now: uninstalled or removed bundles gone, bundle bytes from the tree, resource
    /// bytes = what uninstall mode preselects (bundle excluded).
    public func currentApps() -> [InstalledApp] {
        let uninstalled = world.uninstalledAppIDs
        let apps = world.sample.apps.filter { !uninstalled.contains($0.id) && !world.isRemoved($0.id) }
        let finder = FakeResourceFinder(world: world, timing: timing)
        let index = finder.index(gated: world.has(.fullDiskAccessDenied))
        let classifier = finder.classifier(index: index, catalog: apps, ignore: world.ignoreMatcher)
        return apps.map { app in
            var a = app
            a.bundleBytes = world.size(of: app.id)?.bytes
            a.bundleBytesIsProvisional = false
            let resources = classifier.resources(for: app, entries: index.entries, launchdJobs: index.launchdJobs, receipts: index.receipts)
            a.resourceBytes = resources.filter { $0.kind != .bundle && $0.isPreselected(mode: .uninstall) }
                .reduce(0) { $0 + (world.size(of: $1.id)?.bytes ?? 0) }
            a.resourceBytesIsProvisional = false
            return a
        }
    }

    public func scan() -> AsyncStream<AppCatalogEvent> {
        let catalog = self
        return FakeStream.make(world: world, timing: timing) { out in
            let apps = catalog.currentApps()
            let listed = apps.map { app in
                var first = app
                first.bundleBytes = nil
                first.bundleBytesIsProvisional = true
                first.resourceBytes = nil
                first.resourceBytesIsProvisional = true
                return first
            }
            try await out.emit(.listed(listed), pause: 2)
            if catalog.world.has(.appCatalogFails) {
                try await out.emit(.failed(.permissionDenied(path: "/Applications", posixCode: EIO)))
                return
            }
            for app in apps { try await out.emit(.updated(app)) }
            try await out.emit(.finished(count: apps.count))
        }
    }

    public func app(forBundleID id: BundleID) async -> InstalledApp? {
        currentApps().first { $0.bundleID == id.lowercased() }
    }

    /// The batches queued by `FakeWorld.simulateAppChange` so far, then the stream ends (the live monitor stays open).
    public func changes() -> AsyncStream<[URL]> {
        let world = world
        return FakeStream.make(world: world, timing: timing) { out in
            for batch in world.appChanges { try await out.emit(batch) }
        }
    }
}

public struct FakeResourceFinder: ResourceFinding {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    public func buildIndex() async throws(GlintError) -> LibraryIndex {
        index(gated: world.has(.fullDiskAccessDenied))
    }

    /// Every LibraryLocation root's children in the tree (dotfiles: "." names only). confstr roots have no fake.
    func index(gated: Bool) -> LibraryIndex {
        var entries: [IndexEntry] = []
        var access: [LibraryLocation: RootAccess] = [:]
        for location in LibraryLocation.allCases {
            var state: RootAccess = .absent
            for root in location.paths where !root.hasPrefix("$") {
                let path = world.sample.path(root)
                guard world.item(at: path)?.isContainer == true else { continue }
                state = .readable
                for child in world.children(of: path) {
                    if LibraryIndexer.skipped(child.name, location: location) { continue }
                    if location == .dotfiles, !child.name.hasPrefix(".") { continue }
                    entries.append(IndexEntry(location: location, name: child.name, url: URL(filePath: child.path),
                                              isDirectory: child.isContainer, modified: child.modified, ownerUID: child.ownerUID))
                }
            }
            if location.requiresFullDiskAccess, gated, state == .readable { state = .tccDenied }
            access[location] = state
        }
        let jobs = world.sample.launchdPlists.filter { !world.isRemoved(FakePath.normalized($0.plistURL)) }
        return LibraryIndex(builtAt: world.now, entries: entries, access: access, launchdJobs: jobs, receipts: world.sample.receipts)
    }

    func classifier(index: LibraryIndex, catalog: [InstalledApp], ignore: IgnoreMatcher) -> ResourceClassifier {
        let world = world
        let deny = FakeDenyList(sample: world.sample)
        let guardian = ResourceGuard(uid: world.sample.uid, refusal: { path, _ in
            if let match = deny.match(forPath: path, diskMap: false) {
                switch match.reason {
                case .cloudSynced: return .cloudSynced
                case .ownData: return .ownData
                case .userContainerRoot: return .protectedUserData(path)
                default: return .denylisted(path)
                }
            }
            if let beneath = deny.protectedDescendant(ofPath: path, diskMap: true) { return .containsProtected(beneath) }
            if world.cloudState(of: path) == .synced { return .cloudSynced }
            return nil
        }, children: { entry in
            world.children(of: FakePath.normalized(entry.url)).map { child in
                IndexEntry(location: entry.location, name: child.name, url: URL(filePath: child.path), isDirectory: child.isContainer,
                           modified: child.modified, ownerUID: child.ownerUID)
            }
        }, fileModified: { path in
            guard let item = world.item(at: path), item.kind == .file else { return nil }
            return item.modified
        })
        return ResourceClassifier(catalog: catalog, access: index.access, ignore: ignore, guardian: guardian)
    }

    public func resources(for app: InstalledApp, in index: LibraryIndex, catalog: [InstalledApp],
                          ignore: IgnoreMatcher) async -> [AppResource] {
        let resources = classifier(index: index, catalog: catalog, ignore: ignore)
            .resources(for: app, entries: index.entries, launchdJobs: index.launchdJobs, receipts: index.receipts)
        return resources.map { r in
            var r = r
            if r.kind == .bundle { r.bytes = world.size(of: r.id)?.bytes }
            return r
        }
    }

    public func leftovers(in index: LibraryIndex, catalog: [InstalledApp], ignore: IgnoreMatcher) async -> [LeftoverGroup] {
        let known = world.sample.launchServicesKnownIDs.union(catalog.compactMap(\.bundleID))
        let world = world
        let groups = await LeftoverFinder.find(index: index, classifier: classifier(index: index, catalog: catalog, ignore: ignore),
                                               ignore: ignore, lastSeen: world.sample.catalogLastSeen, now: world.now,
                                               appExists: { known.contains($0) })
        var sizes: [LocationKey: ByteCount] = [:]
        for group in groups {
            for r in group.resources { sizes[r.id] = world.size(of: r.id)?.bytes ?? 0 }
        }
        return groups.map { LeftoverFinder.withSizes($0, sizes: sizes) }
    }

    public func sizes(of resources: [AppResource]) -> AsyncStream<ResourceSizeUpdate> {
        let world = world
        return FakeStream.make(world: world, timing: timing) { out in
            for resource in resources where !resource.tccProtected {
                try await out.emit(ResourceSizeUpdate(resourceID: resource.id, bytes: world.size(of: resource.id)?.bytes ?? 0))
            }
        }
    }
}

public struct FakeInstallerFinder: InstallerFinding {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func installers(in scopes: [InstallerScope], ignore: IgnoreMatcher) async -> [InstallerFile] {
        let safety = FakeSafetyPolicy(world: world)
        let names = FakeAppCatalog(world: world).currentApps().map(\.name)
        var files: [InstallerFile] = []
        for scope in scopes {
            guard case .success(let root) = safety.makeRoot(.installers(scope)) else { continue }
            for item in walk(root.canonicalPath, depth: 0) {
                let kind = InstallerFinder.extensions[(item.name as NSString).pathExtension.lowercased()]!
                guard !ignore.isIgnored(path: item.path) else { continue }
                let url = URL(filePath: item.path)
                var file = InstallerFile(id: item.path, url: url, kind: kind, bytes: item.bytes, whereFroms: [],
                                         matchingAppName: InstallerFinder.matchingApp(for: item.name, among: names), isMounted: false)
                switch safety.admit(url, root: root, origin: .installer(kind), disposal: .moveToTrash, ignore: ignore) {
                case .success(var c):
                    c.allocatedBytes = item.bytes
                    c.newestModification = item.modified
                    file.candidate = c
                case .failure(let r):
                    if r == .ignoredByUser { continue }
                    file.refusal = r
                }
                files.append(file)
            }
        }
        return files.sorted { $0.bytes > $1.bytes }
    }

    private func walk(_ path: String, depth: Int) -> [SampleItem] {
        guard depth <= 3 else { return [] }
        var out: [SampleItem] = []
        for child in world.children(of: path) {
            let ext = (child.name as NSString).pathExtension.lowercased()
            if child.kind == .file, InstallerFinder.extensions[ext] != nil, child.bytes > 0 {
                out.append(child)
            } else if child.kind == .directory, !child.name.hasPrefix(".") {
                out += walk(child.path, depth: depth + 1)
            }
        }
        return out
    }
}

public struct FakeAppsScanner: AppsScanning {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    public func overview(ignore: IgnoreMatcher, unusedDays: Int,
                         fullDiskAccess: FullDiskAccessStatus) -> AsyncStream<AppsOverview> {
        let scanner = self
        return FakeStream.make(world: world, timing: timing) { out in
            for overview in await scanner.steps(ignore: ignore, unusedDays: unusedDays, fullDiskAccess: fullDiskAccess) {
                try await out.emit(overview, pause: 3)
            }
        }
    }

    /// The overviews the stream emits, in order (store tests, previews). The last one moves the clock 6 s.
    public func steps(ignore: IgnoreMatcher, unusedDays: Int, fullDiskAccess: FullDiskAccessStatus) async -> [AppsOverview] {
        let catalog = FakeAppCatalog(world: world, timing: timing).currentApps()
        var overview = AppsOverview(appCount: catalog.count, unusedAppIDs: [], leftovers: [], installers: [],
                                    isComplete: false, scannedAt: world.now, apps: catalog, catalogComplete: true)
        if world.has(.appCatalogFails) {
            // As the live scanner: the listed (provisional) apps are all the failed pass delivered.
            overview.apps = catalog.map { app in
                var first = app
                first.bundleBytes = nil
                first.bundleBytesIsProvisional = true
                first.resourceBytes = nil
                first.resourceBytesIsProvisional = true
                return first
            }
            overview.catalogFailure = .permissionDenied(path: "/Applications", posixCode: EIO)
            overview.isComplete = true
            return [overview]
        }
        var steps = [overview]
        overview.unusedAppIDs = catalog.filter { app in
            !(app.bundleID.map(ignore.isIgnored(bundleID:)) ?? false) && app.isUnused(now: world.now, thresholdDays: unusedDays)
        }.map(\.id)
        steps.append(overview)
        let finder = FakeResourceFinder(world: world, timing: timing)
        let index = finder.index(gated: fullDiskAccess == .denied || world.has(.fullDiskAccessDenied))
        overview.leftovers = await finder.leftovers(in: index, catalog: catalog, ignore: ignore)
        steps.append(overview)
        overview.installers = await FakeInstallerFinder(world: world).installers(in: InstallerScope.allCases, ignore: ignore)
        world.advance(by: .seconds(6))
        overview.isComplete = true
        overview.scannedAt = world.now
        steps.append(overview)
        return steps
    }
}

public struct FakeAppProcessControl: AppProcessControlling {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func runningApps() async -> [RunningAppInfo] {
        let apps = world.sample.apps
        return world.runningApps.enumerated().map { index, running in
            let app = apps.first { $0.bundleID == running.bundleID.lowercased() }
            return RunningAppInfo(pid: Int32(400 + index), bundleID: running.bundleID, localizedName: running.name,
                                  bundleURL: app?.url, executableName: running.executableName)
        }
    }

    public func processes(inside bundle: URL) async -> [RunningProcess] { [] }

    public func quit(bundle: URL, timeout: Duration) async -> QuitOutcome {
        guard let app = world.sample.apps.first(where: { FakePath.normalized($0.url) == FakePath.normalized(bundle) }),
              let id = app.bundleID, world.runningApps.contains(where: { $0.bundleID.lowercased() == id }) else { return .notRunning }
        if world.has(.appWillNotQuit) {
            world.advance(by: timeout)
            return .timedOut
        }
        world.quit(bundleID: id)
        world.advance(by: .milliseconds(300))
        return .quit
    }

    public func forceQuit(bundle: URL) async -> QuitOutcome {
        guard let app = world.sample.apps.first(where: { FakePath.normalized($0.url) == FakePath.normalized(bundle) }),
              let id = app.bundleID, world.runningApps.contains(where: { $0.bundleID.lowercased() == id }) else { return .notRunning }
        world.quit(bundleID: id)
        return .quit
    }

    public func terminateHelpers(_ pids: [Int32]) async {}
}

/// Root-owned, allow-listed items into the fake Trash, as Finder would after its own authorisation dialog.
public struct FakePrivilegedRemover: PrivilegedRemoving {
    let world: FakeWorld
    public var route: PrivilegedRoute { .finderAppleEvent }

    public init(world: FakeWorld) {
        self.world = world
    }

    public func trash(_ items: [PrivilegedItem]) async -> [DisposalItemResult] {
        items.map { item in
            let path = item.candidate.path
            func result(_ outcome: DisposalOutcome, trashedPath: String? = nil, failure: DisposalFailure? = nil) -> DisposalItemResult {
                DisposalItemResult(id: item.candidate.id, origin: item.candidate.origin, path: path, method: .moveToTrash,
                                   outcome: outcome, freedBytes: 0, trashedPath: trashedPath, failure: failure)
            }
            guard let current = world.item(at: path) else { return result(.skipped, failure: .refused(.vanished)) }
            if current.inode != item.candidate.fingerprint.inode { return result(.failed, failure: .refused(.changed("inode"))) }
            let trashed = world.moveToTrash(path)
            world.advance(by: .milliseconds(800))
            return result(.trashed, trashedPath: trashed)
        }
    }
}

/// Plans and runs uninstall / reset / leftover removal in memory, in the live engine's order and with its tokens.
public struct FakeUninstaller: Uninstalling {
    let world: FakeWorld
    let timing: FakeTiming
    /// The classic login items an uninstall unregisters (nil: none planned), as the live Uninstaller takes them.
    let classic: (any ClassicLoginItemAccess)?

    public init(world: FakeWorld, timing: FakeTiming = .instant, classic: (any ClassicLoginItemAccess)? = nil) {
        self.world = world
        self.timing = timing
        self.classic = classic
    }

    public func makePlan(_ selections: [UninstallSelection], mode: UninstallMode) async -> UninstallPlan {
        let safety = FakeSafetyPolicy(world: world)
        let ignore = world.ignoreMatcher
        let running = Set(world.runningApps.map { $0.bundleID.lowercased() })
        var toQuit: [InstalledApp] = []
        var bootouts: [LaunchdJob] = []
        var privileged: [PrivilegedItem] = []
        var candidates: [Candidate] = []
        var refused: [RefusedItem] = []
        var receipts: [String] = []

        for selection in selections {
            let subjectID = Self.id(of: selection.subject)
            if case .app(let app) = selection.subject, mode != .leftovers, let id = app.bundleID, running.contains(id) {
                toQuit.append(app)
            }
            for resource in selection.resources {
                if mode == .reset, Uninstaller.keptOnReset.contains(resource.kind) { continue }
                if mode == .leftovers, resource.kind == .bundle { continue }
                if resource.location?.isReportOnly == true { continue }
                if let refusal = resource.refusal ?? (resource.tccProtected ? .needsFullDiskAccess : nil) {
                    refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: refusal))
                    continue
                }
                if resource.kind == .pkgReceipt {
                    receipts.append(resource.evidence.first?.detail ?? resource.id)
                    continue
                }
                let origin = Self.origin(of: selection.subject, kind: resource.kind)
                let rootKind: RootKind? = resource.location.map(RootKind.library)
                    ?? Uninstaller.appFolder(containing: resource.url, home: world.sample.home).map(RootKind.appFolder)
                guard let rootKind, case .success(let root) = safety.makeRoot(rootKind) else {
                    refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: .notBeneathRoot))
                    continue
                }
                let method: DisposalMethod = resource.kind.isRegenerable ? .removePermanently : .moveToTrash
                switch safety.admit(resource.url, root: root, origin: origin, disposal: method, ignore: ignore) {
                case .success(var candidate):
                    if let bytes = world.size(of: resource.id)?.bytes { candidate.allocatedBytes = bytes }
                    candidates.append(candidate)
                    if resource.kind == .launchAgent,
                       let job = world.sample.launchdPlists.first(where: { FakePath.normalized($0.plistURL) == FakePath.normalized(resource.url) }),
                       case .gui = job.domain {
                        bootouts.append(job)
                    }
                case .failure(.otherOwner):
                    if let kind = Uninstaller.privilegedKind(resource, root: root), let item = world.item(at: resource.id) {
                        let prefix = root.canonicalPath + "/"
                        let candidate = Candidate(
                            id: resource.id, origin: origin, root: root,
                            relativeComponents: resource.id.hasPrefix(prefix) ? FakePath.components(String(resource.id.dropFirst(prefix.count))) : [],
                            fingerprint: item.fingerprint(fsid: root.volume.fsid),
                            allocatedBytes: world.size(of: resource.id)?.bytes ?? 0, newestModification: item.modified,
                            cloud: .local, preferredDisposal: .moveToTrash, needsAdmin: true)
                        privileged.append(PrivilegedItem(appID: subjectID, candidate: candidate, kind: kind))
                    } else {
                        refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: .privilegedTargetNotAllowed))
                    }
                case .failure(let r):
                    refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: r))
                }
            }
        }
        var userDisposal = await FakeDisposal(world: world, timing: timing).plan(candidates, module: .applications, settings: DisposalSettings())
        userDisposal.refused += refused
        return UninstallPlan(runID: userDisposal.runID, mode: mode, selections: selections, toQuit: toQuit, bootouts: bootouts,
                             privileged: privileged, userDisposal: userDisposal,
                             privilegedRoute: privileged.isEmpty ? nil : .finderAppleEvent, receiptsToForget: receipts,
                             estimatedBytes: userDisposal.estimatedBytes + privileged.reduce(0) { $0 + $1.candidate.allocatedBytes },
                             loginItems: UninstallLoginItems.planned(
                                selections, mode: mode, entries: classic?.list(),
                                disposedPaths: Set((userDisposal.items.map(\.candidate.path) + privileged.map(\.candidate.path))
                                    .map(EngineEnvironment.normalized))))
    }

    public func execute(_ plan: UninstallPlan) -> AsyncStream<UninstallEvent> {
        let uninstaller = self
        return FakeStream.make(world: world, timing: timing) { out in
            try await uninstaller.run(plan) { event in try await out.emit(event, pause: 0.5) }
        }
    }

    /// The whole run, events handed to `emit`. Returns the final report.
    @discardableResult
    func run(_ plan: UninstallPlan, emit: (UninstallEvent) async throws -> Void) async throws -> UninstallReport {
        let tools = FakeToolRunner(world: world)
        let processes = FakeAppProcessControl(world: world)
        var toolResults: [ToolResult] = []
        var skipped: [SkippedApp] = []
        var skippedIDs: Set<String> = []
        var notes: [String] = []
        var bootedOut: [LaunchdJob] = []
        func skip(_ appID: String, _ reason: String) async throws {
            guard skippedIDs.insert(appID).inserted else { return }
            let s = SkippedApp(appID: appID, reason: reason)
            skipped.append(s)
            try await emit(.appSkipped(s))
            for job in bootedOut where Self.owner(of: FakePath.normalized(job.plistURL), in: plan) == appID {
                toolResults.append(tools.execute(.launchctlBootstrap(domain: job.domain, plistPath: job.plistURL.path(percentEncoded: false))))
            }
        }

        try await emit(.stage(.revalidating))
        if !plan.bootouts.isEmpty {
            try await emit(.stage(.bootingOut))
            for job in plan.bootouts {
                guard case .gui = job.domain,
                      let owner = Self.owner(of: FakePath.normalized(job.plistURL), in: plan),
                      !skippedIDs.contains(owner) else { continue }
                guard let loaded = await tools.launchdJobPlistPath(domain: job.domain, label: job.label),
                      FakePath.normalized(loaded) == FakePath.normalized(job.plistURL) else { continue }
                let result = tools.execute(.launchctlBootout(domain: job.domain, label: job.label))
                toolResults.append(result)
                if result.exitStatus != 0 { try await skip(owner, UninstallToken.bootoutFailed) }
                else { bootedOut.append(job) }
            }
        }
        if !plan.toQuit.isEmpty {
            try await emit(.stage(.quitting))
            for app in plan.toQuit {
                guard !skippedIDs.contains(app.id) else { continue }
                let outcome = await processes.quit(bundle: app.url, timeout: .seconds(5))
                guard outcome == .timedOut || outcome == .refused else { continue }
                try await skip(app.id, outcome == .timedOut ? UninstallToken.quitTimedOut : UninstallToken.quitRefused)
            }
        }
        var privilegedResults: [DisposalItemResult] = []
        let privileged = plan.privileged.filter { !skippedIDs.contains($0.appID) }
        if !privileged.isEmpty {
            try await emit(.stage(.privileged))
            for item in privileged { world.appendRecord(record(item, plan: plan, phase: .intent)) }
            privilegedResults = await FakePrivilegedRemover(world: world).trash(privileged)
            for (item, result) in zip(privileged, privilegedResults) {
                world.appendRecord(record(item, plan: plan, phase: .result, result: result))
                if result.outcome != .trashed { try await skip(item.appID, UninstallToken.privilegedFailed) }
                else if item.kind == .launchdPlist, !notes.contains(UninstallToken.daemonStillLoadedUntilRestart) {
                    notes.append(UninstallToken.daemonStillLoadedUntilRestart)
                }
            }
        }
        try await emit(.stage(.trashing))
        var userPlan = plan.userDisposal
        userPlan.items.removeAll { Self.owner(of: $0.candidate.id, in: plan).map(skippedIDs.contains) ?? false }
        var report = DisposalReport(runID: plan.runID, module: .applications, startedAt: world.now, finishedAt: world.now,
                                    results: [], freedBytes: 0, trashedBytes: 0)
        if !userPlan.items.isEmpty {
            for await event in FakeDisposal(world: world, timing: .instant).execute(userPlan) {
                try await emit(.disposal(event))
                if case .finished(let r) = event { report = r }
            }
        }
        let moved = UninstallLoginItems.trashedBundles(plan, disposal: report, privileged: privilegedResults)
        let world = world
        let loginItemResults = await UninstallLoginItems.unregister(plan, moved: moved, skipped: skippedIDs, classic: classic,
                                                                    log: FakeDeletionLog(world: world), now: { world.now })
        if let note = UninstallLoginItems.note(for: loginItemResults) { notes.append(note) }
        if let note = UninstallLoginItems.unknownListNote(plan, moved: moved), !notes.contains(note) { notes.append(note) }
        let receipts = plan.receiptsToForget.filter { id in Self.owner(ofReceipt: id, in: plan).map { !skippedIDs.contains($0) } ?? true }
        if !receipts.isEmpty {
            try await emit(.stage(.forgettingReceipts))
            for id in receipts {
                let result = tools.execute(.pkgutilForget(packageID: id))
                toolResults.append(result)
                if result.exitStatus != 0, !notes.contains(UninstallToken.receiptNeedsAdmin) { notes.append(UninstallToken.receiptNeedsAdmin) }
            }
        }
        try await emit(.stage(.rescanning))
        var completed: [String] = []
        for selection in plan.selections {
            let id = Self.id(of: selection.subject)
            guard !skippedIDs.contains(id) else { continue }
            completed.append(id)
            if case .app(let app) = selection.subject, plan.mode == .uninstall, world.isRemoved(app.id) { world.markUninstalled(app.id) }
            if plan.mode != .reset, selection.resources.contains(where: { $0.kind == .launchAgent }),
               !notes.contains(UninstallToken.openLoginItemsSettings) {
                notes.append(UninstallToken.openLoginItemsSettings)
            }
        }
        let final = UninstallReport(runID: plan.runID, mode: plan.mode, completedApps: completed, skippedApps: skipped,
                                    disposal: report, privilegedResults: privilegedResults, toolResults: toolResults, notes: notes,
                                    loginItemResults: loginItemResults)
        try await emit(.finished(final))
        return final
    }

    func record(_ item: PrivilegedItem, plan: UninstallPlan, phase: DeletionPhase, result: DisposalItemResult? = nil) -> DeletionRecord {
        DeletionRecord(ts: world.now, runID: plan.runID, phase: phase, module: .applications, origin: item.candidate.origin,
                       path: item.candidate.path, fingerprint: item.candidate.fingerprint, bytes: item.candidate.allocatedBytes,
                       method: .moveToTrash, outcome: result?.outcome, trashedPath: result?.trashedPath, freedBytes: 0,
                       error: result?.failure.map { "\($0)" })
    }

    static func origin(of subject: UninstallSubject, kind: ResourceKind) -> CandidateOrigin {
        switch subject {
        case .app(let app): .application(bundleID: app.bundleID, kind: kind)
        case .leftover(let group): .leftover(ownerID: group.id, kind: kind)
        }
    }

    static func id(of subject: UninstallSubject) -> String {
        switch subject {
        case .app(let app): app.id
        case .leftover(let group): group.id
        }
    }

    static func owner(of path: String, in plan: UninstallPlan) -> String? {
        plan.selections.first { $0.resources.contains { FakePath.normalized($0.id) == FakePath.normalized(path) } }.map { id(of: $0.subject) }
    }

    static func owner(ofReceipt id: String, in plan: UninstallPlan) -> String? {
        plan.selections.first { $0.resources.contains { $0.kind == .pkgReceipt && $0.evidence.first?.detail == id } }.map { Self.id(of: $0.subject) }
    }
}
