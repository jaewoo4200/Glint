// GlintFakes · system services: permissions, workspace actions, volumes, running apps and command-line tools.
//
// Public API:
//   FakePermissions(world:)   Full Disk Access granted unless `.fullDiskAccessDenied`; per-root probe from the tree.
//   FakeWorkspace(world:)     records every call in FakeWorld.calls; opens nothing. chooseFolder() answers
//                             sample.chosenFolder.
//   FakeVolumes(world:)       Macintosh HD, the exFAT "백업 SSD" (trash-only) and a Time Machine disk (view-only);
//                             usage derived from the tree, so a permanent removal shows up as free space.
//                             `changes()` is a monitor: it delivers FakeWorld.simulateVolumeChange events and the
//                             `.volumeDisappears` switch, and never finishes on its own (cancel it).
//   FakeRunningApps(world:)   runningOwner(matching:) over FakeWorld.runningApps, with the live matching rules.
//   FakeToolRunner(world:)    simctl / launchctl / pkgutil / tmutil / brew without a process: listings come from
//                             sample.toolRows and launchdJobs, runs change the world; `launchdDomainState` reads the
//                             loaded jobs, the registered app services and the disabled list.
import Foundation
import GlintCore

public struct FakePermissions: PermissionChecking {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func fullDiskAccess() async -> FullDiskAccessStatus {
        world.has(.fullDiskAccessDenied) ? .denied : .granted
    }

    public func access(to root: URL) async -> RootAccess {
        let path = FakePath.normalized(root)
        guard world.isReachable(path), world.item(at: path) != nil else { return .absent }
        if world.has(.fullDiskAccessDenied), FakeSafetyPolicy(world: world).requiresFullDiskAccess(path) {
            return .tccDenied
        }
        return .readable
    }
}

public struct FakeWorkspace: WorkspaceActions {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func openFullDiskAccessSettings() async -> Bool {
        world.record(.openFullDiskAccessSettings)
        return !world.has(.workspaceRefuses)
    }

    public func openLoginItemsSettings() async -> Bool {
        world.record(.openLoginItemsSettings)
        return !world.has(.workspaceRefuses)
    }

    public func openNotificationSettings() async -> Bool {
        world.record(.openNotificationSettings)
        return !world.has(.workspaceRefuses)
    }

    public func relaunch() async { world.record(.relaunch) }

    public func revealInFinder(_ urls: [URL]) async { world.record(.revealInFinder(urls)) }

    public func chooseFolder() async -> URL? {
        world.record(.chooseFolder)
        guard !world.has(.workspaceRefuses), let path = world.chosenFolder else { return nil }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    public func quickLook(_ urls: [URL]) async { world.record(.quickLook(urls)) }
}

public struct FakeVolumes: VolumeProviding {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func scanTargets() async -> [ScanTarget] {
        world.sample.volumes.filter(world.isMounted).map { v in
            ScanTarget(id: v.identity.volumeUUID ?? v.mount, root: v.isStartup ? .startupDisk : .volume(v.url),
                       url: v.url, name: v.name, isInternal: v.isInternal, isRemovable: v.isRemovable, isNetwork: false,
                       isReadOnly: v.isReadOnly, isRootFileSystem: v.isStartup, identity: v.identity,
                       deletion: v.deletion, usage: world.usage(of: v))
        }.sorted { ($0.isRootFileSystem ? 0 : 1, $0.name) < ($1.isRootFileSystem ? 0 : 1, $1.name) }
    }

    public func usage(for url: URL) async throws(GlintError) -> VolumeUsage {
        let path = FakePath.normalized(url)
        let volume = world.volume(containing: path)
        guard world.isMounted(volume) else { throw GlintError.volumeDisappeared(path: volume.mount) }
        guard world.item(at: path) != nil else { throw GlintError.volumeUnavailable(name: url.lastPathComponent) }
        return world.usage(of: volume)
    }

    public func changes() -> AsyncStream<VolumeChange> { world.volumeChanges() }
}

public struct FakeRunningApps: RunningAppsProviding {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func runningOwner(matching hint: OwnerHint) async -> String? {
        Self.owner(matching: hint, in: world.runningApps)
    }

    /// The live matcher (`RunningAppsService.bestApp`, pure) over the world's apps: exact bundle ID > bundle ID
    /// prefix > app name > executable name > vendor component. Glint itself is skipped, as the live service skips
    /// its own process.
    static func owner(matching hint: OwnerHint, in apps: [SampleRunningApp]) -> String? {
        let snapshots = apps.enumerated().map { index, app in
            RunningAppsService.AppSnapshot(pid: pid_t(400 + index), bundleID: app.bundleID, localizedName: app.name,
                                           executableName: app.executableName)
        }
        let own = snapshots.first { $0.bundleID?.lowercased() == AppPaths.bundleID.lowercased() }?.pid
        return RunningAppsService.bestApp(matching: hint, in: snapshots, excluding: own)
    }
}

public struct FakeToolRunner: ToolRunning {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    static let failureStderr = "An error was encountered processing the command "
        + "(domain=com.apple.CoreSimulator.SimError, code=405)"

