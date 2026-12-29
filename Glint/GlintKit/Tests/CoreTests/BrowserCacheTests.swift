import Foundation
import GlintCore
import Testing

private actor BrowserRunningState: RunningAppsProviding {
    var running = false
    func setRunning() { running = true }
    func runningOwner(matching hint: OwnerHint) -> String? {
        running && hint.bundleIDs.contains("com.google.Chrome") ? "Chrome" : nil
    }
}

@Suite struct BrowserCacheTests {
    @Test(arguments: [
        ("browserChrome", "Google/Chrome/Profile 2/DawnWebGPUCache"),
        ("browserEdge", "Microsoft Edge/Default/Code Cache"),
        ("browserBrave", "BraveSoftware/Brave-Browser/GrShaderCache"),
        ("browserVivaldi", "Vivaldi/Default/GPUCache"),
        ("browserArc", "Arc/User Data/Default/DawnGraphiteCache"),
        ("browserChromium", "Chromium/Default/Cache"),
        ("browserOpera", "com.operasoftware.Opera/Cache")
    ])
    func namedCachesAreOfferedWithoutProfileData(_ example: (String, String)) async throws {
        let fx = try Fixture(), (id, path) = example
        let cachePath = "home/Library/Application Support/" + path
        try fx.file(cachePath + "/data", bytes: 4096)
        let parent = URL(filePath: cachePath).deletingLastPathComponent().path + "/"
        try fx.file(parent + "Cookies", bytes: 4096)
        try fx.file(parent + "Service Worker/CacheStorage/offline", bytes: 4096)
        let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: GlintJunkCatalog.catalog.rootCatalog))
        let scanner = JunkScanner(catalog: GlintJunkCatalog.catalog, policy: policy, runningApps: BrowserRunningState())
        var found: [JunkItem] = []
        for await event in scanner.scan(.init(categories: [id], ignore: .empty(), fullDiskAccess: .granted)) {
            if case .categoryFinished(let result) = event { found = result.items }
        }
        #expect(found.count == 1)
        #expect(found.first?.candidate.path.hasSuffix(path) == true)
        #expect(found.first?.uncheckedReason == .tooRecent)
        #expect(fx.exists(parent + "Cookies") && fx.exists(parent + "Service Worker/CacheStorage/offline"))
    }

    @Test func cachesExcludeProfileDataAvoidDoubleCountingAndRecheckRunningOwner() async throws {
        let fx = try Fixture()
        let cache = "home/Library/Caches/Google/Chrome/Default/Cache"
        try fx.file(cache + "/data", bytes: 4096)
        try fx.file("home/Library/Application Support/Google/Chrome/Default/Code Cache/data", bytes: 4096)
        let privateFiles = ["Cookies", "Login Data", "History", "Bookmarks", "Sessions/keep", "IndexedDB/keep", "Service Worker/keep"]
        for file in privateFiles { try fx.file("home/Library/Application Support/Google/Chrome/Default/" + file) }
        let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: GlintJunkCatalog.catalog.rootCatalog))
        let running = BrowserRunningState()
        let scanner = JunkScanner(catalog: GlintJunkCatalog.catalog, policy: policy, runningApps: running)
        var results: [JunkCategoryResult] = []
        for await event in scanner.scan(.init(categories: ["userCaches", "browserChrome"], ignore: .empty(), fullDiskAccess: .granted)) {
            if case .categoryFinished(let result) = event { results.append(result) }
        }
        let browser = try #require(results.first { $0.id == "browserChrome" })
        #expect(browser.items.count == 2)
        #expect(browser.items.allSatisfy { !$0.isSmartSelected && $0.uncheckedReason == .tooRecent })
        #expect(results.first { $0.id == "userCaches" }?.items.isEmpty == true)
        #expect(browser.items.allSatisfy { $0.candidate.ownerHint?.bundleIDs.contains("com.google.Chrome") == true })
        // The app starts after the scan, and the user manually selects the cache: execution still refuses.
        await running.setRunning()
        let engine = DisposalEngine(policy: policy, ignoreStore: InMemoryIgnoreStore(),
                                    log: JSONLDeletionLog(directory: fx.root.appending(path: "audit")), runningApps: running)
        let plan = await engine.plan(browser.items.map(\.candidate), module: .cleanup, settings: DisposalSettings())
        var outcomes: [DisposalItemResult] = []
        for await event in engine.execute(plan) { if case .item(let result) = event { outcomes.append(result) } }
        #expect(outcomes.count == 2)
        #expect(outcomes.allSatisfy { $0.failure == .refused(.ownerRunning("Chrome")) })
        #expect(fx.exists(cache + "/data"))
        for file in privateFiles { #expect(fx.exists("home/Library/Application Support/Google/Chrome/Default/" + file)) }
    }
}
