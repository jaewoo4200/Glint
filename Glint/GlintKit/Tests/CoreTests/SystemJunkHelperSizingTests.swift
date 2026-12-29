import Darwin
import Foundation
import GlintCore
import Testing

/// Cleanup's system caches and logs, sized through the administrator helper's typed `.list` for the children the user
/// cannot read (sweep item 14, DECISIONS D8-1). The helper here is scripted: the fixture tree is real, the helper
/// answers with what the daemon would report for it (allocated bytes and the inode it sees).
@Suite("System junk sized by the helper", .serialized)
struct SystemJunkHelperSizingTests {
    static let lockedCache = "system/Library/Caches/com.locked.cache"
    static let lockedLog = "system/Library/Logs/Locked"
    static let helperCacheBytes: Int64 = 123_456
    static let helperLogBytes: Int64 = 64_000
    static let bogusReadableBytes: Int64 = 999_999_999

    struct Harness {
        let fx: Fixture
        let env: EngineEnvironment
        let policy: SafetyPolicy
        let catalog: [JunkCategoryDefinition]

        init(locked: Bool = true) throws {
            fx = try Fixture()
            try fx.dir("home")
            try fx.file("system/Library/Caches/com.vendor.cache/a.bin", bytes: 40_000, fill: 1)
            try fx.file("system/Library/Logs/Vendor/one.log", bytes: 30_000, fill: 4)
            try fx.file("system/private/var/log/asl/2026.10.01.G80.asl", bytes: 30_000, fill: 6)
            if locked {
                try fx.file(SystemJunkHelperSizingTests.lockedCache + "/secret.bin", bytes: 50_000, fill: 7)
                try fx.file(SystemJunkHelperSizingTests.lockedLog + "/root.log", bytes: 50_000, fill: 8)
            }
            env = fx.environment()
            catalog = GlintJunkCatalog.systemCategories
            policy = SafetyPolicy(environment: env, catalog: RootCatalog(junkRoots: catalog.rootCatalog))
        }

        /// The locked children lose every permission bit (EACCES for the user's walk); restored by `unlock`.
        func lock() {
            _ = chmod(fx.canonicalRoot + "/" + SystemJunkHelperSizingTests.lockedCache, 0)
            _ = chmod(fx.canonicalRoot + "/" + SystemJunkHelperSizingTests.lockedLog, 0)
        }

        func unlock() {
            _ = chmod(fx.canonicalRoot + "/" + SystemJunkHelperSizingTests.lockedCache, 0o755)
            _ = chmod(fx.canonicalRoot + "/" + SystemJunkHelperSizingTests.lockedLog, 0o755)
        }

        func inode(_ relative: String) -> UInt64 {
            var st = stat()
            guard lstat(fx.canonicalRoot + "/" + relative, &st) == 0 else { return 0 }
            return UInt64(st.st_ino)
        }

        func scan(privileged: (any PrivilegedRunning)?) async -> [String: JunkCategoryResult] {
            let scanner = JunkScanner(catalog: catalog, policy: policy, privileged: privileged)
            var results: [String: JunkCategoryResult] = [:]
            let request = JunkScanRequest(categories: catalog.map(\.id), ignore: .empty(), fullDiskAccess: .unknown)
            for await event in scanner.scan(request) {
                if case .categoryFinished(let r) = event { results[r.id] = r }
            }
            return results
        }