    static func name(_ command: ToolCommand) -> String {
        switch command {
        case .simctlDelete: "xcrun simctl delete"
        case .simctlPreviewsDelete: "xcrun simctl --set previews delete"
        case .simctlRuntimeDelete: "xcrun simctl runtime delete"
        case .launchctlBootout: "launchctl bootout"
        case .launchctlBootstrap: "launchctl bootstrap"
        case .pkgutilForget: "pkgutil --forget"
        case .tmutilDeleteLocalSnapshot: "tmutil deletelocalsnapshots"
        case .dockerSystemPrune: "docker system prune -f"
        case .brewCleanup: "brew cleanup --prune=all"
        case .flushDNSCache: "dscacheutil -flushcache"
        case .reindexSpotlight: "mdutil -E"
        case .unregisterClassicLoginItem: "LSSharedFileListItemRemove"
        }
    }

    /// ClassicLoginItemTarget's questions answered from the world: its tree and its volumes (the start-up disk is
    /// always mounted; a /Volumes path no sample volume holds is not).
    static func targetProbe(_ world: FakeWorld) -> ClassicLoginItemTarget.Probe {
        ClassicLoginItemTarget.Probe(exists: { world.item(at: $0) != nil }, isVolumeMounted: { path in
            let holding = world.sample.volumes.filter { !$0.isStartup && (path == $0.mount || path.hasPrefix($0.mount + "/")) }
            guard let volume = holding.max(by: { $0.mount.count < $1.mount.count }) else { return !path.hasPrefix("/Volumes/") }
            return world.isMounted(volume)
        })
    }

    /// The rows a listing reports now: tool rows of the sample, or the classic entries whose target is gone.
    func rows(_ listing: ToolListing) -> [SimulatorDevice] {
        guard listing == .brokenLoginItems else { return world.toolRows.filter { $0.listing == listing }.map(\.device) }
        let probe = Self.targetProbe(world)
        return world.classicLoginItems.filter { ClassicLoginItemTarget.isBroken($0, probe: probe) }.map(ClassicLoginItemTarget.row)
    }

    /// The live runner's rule: only an entry with the same id and URL that is still broken is unregistered.
    func unregisterClassic(itemID: UInt32, url: URL?, command: ToolCommand) -> ToolResult? {
        let probe = Self.targetProbe(world)
        guard let entry = world.classicLoginItems.first(where: {
            $0.itemID == itemID && $0.url == url && ClassicLoginItemTarget.isBroken($0, probe: probe)
        }) else {
            return ToolResult(command: command, exitStatus: ToolRunner.Status.changedSinceReview,
                              stderrTail: "skipped: no longer listed as broken", durationSeconds: 0.1)
        }
        if case .failure(let error) = FakeClassicLoginItems(world: world).remove(entry) {
            return ToolResult(command: command, exitStatus: 1, stderrTail: "\(error)", durationSeconds: 0.1)
        }
        return nil
    }

    /// Row ids a command names (UDIDs, runtime identifiers, snapshot dates).
    static func rowIDs(_ command: ToolCommand) -> [String] {
        switch command {
        case .simctlDelete(let udids), .simctlPreviewsDelete(let udids): udids
        case .simctlRuntimeDelete(let identifier, _): [identifier]
        case .tmutilDeleteLocalSnapshot(let date): [date]
        default: []
        }
    }

    /// Commands that need an administrator (exit status 1 here, as without the v2 helper).
    static func needsAdmin(_ command: ToolCommand) -> Bool {
        switch command {
        case .pkgutilForget, .reindexSpotlight: true
        case .launchctlBootout(let domain, _), .launchctlBootstrap(let domain, _): domain == .system
        default: false
        }
    }

    public func preview(_ command: ToolCommand) async throws(GlintError) -> ToolPreview {
        if world.has(.toolFails) {
            throw GlintError.toolFailed(command: Self.name(command), status: 1, stderr: Self.failureStderr)
        }
        let ids = Set(Self.rowIDs(command))
        let rows = world.toolRows.filter { ids.contains($0.device.id) }
        let bytes = rows.compactMap(\.bytes).reduce(0, +)
        let affected: [String] = switch command {
        case .launchctlBootout(_, let label): [label]
        case .launchctlBootstrap(_, let plistPath): [plistPath]
        case .pkgutilForget(let packageID): [packageID]
        case .reindexSpotlight(let volumePath): [volumePath]
        case .brewCleanup: world.children(of: world.sample.path("~/Library/Caches/Homebrew")).map(\.path)
        default: rows.map(\.device.name)
        }
        return ToolPreview(command: command, affectedItems: affected, estimatedBytes: bytes > 0 ? bytes : nil)
    }

