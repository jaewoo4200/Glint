import Foundation
import Testing
@testable import GlintCore

@Suite struct BetaFourSafetyTests {
    private func receipt(_ c: Candidate, days: Int) -> DeletionRecord {
        DeletionRecord(ts: Date().addingTimeInterval(-Double(days) * 86400), runID: UUID(), phase: .result,
                       module: .cleanup, origin: c.origin, path: c.path, fingerprint: c.fingerprint,
                       bytes: 12, method: .moveToTrash, outcome: .trashed, trashedPath: "fixture")
    }

    @Test func historyProtectionAtScanPlanAndExecution() async throws {
        let h = try DisposalEngineTests.Harness()
        let p = "home/Library/Caches/test"
        try h.fx.file(p)
        var c = try h.admit(p)
        c.origin = .junk(category: "userTrash")
        c.mustRemovePermanently = true
        let initial = await h.engine.plan([c], module: .cleanup, settings: .init())
        #expect(initial.items.isEmpty && initial.refused.count == 1)
        for offset in stride(from: 0, through: 35, by: 5) {
            var other = receipt(c, days: offset)
            other.fingerprint.inode += 100
            try await h.log.append(other)
        }
        let plan = await h.engine.plan([c], module: .cleanup, settings: .init())
        #expect(plan.items.count == 1)
        var intent = receipt(c, days: 0)
        intent.phase = .intent
        intent.outcome = nil
        try await h.log.append(intent)
        let read = await h.log.readHistory(days: 30)
        #expect(read.complete && !TrashProtection(read).permits(c))
        let blocked = await h.engine.plan([c], module: .cleanup, settings: .init())
        #expect(blocked.items.isEmpty)
        var results = [DisposalItemResult]()
        for await e in h.engine.execute(plan) { if case .item(let r) = e { results.append(r) } }
        #expect(results.first?.outcome == .skipped)
        #expect(results.first?.failure == .refused(.protectedUserData("trashHistory")))
        #expect(h.fx.exists(p))
    }

    @Test func missingCorruptAndExpiredMonths() async throws {
        let h = try DisposalEngineTests.Harness()
        try h.fx.file("home/Library/Caches/test")
        let c = try h.admit("home/Library/Caches/test")
        let dir = h.fx.root.appending(path: "logs")
        let cold = JSONLDeletionLog(directory: dir)
        let empty = await cold.readHistory(days: 30)
        #expect(!empty.complete && !empty.damaged)
        try await h.log.append(receipt(c, days: 140))
        try await h.log.append(receipt(c, days: 0))
        #expect(await cold.recent(days: 365).count == 2)
        #expect(await cold.expireHistory(keepingDays: 7) == false)
        #expect(await cold.expireHistory(keepingDays: 90))
        #expect(await cold.recent(days: 365).count == 1)
        let file = try #require(FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil).first)
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("torn".utf8))
        try handle.close()
        let bad = await cold.readHistory(days: 30)
        #expect(bad.records.count == 1 && bad.damaged && !bad.complete)
        #expect(!TrashProtection(bad).permits(c))
        try h.fx.file("keep", bytes: 10)
        try h.fx.symlink("logs/deletions-2000-01.jsonl", to: "../keep")
        #expect(await cold.expireHistory(keepingDays: 30) == false)
        #expect(h.fx.exists("keep") && h.fx.exists("logs/deletions-2000-01.jsonl"))
    }

    @Test func presetRecheckedAfterReview() async throws {
        let h = try DisposalEngineTests.Harness()
        let path = "home/Library/Caches/test"
        try h.fx.file(path)
        let c = try h.admit(path)
        #expect(CleanupPreset.standard.allowedMethod(for: c) == .removePermanently)
        #expect(CleanupPreset.safe.allowedMethod(for: c) == .moveToTrash)
        let plan = await h.engine.plan([c], module: .cleanup, settings: .init(alwaysTrash: false))
        let engine = DisposalEngine(policy: h.policy, ignoreStore: h.ignore, log: h.log, currentPreset: { .safe })
        for await e in engine.execute(plan) { if case .item(let r) = e { #expect(r.outcome == .skipped) } }
        #expect(h.fx.exists(path))
    }

    @Test func previousExclusionsSurviveRelaunch() async throws {
        let h = try DisposalEngineTests.Harness()
        let url = h.fx.root.appending(path: "ignore.json")
        let rule = IgnoreRule(addedFrom: .cleanup, target: .path(h.fx.canonicalRoot + "/home/Library/Caches/test"))
        try await IgnoreListStore(url: url).add([rule])
        let older = try Data(contentsOf: url)
        let reloaded = try await IgnoreListStore(url: url).load()
        #expect(reloaded.isIgnored(path: h.fx.canonicalRoot + "/home/Library/Caches/test"))
        #expect(try Data(contentsOf: url) == older)
    }

    @Test func compareTwoFolderScans() async throws {
        let h = try DiskScannerTests.Harness()
        try h.fx.file("home/TestPrivate/Library/Developer/Xcode/a", bytes: 4096)
        try h.fx.file("home/.cache/huggingface/fixture", bytes: 8192)
        let first = try await h.scanHome()
        let old = try #require(await SpaceGrowth.analyze(first, volume: "mock", access: .denied))
        try h.fx.file("home/TestPrivate/Library/Developer/Xcode/b", bytes: 65536)
        let next = try await h.scanHome()
        let value = try #require(await SpaceGrowth.analyze(next, volume: "mock", access: .denied))
        let folder = try #require(value.changes(since: old.snapshot, groups: false).first)
        #expect(folder.name == "TestPrivate" && folder.bytes == 65536)
        #expect(value.changes(since: old.snapshot, groups: true).first?.name == "Xcode")
        #expect(value.snapshot.groups["AI"] == 8192)
        #expect(value.snapshot.groups.values.reduce(0, +) == value.snapshot.bytes)
        let stored = String(decoding: try JSONEncoder().encode(value.snapshot), as: UTF8.self)
        #expect(!stored.contains("TestPrivate") && !stored.contains("huggingface") && !stored.contains("GlintTests"))
        let changed = try #require(await SpaceGrowth.analyze(next, volume: "mock", access: .granted))
        #expect(!changed.comparable(to: value.snapshot))
        let other = try #require(await SpaceGrowth.analyze(next, volume: "ssd", access: .denied))
        #expect(!other.comparable(to: value.snapshot))
    }
}
