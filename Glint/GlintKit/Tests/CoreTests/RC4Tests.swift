import Foundation
import Testing
@testable import GlintCore

@Suite struct RC4Tests {
    @Test func trashReceiptsRestoreAndFailClosed() async throws {
        let h = try DiskScannerTests.Harness()
        let fixture = try h.fx.dir("home")
        // Foundation can abbreviate /private/var back to the /var symlink.
        // Direct restore deliberately rejects symlinks in every component.
        let path = try #require(realpath(fixture.path, nil))
        defer { free(path) }
        let root = URL(fileURLWithPath: String(cString: path), isDirectory: true)
        let source = root.appending(path: "sample.pkg")
        let target = root.appending(path: "fixture-trash")
        let data = Data("fixture".utf8)
        try data.write(to: source)
        let blocked = JSONLDeletionLog(directory: source)
        let refused = await AutomationTrash.move(source, cache: false, run: UUID(), log: blocked) {
            try FileManager.default.moveItem(at: source, to: target)
            return target
        }
        #expect(refused.warning && !refused.moved)
        #expect(try Data(contentsOf: source) == data)

        let log = JSONLDeletionLog(directory: root.appending(path: "logs"))
        let result = await AutomationTrash.move(source, cache: false, run: UUID(), log: log) {
            try FileManager.default.moveItem(at: source, to: target)
            return target
        }
        #expect(result.moved && !result.warning)
        let read = await log.readHistory(days: 30)
        #expect(read.records.count == 2 && !read.damaged)
        var record = try #require(read.records.first { $0.phase == .result })
        #expect(record.outcome == .trashed && record.trashedPath == target.path)
        let url = try DisposalEngine.putBackDirectly(record, trashedPath: target.path)
        #expect(try Data(contentsOf: url) == data)
        record.restoredAt = Date()
        try await log.append(record)
        let protection = TrashProtection(await log.readHistory(days: 30))
        #expect(protection.wasRestored(record.fingerprint))
    }

    @Test func rateChangesAndReset() {
        let first = InterfaceSample(uptime: 1, counters: ["en0": (100, 400)])
        let second = InterfaceSample(uptime: 3, counters: ["en0": (500, 450)])
        #expect(second.rates(since: first) == .init(received: 200, sent: 25))
        #expect(InterfaceSample(uptime: 4, counters: ["en0": (1, 1)]).rates(since: second) == nil)
        #expect(InterfaceSample(uptime: 4, counters: ["en1": (500, 450)]).rates(since: second) == nil)
        #expect(InterfaceSample(uptime: 50, counters: second.counters).rates(since: second) == nil)
    }

    @Test func incrementalScanStillChecksReplacementsAndScope() async throws {
        let h = try DiskScannerTests.Harness()
        let home = try h.fx.dir("home")
        try h.fx.file("home/node_modules/extra", bytes: 8192, fill: 1)
        try h.fx.file("home/a", bytes: 8192, fill: 1)
        try h.fx.file("home/b", bytes: 8192, fill: 1)
        let scanner = ClutterScanner(policy: h.policy)
        func check(_ count: Int, reuse: Bool, skip: Bool) async throws {
            var request = ClutterRequest(duplicateMinimumBytes: 4096, findDuplicates: true, ignore: .empty())
            let session = ClutterSession()
            request.session = session
            request.skipBuildFolders = skip
            var actual = -1
            for await event in scanner.scan(request) {
                if case .finished(let result) = event { actual = result.duplicateGroups.flatMap(\.files).count }
            }
            #expect(actual == count)
            if reuse { #expect(session.reused > 0) }
        }
        try await check(2, reuse: false, skip: true)
        try await check(2, reuse: true, skip: true)
        try await check(3, reuse: true, skip: false)
        try Data(repeating: 2, count: 8192).write(to: home.appending(path: "b"), options: .atomic)
        try await check(0, reuse: false, skip: true)
    }

    @Test func pausedWorkerExitsOnCancellation() async throws {
        let session = ClutterSession()
        session.setPaused(true)
        let worker = Task.detached { session.proceed() }
        try await Task.sleep(for: .milliseconds(40))
        let start = ContinuousClock.now
        worker.cancel()
        let result = await worker.value
        #expect(!result && start.duration(to: .now) < .seconds(1))
    }
}