        /// What the daemon reports for the fixture's cache and log roots, by system path; a readable child gets a
        /// bogus size so a test can see it was not taken, and the cache root names an entry the user never listed.
        /// `cacheBytes` / `cacheRestricted`: what the daemon says about the locked cache (a SIP-restricted folder, or
        /// one root could not open either, which it reports with next to no bytes).
        func daemonAnswer(cacheInode: UInt64? = nil, cacheBytes: Int64 = SystemJunkHelperSizingTests.helperCacheBytes,
                          cacheRestricted: Bool = false) -> @Sendable (HelperRequest) -> HelperReply.Outcome {
            let cache = cacheInode ?? inode(SystemJunkHelperSizingTests.lockedCache)
            let log = inode(SystemJunkHelperSizingTests.lockedLog)
            let vendor = inode("system/Library/Caches/com.vendor.cache")
            return { request in
                guard case .list(let directory) = request else { return .refused(reason: "unexpected") }
                let now = Date(timeIntervalSince1970: 1_800_000_000)
                switch directory {
                case "/Library/Caches":
                    return .entries([
                        HelperEntry(name: "com.locked.cache", isDirectory: true, allocatedBytes: cacheBytes,
                                    modifiedAt: now, ownerUID: 0, inode: cache, isRestricted: cacheRestricted),
                        HelperEntry(name: "com.vendor.cache", isDirectory: true, allocatedBytes: SystemJunkHelperSizingTests.bogusReadableBytes,
                                    modifiedAt: now, ownerUID: 0, inode: vendor, isRestricted: false),
                        HelperEntry(name: "com.ghost.cache", isDirectory: true, allocatedBytes: 5_000_000,
                                    modifiedAt: now, ownerUID: 0, inode: 42, isRestricted: false),
                    ])
                case "/Library/Logs":
                    return .entries([HelperEntry(name: "Locked", isDirectory: true, allocatedBytes: SystemJunkHelperSizingTests.helperLogBytes,
                                                 modifiedAt: now, ownerUID: 0, inode: log, isRestricted: false)])
                default:
                    return .refused(reason: "not a listable root")
                }
            }
        }
    }

    private static func item(_ results: [String: JunkCategoryResult], _ category: String, _ name: String) -> JunkItem? {
        results[category]?.items.first { $0.candidate.name == name }
    }

    @Test func anUnreadableChildTakesTheHelperSizeAndRecordsNoIssue() async throws {
        // Arrange
        let h = try Harness()
        h.lock()
        defer { h.unlock() }
        let helper = ScriptedHelper(enabled: true, answer: h.daemonAnswer())

        // Act
        let results = await h.scan(privileged: helper)

        // Assert
        let locked = try #require(Self.item(results, "systemCaches", "com.locked.cache"))
        #expect(locked.allocatedBytes == Self.helperCacheBytes && locked.candidate.allocatedBytes == Self.helperCacheBytes)
        #expect(locked.candidate.fingerprint.inode == h.inode(Self.lockedCache))
        #expect(results["systemCaches"]?.issues.permissionDenied == 0)
        let log = try #require(Self.item(results, "systemLogs", "Locked"))   // above minimumBytes only through the helper
        #expect(log.allocatedBytes == Self.helperLogBytes)
        #expect(results["systemLogs"]?.issues.permissionDenied == 0)
    }

    @Test func readableChildrenKeepTheirOwnSizesAndTheHelperCreatesNoRows() async throws {
        // Arrange
        let h = try Harness()
        h.lock()
        defer { h.unlock() }
        let helper = ScriptedHelper(enabled: true, answer: h.daemonAnswer())

        // Act
        let results = await h.scan(privileged: helper)

        // Assert
        let vendor = try #require(Self.item(results, "systemCaches", "com.vendor.cache"))
        #expect(vendor.allocatedBytes >= 40_000 && vendor.allocatedBytes < Self.bogusReadableBytes)
        #expect(Self.item(results, "systemCaches", "com.ghost.cache") == nil)
        #expect(Set(results["systemCaches"]?.items.map(\.candidate.name) ?? []) == ["com.vendor.cache", "com.locked.cache"])
    }

