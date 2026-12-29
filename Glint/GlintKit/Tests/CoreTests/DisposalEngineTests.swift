import Darwin
import Foundation
import GlintCore
import Testing

/// In-memory ignore store; `failing` makes load throw to test the fail-closed path.
actor InMemoryIgnoreStore: IgnoreListStoring {
    var rules: [IgnoreRule] = []
    var failing = false
    init(failing: Bool = false) { self.failing = failing }
    func load() async throws(GlintError) -> IgnoreMatcher {
        if failing { throw GlintError.ignoreListUnavailable(path: "memory") }
        return IgnoreMatcher(rules: rules, loadedAt: Date())
    }
    func add(_ new: [IgnoreRule]) async throws(GlintError) { rules += new }
    func remove(ids: Set<UUID>) async throws(GlintError) { rules.removeAll { ids.contains($0.id) } }
    func removeAll(addedFrom: Module) async throws(GlintError) { rules.removeAll { $0.addedFrom == addedFrom } }
    func missingTargets() async -> Set<UUID> { [] }
    func reset() async throws(GlintError) { rules = []; failing = false }
}

@Suite struct DisposalEngineTests {
    struct Harness {
        let fx: Fixture
        let policy: SafetyPolicy
        let log: JSONLDeletionLog
        let ignore: InMemoryIgnoreStore
        let engine: DisposalEngine
        let root: AllowedRoot

