import Foundation
import Testing
@testable import GlintCore

private actor RejectHistory: DeletionLogging {
    let phase: DeletionPhase
    var saved: [DeletionRecord] = []
    init(_ phase: DeletionPhase) { self.phase = phase }
    func append(_ record: DeletionRecord) async throws(GlintError) {
        if record.phase == phase { throw .posix(code: ENOSPC, operation: "write", path: "test-log") }
        saved.append(record)
    }
    func recent(days: Int) async -> [DeletionRecord] { saved }
}

@Suite struct BetaHistoryTests {
    @Test(arguments: [DeletionPhase.intent, .result])
    func cannotLoseReceiptsSilently(_ phase: DeletionPhase) async throws {
        let h = try DisposalEngineTests.Harness()
        let log = RejectHistory(phase)
        let engine = DisposalEngine(policy: h.policy, ignoreStore: h.ignore, log: log)
        let paths = ["home/Library/Caches/a", "home/Library/Caches/b"]
        let urls = try paths.map { try h.fx.file($0, bytes: 300) }
        let candidates = try paths.map { try h.admit($0) }
        let plan = await engine.plan(candidates, module: .cleanup, settings: DisposalSettings(alwaysTrash: false))
        var items: [DisposalItemResult] = []
        for await event in engine.execute(plan) { if case .item(let r) = event { items.append(r) } }
        #expect(items.count == 2)
        #expect(items.first?.outcome == (phase == .intent ? .failed : .removed))
        #expect((items.first?.historyWriteFailed == true) == (phase == .result))
        #expect(items.last?.outcome == .skipped)
        #expect(FileManager.default.fileExists(atPath: urls[0].path) == (phase == .intent))
        #expect(FileManager.default.fileExists(atPath: urls[1].path))
    }

    @Test func missingPrivilegedIntentPreventsQuitAndRemoval() async throws {
        let h = try await UninstallerTests.Harness(running: true)
        let engine = DisposalEngine(policy: h.lib.policy, ignoreStore: h.ignore, log: h.log)
        let removing = Uninstaller(policy: h.lib.policy, environment: h.lib.fx.environment(), disposal: engine,
                                   processes: h.processes, tools: h.tools, log: RejectHistory(.intent),
                                   ignoreStore: h.ignore, privileged: FailingPrivileged(),
                                   settings: { DisposalSettings(alwaysTrash: false) })
        var plan = await removing.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.regenerable)], mode: .uninstall)
        let root = try h.lib.policy.makeRoot(.appFolder(.userApplications)).get()
        let candidate = try #require(removing.privilegedCandidate(h.resources[0], root: root, origin: .application(bundleID: "com.example.alpha", kind: .bundle)))
        plan.privileged = [PrivilegedItem(appID: h.lib.alpha.id, candidate: candidate, kind: .appBundle)]
        var result: UninstallReport?
        for await event in removing.execute(plan) { if case .finished(let r) = event { result = r } }
        let report = try #require(result)
        #expect(report.privilegedResults.isEmpty && report.completedApps.isEmpty)
        #expect(report.skippedApps.first?.reason == UninstallToken.historyUnavailable)
        #expect(h.processes.state.withLock { $0.quitRequests.isEmpty })
        #expect(h.tools.commands.withLock { $0.isEmpty })
    }

    @Test func interruptedJournalPreservesBothSidesOfATornWrite() async throws {
        let h = try DisposalEngineTests.Harness()
        _ = try h.fx.file("home/Library/Caches/test.log", bytes: 16)
        let candidate = try h.admit("home/Library/Caches/test.log")
        let first = DeletionRecord(ts: Date(), runID: UUID(), phase: .intent, module: .cleanup,
                                   origin: candidate.origin, path: candidate.path, fingerprint: candidate.fingerprint,
                                   bytes: 16, method: .moveToTrash)
        try await h.log.append(first)
        let directory = h.fx.root.appending(path: "logs")
        let journal = try #require(FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).first)
        let file = try FileHandle(forWritingTo: journal)
        try file.seekToEnd()
        try file.write(contentsOf: Data("{\"partial\":".utf8))
        try file.close()
        let cold = JSONLDeletionLog(directory: directory)
        var next = first
        next.runID = UUID()
        next.phase = .result
        next.outcome = .skipped
        try await cold.append(next)
        let records = await cold.recent(days: 30)
        #expect(records.map(\.runID) == [next.runID, first.runID])
        #expect(await h.engine.reconcile().map(\.runID) == [first.runID])
    }

    @Test func betaOneLogAndReplacedEntryAfterRestart() async throws {
        let h = try DisposalEngineTests.Harness()
        let path = "home/Library/Caches/item"
        let url = try h.fx.file(path, bytes: 200)
        let candidate = try h.admit(path)
        let trash = try h.fx.dir("trash").appending(path: "item")
        try FileManager.default.moveItem(at: url, to: trash)
        var receipt = DeletionRecord(ts: Date(), runID: UUID(), phase: .result, module: .cleanup,
                                     origin: candidate.origin, path: candidate.path, fingerprint: candidate.fingerprint,
                                     bytes: 200, method: .moveToTrash, outcome: .trashed, trashedPath: EngineEnvironment.normalized(trash.path(percentEncoded: false)))
        try await h.log.append(receipt)
        let cold = JSONLDeletionLog(directory: h.fx.root.appending(path: "logs"))
        let legacy = try #require(await cold.recent(days: 30).first)
        #expect(legacy.restoredAt == nil)
        #expect(await h.engine.missingTrashEntries([legacy]).isEmpty)
        _ = try await h.engine.putBack(legacy)
        #expect(await h.engine.missingTrashEntries([legacy]) == [legacy])
        _ = try h.fx.file("trash/item", bytes: 12)
        #expect(await h.engine.missingTrashEntries([legacy]) == [legacy])
        receipt.restoredAt = Date()
        try await cold.append(receipt)
        let restarted = JSONLDeletionLog(directory: h.fx.root.appending(path: "logs"))
        let receipts = await restarted.recent(days: 30)
        #expect(receipts.count == 2 && receipts.first?.restoredAt != nil)
        #expect(try Data(contentsOf: url).count == 200)
        #expect(try Data(contentsOf: trash).count == 12)
    }
}