    @Test func theScanAsksTheHelperOncePerDirectoryThatNeedsIt() async throws {
        // Arrange
        let h = try Harness()
        try h.fx.file(Self.lockedCache + "-2/more.bin", bytes: 10_000)
        _ = chmod(h.fx.canonicalRoot + "/" + Self.lockedCache + "-2", 0)
        defer { _ = chmod(h.fx.canonicalRoot + "/" + Self.lockedCache + "-2", 0o755) }
        h.lock()
        defer { h.unlock() }
        let helper = ScriptedHelper(enabled: true, answer: h.daemonAnswer())

        // Act
        _ = await h.scan(privileged: helper)

        // Assert: two unreadable caches, one listing of /Library/Caches; asl is all readable and is never asked
        let requests = await helper.requests
        #expect(requests == [.list(directory: "/Library/Caches"), .list(directory: "/Library/Logs")])
        #expect(await helper.statusCalls == 1)
    }

    @Test func withEveryChildReadableTheHelperIsNeverAsked() async throws {
        // Arrange
        let h = try Harness(locked: false)
        let helper = ScriptedHelper(enabled: true, answer: h.daemonAnswer())

        // Act
        let withHelper = await h.scan(privileged: helper)
        let without = await h.scan(privileged: nil)

        // Assert
        #expect(await helper.requests.isEmpty)
        #expect(withHelper["systemCaches"]?.items.map(\.allocatedBytes) == without["systemCaches"]?.items.map(\.allocatedBytes))
        #expect(withHelper["systemLogs"]?.items.map(\.allocatedBytes) == without["systemLogs"]?.items.map(\.allocatedBytes))
    }

    @Test func aDisabledHelperLeavesTheUserSizeAndTheIssue() async throws {
        // Arrange
        let h = try Harness()
        h.lock()
        defer { h.unlock() }
        let helper = ScriptedHelper(enabled: false, answer: h.daemonAnswer())

        // Act
        let results = await h.scan(privileged: helper)

        // Assert
        #expect(await helper.requests.isEmpty)
        #expect(Self.item(results, "systemCaches", "com.locked.cache")?.allocatedBytes == 0)
        #expect((results["systemCaches"]?.issues.permissionDenied ?? 0) >= 1)
        #expect(Self.item(results, "systemLogs", "Locked") == nil)   // 0 bytes is under the log minimum, as today
        #expect((results["systemLogs"]?.issues.permissionDenied ?? 0) >= 1)
    }

    /// A refusal names one directory, so the next directory is still asked; a transport failure or an answer of the
    /// wrong shape gives the helper up for the rest of the scan.
    @Test(arguments: [(HelperReply.Outcome.failed(reason: "no reply from the helper", exitStatus: nil), 1),
                      (.refused(reason: "not a listable root"), 2), (.ok, 1)])
    func aHelperThatFailsLeavesTheUserSizeAndTheIssue(_ outcome: HelperReply.Outcome, expectedRequests: Int) async throws {
        // Arrange: a timeout comes back from HelperClient as `.failed("no reply from the helper")`
        let h = try Harness()
        h.lock()
        defer { h.unlock() }
        let helper = ScriptedHelper(enabled: true) { _ in outcome }

        // Act
        let results = await h.scan(privileged: helper)

        // Assert
        #expect(await helper.requests.count == expectedRequests)
        #expect(Self.item(results, "systemCaches", "com.locked.cache")?.allocatedBytes == 0)
        #expect((results["systemCaches"]?.issues.permissionDenied ?? 0) >= 1)
    }

    @Test func anEntryWhoseInodeChangedSinceAdmissionIsNotTrusted() async throws {
        // Arrange: the daemon sees another item under the name the user admitted
        let h = try Harness()
        h.lock()
        defer { h.unlock() }
        let helper = ScriptedHelper(enabled: true, answer: h.daemonAnswer(cacheInode: 7))

        // Act
        let results = await h.scan(privileged: helper)

        // Assert
        #expect(Self.item(results, "systemCaches", "com.locked.cache")?.allocatedBytes == 0)
        #expect((results["systemCaches"]?.issues.permissionDenied ?? 0) >= 1)
    }