        init(ignoreFailing: Bool = false, now: @escaping @Sendable () -> Date = { Date() }) throws {
            fx = try Fixture()
            try fx.dir("home/Library/Caches")
            policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: ["userCaches": ["~/Library/Caches"]]))
            log = JSONLDeletionLog(directory: fx.root.appending(path: "logs"))
            ignore = InMemoryIgnoreStore(failing: ignoreFailing)
            engine = DisposalEngine(policy: policy, ignoreStore: ignore, log: log, now: now)
            root = try policy.makeRoot(.junk(category: "userCaches", specIndex: 0)).get()
        }

        func admit(_ relative: String, disposal: DisposalMethod = .removePermanently) throws -> Candidate {
            try policy.admit(fx.root.appending(path: relative), root: root, origin: .junk(category: "userCaches"),
                             disposal: disposal, ignore: .empty()).get()
        }

        func run(_ candidates: [Candidate], alwaysTrash: Bool = false) async -> (DisposalReport, [DisposalItemResult]) {
            let plan = await engine.plan(candidates, module: .cleanup, settings: DisposalSettings(alwaysTrash: alwaysTrash))
            var items: [DisposalItemResult] = []
            var report: DisposalReport?
            for await event in engine.execute(plan) {
                switch event {
                case .item(let r): items.append(r)
                case .finished(let r): report = r
                default: break
                }
            }
            return (report!, items)
        }
    }

    @Test func removesTreePermanentlyAndLogsIntentAndResult() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Caches/com.a/one.bin", bytes: 4096)
        try h.fx.file("home/Library/Caches/com.a/deep/two.bin", bytes: 8192)
        try h.fx.symlink("home/Library/Caches/com.a/deep/out", to: "../../../../Documents")
        try h.fx.file("home/Documents/keep.txt", bytes: 10)
        let candidate = try h.admit("home/Library/Caches/com.a")
        let (report, items) = await h.run([candidate])
        #expect(items.count == 1)
        #expect(items[0].outcome == .removed)
        #expect(items[0].freedBytes == 4096 + 8192)
        #expect(report.freedBytes == 4096 + 8192)
        #expect(!h.fx.exists("home/Library/Caches/com.a"))
        #expect(h.fx.exists("home/Documents/keep.txt"))     // the symlink target was never followed
        let records = await h.log.recent(days: 1)
        #expect(records.count == 2)
        #expect(Set(records.map(\.phase)) == [.intent, .result])
        #expect(records.first { $0.phase == .result }?.outcome == .removed)
        let pending = await h.engine.reconcile()
        #expect(pending.isEmpty)
    }

    @Test func refusesChangedItemsAndKeepsGoing() async throws {
        let h = try Harness()
        let url = try h.fx.file("home/Library/Caches/changed.bin", bytes: 100)
        try h.fx.file("home/Library/Caches/stable.bin", bytes: 100)
        let changed = try h.admit("home/Library/Caches/changed.bin")
        let stable = try h.admit("home/Library/Caches/stable.bin")
        try Data(repeating: 1, count: 5000).write(to: url)
        let (_, items) = await h.run([changed, stable])
        #expect(items.count == 2)
        #expect(items[0].outcome == .failed)
        if case .refused(.changed) = items[0].failure {} else { Issue.record("expected changed refusal, got \(String(describing: items[0].failure))") }
        #expect(items[1].outcome == .removed)
        #expect(h.fx.exists("home/Library/Caches/changed.bin"))
        #expect(!h.fx.exists("home/Library/Caches/stable.bin"))
    }

    @Test func busyFileStaysWhenOpenElsewhere() async throws {
        let h = try Harness()
        let url = try h.fx.file("home/Library/Caches/com.b/open.bin", bytes: 4096)
        try h.fx.file("home/Library/Caches/com.b/free.bin", bytes: 4096)
        let fd = open(url.path(percentEncoded: false), O_RDONLY)
        defer { close(fd) }
        let candidate = try h.admit("home/Library/Caches/com.b")
        let (_, items) = await h.run([candidate])
        #expect(items[0].outcome == .partial)
        if case .partial(let remaining, let path, let code) = items[0].failure {
            #expect(remaining == 1)                // the open file stays (and so does its folder)
            #expect(path.hasSuffix("open.bin"))
            #expect(code == EBUSY)
        } else {
            Issue.record("expected partial, got \(String(describing: items[0].failure))")
        }
        #expect(h.fx.exists("home/Library/Caches/com.b/open.bin"))
        #expect(!h.fx.exists("home/Library/Caches/com.b/free.bin"))
    }

    @Test func expiredPlanIsSkipped() async throws {
        let clock = Clock()
        let h = try Harness(now: { clock.now })
        try h.fx.file("home/Library/Caches/old.bin", bytes: 100)
        let candidate = try h.admit("home/Library/Caches/old.bin")
        let plan = await h.engine.plan([candidate], module: .cleanup, settings: DisposalSettings(alwaysTrash: false))
        clock.advance(by: 1000)
        var items: [DisposalItemResult] = []
        for await event in h.engine.execute(plan) { if case .item(let r) = event { items.append(r) } }
        #expect(items.count == 1)
        #expect(items[0].outcome == .skipped)
        #expect(items[0].failure == .refused(.planExpired))
        #expect(h.fx.exists("home/Library/Caches/old.bin"))
    }

    @Test func unavailableIgnoreListFailsClosed() async throws {
        let h = try Harness(ignoreFailing: true)
        try h.fx.file("home/Library/Caches/x.bin", bytes: 100)
        let candidate = try h.admit("home/Library/Caches/x.bin")
        let (_, items) = await h.run([candidate])
        #expect(items[0].outcome == .failed)
        #expect(items[0].failure == .error(.ignoreListUnavailable(path: "memory")))
        #expect(h.fx.exists("home/Library/Caches/x.bin"))
    }

    @Test func ignoreRulesLoadedAtExecuteTimeWin() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Caches/later-ignored.bin", bytes: 100)
        let candidate = try h.admit("home/Library/Caches/later-ignored.bin")
        try await h.ignore.add([IgnoreRule(addedFrom: .cleanup, target: .path(candidate.id))])
        let (_, items) = await h.run([candidate])
        #expect(items[0].outcome == .failed)
        #expect(items[0].failure == .refused(.ignoredByUser))
        #expect(h.fx.exists("home/Library/Caches/later-ignored.bin"))
    }

    @Test func movesToTrashWhenAllowed() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Caches/trash-me.bin", bytes: 2048)
        let candidate = try h.admit("home/Library/Caches/trash-me.bin", disposal: .moveToTrash)
        let (report, items) = await h.run([candidate])
        switch items[0].outcome {
        case .trashed:
            let trashed = try #require(items[0].trashedPath)
            #expect(trashed.hasSuffix("/trash-me.bin") || trashed.contains("/trash-me.bin "))
            #expect(!h.fx.exists("home/Library/Caches/trash-me.bin"))
            #expect(report.trashedBytes >= 2048)   // allocated size: one 4 KB block
            // Put it back, then clean up.
            let records = await h.log.recent(days: 1)
            let resultRecord = try #require(records.first { $0.phase == .result })
            let restored = try await h.engine.putBack(resultRecord)
            #expect(restored.path(percentEncoded: false) == candidate.path)
            #expect(h.fx.exists("home/Library/Caches/trash-me.bin"))
        case .failed:
            // Without Full Disk Access the test process may not reach ~/.Trash; the item must be back in place.
            #expect(h.fx.exists("home/Library/Caches/trash-me.bin"))
            Issue.record("trash unavailable in this process: \(String(describing: items[0].failure))", severity: .warning)
        default:
            Issue.record("unexpected outcome \(items[0].outcome)")
        }
    }

    @Test func putBackRefusesCollisionAndReplacedSourceUsingOnlyFixtureTrash() async throws {
        let h = try Harness()
        let url = try h.fx.file("home/Library/Caches/restore.bin", bytes: 4096)
        let candidate = try h.admit("home/Library/Caches/restore.bin")
        let trash = try h.fx.dir("fixture-trash").appending(path: "restore.bin")
        try FileManager.default.moveItem(at: url, to: trash)
        let record = DeletionRecord(ts: Date(), runID: UUID(), phase: .result, module: .cleanup,
                                    origin: candidate.origin, path: candidate.path, fingerprint: candidate.fingerprint,
                                    bytes: candidate.allocatedBytes, method: .moveToTrash, outcome: .trashed,
                                    trashedPath: EngineEnvironment.normalized(trash.path(percentEncoded: false)))
        try h.fx.file("home/Library/Caches/restore.bin", bytes: 9)
        await #expect(throws: GlintError.permissionDenied(path: candidate.path, posixCode: EEXIST)) {
            try await h.engine.putBack(record)
        }
        #expect(try Data(contentsOf: url).count == 9)
        #expect(try Data(contentsOf: trash).count == 4096)
        try FileManager.default.removeItem(at: url)
        let restored = try await h.engine.putBack(record)
        #expect(restored.path(percentEncoded: false) == candidate.path)
        #expect(try Data(contentsOf: restored).count == 4096)
        // Keep the original inode allocated, then replace the recorded trash path.
        try h.fx.file("fixture-trash/restore.bin", bytes: 7)
        await #expect(throws: GlintError.permissionDenied(path: candidate.path, posixCode: EEXIST)) {
            try await h.engine.putBack(record)
        }
        try FileManager.default.moveItem(at: restored, to: url.appendingPathExtension("kept"))
        await #expect(throws: GlintError.notFound(path: record.trashedPath!)) { try await h.engine.putBack(record) }
        #expect(try Data(contentsOf: trash).count == 7)
    }

    @Test func trashItemsAreNeverTrashedAgain() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Caches/plain.bin", bytes: 100)
        var plain = try h.admit("home/Library/Caches/plain.bin")
        var inTrash = plain
        inTrash.mustRemovePermanently = true
        plain.mustRemovePermanently = false
        let plan = await h.engine.plan([plain, inTrash], module: .cleanup, settings: DisposalSettings(alwaysTrash: true))
        #expect(plan.items.count == 2)
        #expect(plan.items[0].method == .moveToTrash)
        #expect(plan.items[1].method == .removePermanently)
    }

    @Test func singleFlightSerialisesRuns() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Caches/s1.bin", bytes: 100)
        try h.fx.file("home/Library/Caches/s2.bin", bytes: 100)
        let c1 = try h.admit("home/Library/Caches/s1.bin")
        let c2 = try h.admit("home/Library/Caches/s2.bin")
        let p1 = await h.engine.plan([c1], module: .cleanup, settings: DisposalSettings(alwaysTrash: false))
        let p2 = await h.engine.plan([c2], module: .cleanup, settings: DisposalSettings(alwaysTrash: false))
        async let r1: [DisposalEvent] = h.engine.execute(p1).reduce(into: []) { $0.append($1) }
        async let r2: [DisposalEvent] = h.engine.execute(p2).reduce(into: []) { $0.append($1) }
        let (e1, e2) = await (r1, r2)
        #expect(e1.contains { if case .finished = $0 { true } else { false } })
        #expect(e2.contains { if case .finished = $0 { true } else { false } })
        #expect(!h.fx.exists("home/Library/Caches/s1.bin"))
        #expect(!h.fx.exists("home/Library/Caches/s2.bin"))
        await h.engine.waitUntilIdle()
    }

    final class Clock: @unchecked Sendable {
        private let lock = NSLock()
        private var offset: TimeInterval = 0
        var now: Date { lock.withLock { Date().addingTimeInterval(offset) } }
        func advance(by seconds: TimeInterval) { lock.withLock { offset += seconds } }
    }
}