    public func run(_ command: ToolCommand) async -> ToolResult { execute(command) }

    /// `run`, callable from the fake disposal without a suspension.
    func execute(_ command: ToolCommand) -> ToolResult {
        world.record(.toolRun(command))
        world.advance(by: .milliseconds(400))
        if world.has(.toolFails) {
            return ToolResult(command: command, exitStatus: 1, stderrTail: Self.failureStderr, durationSeconds: 0.4)
        }
        if let reason = ToolRunner.invalidArgument(in: command) {   // the live runner refuses these before spawning
            return ToolResult(command: command, exitStatus: ToolRunner.Status.invalidArguments, stderrTail: reason,
                              durationSeconds: 0)
        }
        if Self.needsAdmin(command) {
            return ToolResult(command: command, exitStatus: 1, stderrTail: "Operation not permitted (must be root)",
                              durationSeconds: 0.1)
        }
        // The live runner re-lists before deleting and reports "changed since review" when nothing named is left.
        let listed = Set(world.toolRows.map(\.device.id))
        switch command {
        case .simctlDelete(let udids), .simctlPreviewsDelete(let udids):
            guard udids.contains(where: listed.contains) else {
                return ToolResult(command: command, exitStatus: ToolRunner.Status.changedSinceReview,
                                  stderrTail: "skipped: no longer listed", durationSeconds: 0.1)
            }
            world.removeToolRows(ids: Set(udids))
        case .simctlRuntimeDelete(let identifier, let dryRun):
            guard listed.contains(identifier) else {
                return ToolResult(command: command, exitStatus: ToolRunner.Status.changedSinceReview,
                                  stderrTail: "skipped: no longer listed", durationSeconds: 0.1)
            }
            if !dryRun { world.removeToolRows(ids: [identifier]) }
        case .tmutilDeleteLocalSnapshot(let date):
            world.removeToolRows(ids: [date])
        case .launchctlBootout(let domain, let label):
            if let job = world.launchdJobs.first(where: { $0.label == label && $0.domain == domain }) {
                world.setLaunchdJob(job, loaded: false)
            }
        case .launchctlBootstrap(let domain, let plistPath):
            if let job = world.sample.launchdJobs.first(where: { $0.plistPath == plistPath && $0.domain == domain }) {
                world.setLaunchdJob(job, loaded: true)
            }
        case .brewCleanup:
            for name in ["downloads", "Cask"] { world.remove(world.sample.path("~/Library/Caches/Homebrew/" + name)) }
        case .unregisterClassicLoginItem(let itemID, let url):
            if let failure = unregisterClassic(itemID: itemID, url: url, command: command) { return failure }
        case .pkgutilForget, .dockerSystemPrune, .flushDNSCache, .reindexSpotlight:
            break
        }
        return ToolResult(command: command, exitStatus: 0, stderrTail: "", durationSeconds: 0.4)
    }

    public func list(_ listing: ToolListing) async throws(GlintError) -> [SimulatorDevice] {
        if world.has(.toolFails) {
            throw GlintError.toolFailed(command: "xcrun simctl list -j", status: 1, stderr: Self.failureStderr)
        }
        return rows(listing)
    }

    public func launchdJobPlistPath(domain: LaunchdDomain, label: String) async -> String? {
        guard let job = world.launchdJobs.first(where: { $0.label == label && $0.domain == domain }),
              world.item(at: job.plistPath) != nil else { return nil }
        return job.plistPath
    }

    /// The loaded jobs of the domain (plist jobs and registered app services), the disabled list and, as launchd's
    /// enabled set, every registered app service. `.toolFails`: the domain is unreadable.
    public func launchdDomainState(_ domain: LaunchdDomain) async -> LaunchdDomainState { domainState(domain) }

    func domainState(_ domain: LaunchdDomain) -> LaunchdDomainState {
        guard !world.has(.toolFails) else { return .unreadable }
        var services: [String: LaunchdServiceEntry] = [:]
        for (index, job) in world.launchdJobs.enumerated() where job.domain == domain {
            services[job.label] = LaunchdServiceEntry(label: job.label, pid: job.isRunning ? Int32(500 + index) : nil, lastExitStatus: 0)
        }
        var enabled = Set<String>()
        let wantsSystem = domain == .system
        for (index, service) in world.sample.appServices.enumerated() where (service.kind == .daemon) == wantsSystem {
            guard service.isRegistered else { continue }
            enabled.insert(service.label)
            if service.isRunning || service.kind != .loginItemHelper {
                services[service.label] = LaunchdServiceEntry(label: service.label, pid: service.isRunning ? Int32(700 + index) : nil,
                                                              lastExitStatus: 0)
            }
        }
        let disabled = world.disabledLaunchdLabels
        return LaunchdDomainState(services: services.filter { !disabled.contains($0.key) }, disabled: disabled,
                                  enabled: enabled.subtracting(disabled))
    }
}