    @Test func aRestrictedChildKeepsTheUserSizeAndIsReportedAsSystemProtected() async throws {
        // Arrange: root can size it, but the helper's rules refuse to remove a SIP-restricted item
        let h = try Harness()
        h.lock()
        defer { h.unlock() }
        let helper = ScriptedHelper(enabled: true, answer: h.daemonAnswer(cacheRestricted: true))

        // Act
        let results = await h.scan(privileged: helper)

        // Assert: no size the screen could not free, and the reason is "system protected", not "no permission"
        #expect(Self.item(results, "systemCaches", "com.locked.cache")?.allocatedBytes == 0)
        #expect(results["systemCaches"]?.issues.permissionDenied == 0)
        #expect((results["systemCaches"]?.issues.systemProtected ?? 0) >= 1)
    }

    @Test func aChildTheHelperCouldNotSizeEitherKeepsItsIssue() async throws {
        // Arrange: the daemon could not open the folder either and reports no more than the user counted
        let h = try Harness()
        h.lock()
        defer { h.unlock() }
        let helper = ScriptedHelper(enabled: true, answer: h.daemonAnswer(cacheBytes: 0))

        // Act
        let results = await h.scan(privileged: helper)

        // Assert: still unknown, and still reported as unreadable
        #expect(Self.item(results, "systemCaches", "com.locked.cache")?.allocatedBytes == 0)
        #expect((results["systemCaches"]?.issues.permissionDenied ?? 0) >= 1)
    }

    @Test func aHelperSizedChildIsRemovedByItsScanIdentityAndRefusedOnceReplaced() async throws {
        // Arrange: scan with the helper, then a daemon stand-in that re-checks each remove with HelperRules
        let h = try Harness()
        h.lock()
        defer { h.unlock() }
        let lister = ScriptedHelper(enabled: true, answer: h.daemonAnswer())
        let scanned = await h.scan(privileged: lister)
        let locked = try #require(Self.item(scanned, "systemCaches", "com.locked.cache"))
        let env = h.env
        let remover = ScriptedHelper(enabled: true) { request in
            guard case .remove(let items) = request else { return .refused(reason: "unexpected") }
            return .items(items.map { item in
                var st = stat()
                let exists = lstat(env.expand(item.path), &st) == 0
                let probe = HelperRules.Probe(exists: exists, isDirectory: true, inode: UInt64(st.st_ino))
                let refusal = HelperRules.check(item, probe: probe)
                return HelperItemResult(path: item.path, outcome: refusal == nil ? .done : .refused, reason: refusal?.reason)
            })
        }
        let log = JSONLDeletionLog(directory: h.fx.root.appending(path: "logs"))
        let engine = DisposalEngine(policy: h.policy, ignoreStore: InMemoryIgnoreStore(), log: log, privileged: remover)

        // Act: once as scanned, once after the folder was replaced by another one of the same name
        let first = await Self.execute(engine, [locked.candidate])
        h.unlock()
        try FileManager.default.removeItem(atPath: h.fx.canonicalRoot + "/" + Self.lockedCache)
        try h.fx.file(Self.lockedCache + "/other.bin", bytes: 1_000)
        let second = await Self.execute(engine, [locked.candidate])

        // Assert
        let sent = await remover.requests
        #expect(sent.count == 2)
        for request in sent {
            guard case .remove(let items) = request else { Issue.record("not a remove request"); continue }
            #expect(items.map(\.inode) == [locked.candidate.fingerprint.inode])
            #expect(items.map(\.path) == ["/Library/Caches/com.locked.cache"])
        }
        #expect(first.map(\.outcome) == [.removed])
        #expect(second.map(\.outcome) == [.failed])
        #expect(second.map(\.failure) == [.refused(.changed(HelperReason.changedSinceScan))])   // the daemon's inode re-check
    }

    private static func execute(_ engine: DisposalEngine, _ candidates: [Candidate]) async -> [DisposalItemResult] {
        let plan = await engine.plan(candidates, module: .cleanup, settings: DisposalSettings())
        var results: [DisposalItemResult] = []
        for await event in engine.execute(plan) { if case .item(let r) = event { results.append(r) } }
        return results
    }
}
