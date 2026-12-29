import Darwin
import Foundation
import GlintCore
import Testing

private struct StubElectronApps: ElectronAppFinding {
    let apps: [ElectronApp]
    func electronApps() async -> [ElectronApp] { apps }
}

private struct StubRunningApps: RunningAppsProviding {
    let bundleIDs: Set<String>
    func runningOwner(matching hint: OwnerHint) async -> String? {
        hint.bundleIDs.first { bundleIDs.contains($0) }
    }
}

/// Running bundle IDs that can change between the scan and the run (matches by bundle ID only, never by name).
private actor SwitchableRunningApps: RunningAppsProviding {
    private var bundleIDs: Set<String> = []
    func start(_ id: String) { bundleIDs.insert(id) }
    func runningOwner(matching hint: OwnerHint) async -> String? {
        hint.bundleIDs.first { bundleIDs.contains($0) }
    }
}

@Suite struct ElectronCacheTests {
    static var definition: JunkCategoryDefinition {
        GlintJunkCatalog.catalog.first { $0.id == GlintJunkCatalog.electronCachesID }!
    }

    static func app(_ id: String, _ folders: [String], executable: String = "App") -> ElectronApp {
        ElectronApp(bundleID: id, name: folders.first ?? id, appPath: "/Applications/\(id).app", executableName: executable,
                    supportFolderCandidates: folders)
    }

    struct Harness {
        let fx: Fixture
        let policy: SafetyPolicy
        init() throws {
            fx = try Fixture()
            policy = SafetyPolicy(environment: fx.environment(),
                                  catalog: RootCatalog(junkRoots: GlintJunkCatalog.catalog.rootCatalog))
        }

        func scan(_ apps: [ElectronApp]?, running: Set<String> = []) async -> JunkCategoryResult? {
            let scanner = JunkScanner(catalog: [ElectronCacheTests.definition], policy: policy,
                                      runningApps: StubRunningApps(bundleIDs: running),
                                      electronApps: apps.map { StubElectronApps(apps: $0) })
            let request = JunkScanRequest(categories: [GlintJunkCatalog.electronCachesID], ignore: .empty(),
                                          fullDiskAccess: .granted)
            for await event in scanner.scan(request) {
                if case .categoryFinished(let r) = event { return r }
            }
            return nil
        }
    }

    @Test func catalogEntryIsUserJunkWithoutPreselection() {
        let def = Self.definition
        #expect(def.group == GlintJunkCatalog.Group.userJunk)
        #expect(def.roots == [.electronCaches])
        #expect(def.disposal == .removePermanently)
        #expect(def.smartSelect.contains(.never))
        #expect(!def.requiresFullDiskAccess)
    }

    @Test func offersOnlyTheThreeCacheFoldersOfAnInstalledElectronApp() async throws {
        let h = try Harness()
        for leaf in ["Cache", "Code Cache", "GPUCache", "Local Storage", "IndexedDB"] {
            try h.fx.file("home/Library/Application Support/Slack/\(leaf)/data", bytes: 8192)
        }
        let result = try #require(await h.scan([Self.app("com.tinyspeck.slackmacgap", ["Slack"], executable: "Slack")]))

        #expect(Set(result.items.map(\.displayName)) == ["Cache", "Code Cache", "GPUCache"])
        #expect(result.items.allSatisfy { !$0.isSmartSelected })
        #expect(result.items.allSatisfy { $0.candidate.ownerHint?.bundleIDs.contains("com.tinyspeck.slackmacgap") == true })
        #expect(result.items.allSatisfy { $0.candidate.root.kind == .electronAppSupport(folder: "Slack") })
        #expect(result.access == .readable)
    }

    @Test func picksTheFirstFolderCandidateThatExistsAndSkipsAppsWithoutOne() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Application Support/Notion Helper/Cache/x", bytes: 4096)
        try h.fx.file("home/Library/Application Support/Notion/Cache/x", bytes: 4096)
        let apps = [Self.app("notion.id", ["Notion", "Notion Helper"]), Self.app("com.none", ["Nowhere", "Missing"])]

        let result = try #require(await h.scan(apps))

