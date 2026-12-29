// GlintFakes: deterministic fakes of every GlintCore service protocol over one in-memory world.
//
// Public API:
//   Services.fake(timing:world:)   the full service set (33 members), every member a fake (or the pure
//                                  CirclePacker) sharing `world`. Keep a reference to the world to inspect it or
//                                  flip failure switches.
//
// Rules every fake follows:
// - No file system, process or network access. "Destructive" calls only change the FakeWorld and report what the
//   live engine would (intent + result DeletionRecords, freed / trashed bytes, refusals).
// - Deterministic: the clock starts at SampleData.reference and moves only by reported work or a test; UUIDs come
//   from a counter; every visible order is sorted.
// - Streams go through FakeStream: completion last, FakeTiming pacing, prompt stop on cancellation. Monitors
//   (VolumeProviding.changes) stay open until cancelled, like the live ones.
// - Failure switches (FakeFailures) produce documented events, so every screen can show its error states.
// - Live rules are reused where they are pure: CirclePacker for the bubbles, JunkScanner.ownerHint for owner hints,
//   RunningAppsService.bestApp for "is the owner running", GlintJunkCatalog for the categories.
import Foundation
import GlintCore

extension Services {
    /// One fake per protocol, all over `world`.
    /// - Parameters:
    ///   - timing: `.instant` for tests, `.ui` (or `.paced(_)`) for app runs on fake data.
    ///   - world: the shared in-memory machine; `lastScans` starts with the summaries of its current state.
    public static func fake(timing: FakeTiming = .instant, world: FakeWorld = FakeWorld(sample: .standard)) -> Services {
        let assistantKeys = FakeAssistantKeys()   // shared with the self remover, which deletes the stored keys
        return Services(permissions: FakePermissions(world: world),
                 workspace: FakeWorkspace(world: world),
                 volumes: FakeVolumes(world: world),
                 junk: FakeJunkScanner(world: world, timing: timing),
                 disk: FakeDiskScanner(world: world, timing: timing),
                 bubbles: CirclePacker(),
                 disposal: FakeDisposal(world: world, timing: timing),
                 deletionLog: FakeDeletionLog(world: world),
                 ignoreList: FakeIgnoreStore(world: world),
                 runningApps: FakeRunningApps(world: world),
                 tools: FakeToolRunner(world: world),
                 lastScans: FakeDocumentStore(url: world.sample.supportFile("last-scans.json"),
                                              initial: world.lastScanSummaries(), defaultValue: [], world: world),
                 clutter: FakeClutterScanner(world: world, timing: timing),
                 rootResolver: FakeSafetyPolicy(world: world),
                 appCatalog: FakeAppCatalog(world: world, timing: timing),
                 resources: FakeResourceFinder(world: world, timing: timing),
                 installers: FakeInstallerFinder(world: world),
                 apps: FakeAppsScanner(world: world, timing: timing),
                 uninstaller: FakeUninstaller(world: world, timing: timing, classic: FakeClassicLoginItems(world: world)),
                 processes: FakeAppProcessControl(world: world),
                 maintenance: FakeMaintenance(world: world, timing: timing),
                 loginItems: FakeLoginItems(world: world, timing: timing),
                 vitals: FakeSystemVitals(world: world),
                 trash: FakeTrashSizer(world: world),
                 notices: FakeUserNotices(world: world),
                 processMonitor: FakeProcessMonitor(world: world, timing: timing),
                 privileged: FakePrivileged(world: world),
                 purgeableRecovery: FakePurgeableRecovery(world: world, timing: timing),
                 connectedDevices: FakeConnectedDevices(world: world),
                 security: FakeSecurity(), advisor: FakeAdvisor(), assistantKeys: assistantKeys,
                 selfRemoval: FakeSelfRemover(world: world, keys: assistantKeys), imageThumbnails: FakeImageThumbnails(world: world))
    }
}

extension FakeWorld {
    /// last-scans.json as the fake engines would have written it from this world: Smart Care = the junk scan's
    /// smart selection, Cleanup = everything the junk scan finds in the default-enabled categories, Space Lens =
    /// the start-up disk map (root bytes and item count). Full Disk Access granted, the world's ignore rules.
    func lastScanSummaries() -> [ModuleScanSummary] {
        let ignore = ignoreMatcher
        let categories = sample.catalog.filter(\.enabledByDefault).map(\.id)
        let junk = FakeJunkScanner(world: self).result(for: JunkScanRequest(categories: categories, ignore: ignore,
                                                                            fullDiskAccess: .granted))
        let items = junk.categories.flatMap(\.items)
        let smart = items.filter(\.isSmartSelected)
        let tree = FakeDiskScanner(world: self).tree(for: ScanRequest(root: .startupDisk, fullDiskAccess: .granted,
                                                                      ignore: ignore, deny: []))
        let root = tree.nodes[Int(tree.root)]
        let day: TimeInterval = 86_400
        return [
            ModuleScanSummary(module: .checkup, finishedAt: now.addingTimeInterval(-1 * day),
                              totalBytes: smart.reduce(0) { $0 + $1.allocatedBytes }, itemCount: smart.count),
            ModuleScanSummary(module: .cleanup, finishedAt: now.addingTimeInterval(-3 * day),
                              totalBytes: junk.totalBytes, itemCount: items.count),
            ModuleScanSummary(module: .spaceMap, finishedAt: now.addingTimeInterval(-12 * day),
                              totalBytes: root.allocatedBytes, itemCount: Int(root.itemCount)),
        ]
    }
}