        #expect(result.items.map(\.candidate.path) == [h.fx.canonicalRoot + "/home/Library/Application Support/Notion/Cache"])
    }

    @Test func aRunningOwnerLeavesItsCachesUncheckedWithTheReason() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Application Support/Slack/Cache/data", bytes: 4096)

        let result = try #require(await h.scan([Self.app("com.tinyspeck.slackmacgap", ["Slack"])],
                                               running: ["com.tinyspeck.slackmacgap"]))

        #expect(result.items.first?.uncheckedReason == .ownerRunning)
    }

    @Test func anOwnerThatStartsAfterTheScanIsSkippedRightBeforeDeletion() async throws {
        // Arrange: Slack is not running at scan time, so its cache is offered.
        let h = try Harness()
        let cache = "home/Library/Application Support/Slack/Cache"
        try h.fx.file(cache + "/data", bytes: 4096)
        let running = SwitchableRunningApps()
        let scanner = JunkScanner(catalog: [Self.definition], policy: h.policy, runningApps: running,
                                  electronApps: StubElectronApps(apps: [Self.app("com.tinyspeck.slackmacgap", ["Slack"],
                                                                                 executable: "Slack")]))
        var scanned: JunkCategoryResult?
        for await event in scanner.scan(.init(categories: [GlintJunkCatalog.electronCachesID], ignore: .empty(),
                                              fullDiskAccess: .granted)) {
            if case .categoryFinished(let r) = event { scanned = r }
        }
        let result = try #require(scanned)
        #expect(result.items.count == 1 && result.items.first?.uncheckedReason != .ownerRunning)
        #expect(result.items.first?.candidate.ownerHint?.executableNames.contains("Slack") == true)

        // Act: the app starts, then the plan runs.
        await running.start("com.tinyspeck.slackmacgap")
        let engine = DisposalEngine(policy: h.policy, ignoreStore: InMemoryIgnoreStore(),
                                    log: JSONLDeletionLog(directory: h.fx.root.appending(path: "logs")), runningApps: running)
        let plan = await engine.plan(result.items.map(\.candidate), module: .cleanup, settings: DisposalSettings())
        var outcomes: [DisposalItemResult] = []
        for await event in engine.execute(plan) { if case .item(let r) = event { outcomes.append(r) } }

        // Assert: skipped for the running owner, and the cache is still there.
        #expect(outcomes.map(\.outcome) == [.skipped])
        #expect(outcomes.first?.failure == .refused(.ownerRunning("com.tinyspeck.slackmacgap")))
        #expect(h.fx.exists(cache + "/data"))
    }

    @Test func foldersAnotherCategoryOwnsAreCountedOnce() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Application Support/Code/Cache/x", bytes: 4096)
        try h.fx.file("home/Library/Application Support/Code/GPUCache/x", bytes: 4096)

        let result = try #require(await h.scan([Self.app("com.microsoft.vscode", ["Code"])]))

        // devEditors owns Code/Cache; GPUCache is nobody else's.
        #expect(result.items.map(\.displayName) == ["GPUCache"])
        #expect(GlintJunkCatalog.isOwnedByAnotherCategory("~/Library/Application Support/Code/Cache",
                                                          excluding: GlintJunkCatalog.electronCachesID))
        #expect(GlintJunkCatalog.isOwnedByAnotherCategory("~/Library/Application Support/Google/Chrome/Default/Cache",
                                                          excluding: GlintJunkCatalog.electronCachesID))
        #expect(!GlintJunkCatalog.isOwnedByAnotherCategory("~/Library/Application Support/Slack/Cache",
                                                           excluding: GlintJunkCatalog.electronCachesID))
    }

    @Test func unsafeOrProtectedFolderNamesNeverBecomeRoots() throws {
        let h = try Harness()
        try h.fx.dir("home/Library/Application Support/com.apple.Music/Cache")
        try h.fx.dir("home/Library/Application Support/.hidden/Cache")
        for folder in ["..", ".", "", "a/b", ".hidden", "com.apple.Music"] {
            #expect(h.policy.makeRoot(.electronAppSupport(folder: folder)).isFailure, "\(folder)")
        }
    }

    @Test func theSharedRootRuleSkipsUnsafeNamesVanishedFoldersAndSharedOnes() {
        let apps = [Self.app("a.one", [".hidden", "a/b", "..", "Gone", "Slack"]), Self.app("a.two", ["slack", "Other"])]

        let roots = JunkScanner.electronRoots(apps) { $0 == "Gone" }

        #expect(roots.map(\.folder) == ["Slack"])
        #expect(roots.map(\.app.bundleID) == ["a.one"])
    }

    @Test func withoutAFinderTheCategoryIsAbsent() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Application Support/Slack/Cache/data")

        let result = try #require(await h.scan(nil))

        #expect(result.items.isEmpty && result.access == .absent)
    }

    @Test func finderReadsElectronBundlesAndIgnoresOthers() async throws {
        let fx = try Fixture()
        let env = fx.environment()
        try Self.plantApp(fx, "system/Applications/Slack.app", id: "com.tinyspeck.slackmacgap", name: "Slack",
                          executable: "Slack", electron: true)
        try Self.plantApp(fx, "home/Applications/Tool.app", id: "com.example.tool", name: "Tool",
                          display: "Tool Pro", executable: "tool", electron: true)
        try Self.plantApp(fx, "system/Applications/Native.app", id: "com.example.native", name: "Native",
                          executable: "Native", electron: false)
        try Self.plantApp(fx, "system/Applications/NoID.app", id: nil, name: "NoID", executable: "x", electron: true)

        let apps = await ElectronAppFinder(environment: env).electronApps()

        #expect(apps.map(\.bundleID).sorted() == ["com.example.tool", "com.tinyspeck.slackmacgap"])
        let tool = try #require(apps.first { $0.bundleID == "com.example.tool" })
        #expect(tool.supportFolderCandidates == ["Tool", "Tool Pro", "tool"])
        #expect(tool.executableName == "tool")
    }

    @Test func metadataNamedPipeIsRefusedWithoutWaitingForAWriter() throws {
        let fx = try Fixture()
        let fifo = fx.canonicalRoot + "/Info.plist"
        #expect(mkfifo(fifo, 0o600) == 0)
        let directory = try DirHandle.open(path: fx.canonicalRoot).get()
        #expect(directory.readRegularFile("Info.plist", maxBytes: 1024) == nil)
    }

    static func plantApp(_ fx: Fixture, _ path: String, id: String?, name: String, display: String? = nil,
                         executable: String, electron: Bool) throws {
        var info: [String: Any] = ["CFBundleName": name, "CFBundleExecutable": executable]
        if let id { info["CFBundleIdentifier"] = id }
        if let display { info["CFBundleDisplayName"] = display }
        let data = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try fx.dir(path + "/Contents/MacOS")
        try data.write(to: fx.root.appending(path: path + "/Contents/Info.plist"))
        if electron { try fx.dir(path + "/Contents/Frameworks/Electron Framework.framework") }
    }
}
