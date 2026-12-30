// Adapted from skjing123-sketch/Effi v0.1.1 · ModelTests.swift (used with permission).
import XCTest
import GlintCore
import GlintAutomationCore
@testable import GlintAutomation

final class ModelTests: XCTestCase {
    @MainActor
    private func sandbox(_ work: @MainActor (AutomationModel, URL, UserDefaults) async throws -> Void) async throws {
        let suite = "net.glintfixture.rules." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(suite, isDirectory: true)
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: false)
        defer {
            try? FileManager.default.removeItem(at: base)
            defaults.removePersistentDomain(forName: suite)
        }
        let model = AutomationModel(defaults: defaults, loadExclusions: { .empty(loadedAt: Date()) })
        model.runningApps = { [] }
        try await work(model, base, defaults)
    }

    @MainActor
    func testControlIsOptInOnUpgradeAndIndependentForEachApp() throws {
        var old = Preferences()
        old.connected = ["a", "b"]
        old.autoSave = true
        var prefs = try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(old))
        XCTAssertFalse(prefs.allowsControl("a"))
        prefs.allowControl(true, for: "a")
        XCTAssertTrue(prefs.allowsControl("a"))
        XCTAssertFalse(prefs.allowsControl("b"))
        prefs.allowControl(false, for: "a")
        XCTAssertFalse(prefs.allowsControl("a"))
    }

    @MainActor
    func testRetryOneItemInOlderBatchAndPreserveNewerBatch() async throws {
        try await sandbox { model, base, defaults in
            let journal = base.appending(path: ".journal")
            model.installRecovery(at: journal)
            var batches = [UndoBatch]()
            for i in 0..<2 {
                for j in 0..<2 {
                    let file = base.appending(path: "fixture-\(i)-\(j).zip")
                    try Data(file.lastPathComponent.utf8).write(to: file)
                    try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-900)], ofItemAtPath: file.path)
                }
                let moves = Organizer().move(try Organizer().preview(root: base), root: base)
                XCTAssertEqual(moves.filter(\.success).count, 2)
                batches.append(UndoBatch(root: base, date: Date(), moves: moves))
            }
            model.undoBatches = batches
            let first = batches[0].moves[0]
            let second = batches[0].moves[1]
            let collision = Data("keep this file".utf8)
            try collision.write(to: second.source, options: .withoutOverwriting)
            @MainActor func runUndo() async throws {
                model.undo(batchID: first.id, only: second.id)
                for _ in 0..<300 where model.running { try await Task.sleep(for: .milliseconds(10)) }
                XCTAssertFalse(model.running)
            }
            try await runUndo()
            XCTAssertEqual(try Data(contentsOf: second.source), collision)
            XCTAssertEqual(model.undoBatches[0].moves.count, 2)
            try FileManager.default.removeItem(at: second.source)
            try await runUndo()
            XCTAssertEqual(try Data(contentsOf: second.source), Data(second.source.lastPathComponent.utf8))
            let next = AutomationModel(defaults: defaults, loadExclusions: { .empty() })
            next.installRecovery(at: journal)
            XCTAssertEqual(next.undoBatches.map { $0.moves.map(\.id) }, [[first.id], batches[1].moves.map(\.id)])
        }
    }

    @MainActor
    func testInterruptedUndoKeepsOnlyOutstandingFiles() async throws {
        try await sandbox { model, base, defaults in
            let journal = base.appending(path: ".journal")
            model.installRecovery(at: journal)
            for name in ["first.zip", "second.zip"] {
                let url = base.appending(path: name)
                try Data(name.utf8).write(to: url)
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-800)], ofItemAtPath: url.path)
            }
            let moves = Organizer().move(try Organizer().preview(root: base), root: base)
            XCTAssertEqual(moves.count, 2)
            let batch = UndoBatch(root: base, date: Date(), moves: moves)
            let saved = await model.checkpoint([batch], undoing: moves[0].id)
            XCTAssertTrue(saved)
            XCTAssertFalse(try moves[0].undoCompleted(root: base))
            XCTAssertTrue(try XCTUnwrap(Organizer().undo([moves[0]], root: base).first).success)
            let next = AutomationModel(defaults: defaults, loadExclusions: { .empty() })
            next.installRecovery(at: journal)
            XCTAssertFalse(next.journalBlocked)
            XCTAssertEqual(next.lastUndo?.moves.map(\.id), [moves[1].id])
            next.installRecovery(at: journal)
            XCTAssertEqual(next.lastUndo?.moves.count, 1)
            try Data("bad".utf8).write(to: journal)
            next.installRecovery(at: journal)
            XCTAssertTrue(next.journalBlocked)
            next.archiveBlockedJournal()
            XCTAssertFalse(next.journalBlocked)
            XCTAssertNil(next.lastUndo)
            XCTAssertTrue(FileManager.default.fileExists(atPath: moves[1].destination.path))
        }
    }

    @MainActor
    func testRecoveryAfterRenameAndCorruptJournal() async throws {
        try await sandbox { model, base, defaults in
            let journal = base.appending(path: ".journal")
            model.installRecovery(at: journal)
            let source = base.appending(path: "example.zip")
            try Data("item".utf8).write(to: source)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-800)], ofItemAtPath: source.path)
            let item = try XCTUnwrap(Organizer().preview(root: base).first)
            let checkpointed = await model.checkpoint([], pending: PendingOrganization(item))
            XCTAssertTrue(checkpointed)
            XCTAssertNil(try PendingOrganization(item).recover())
            let result = try XCTUnwrap(Organizer().move([item], root: base).first)
            XCTAssertTrue(result.success)
            let next = AutomationModel(defaults: defaults, loadExclusions: { .empty(loadedAt: Date()) })
            next.runningApps = { [] }
            next.preferences.autoSort = true
            next.installRecovery(at: journal)
            XCTAssertFalse(next.preferences.autoSort)
            XCTAssertEqual(next.lastUndo?.moves.first?.destination, result.destination)
            next.installRecovery(at: journal)
            XCTAssertEqual(next.undoBatches.count, 1)
            try Data("replacement".utf8).write(to: result.destination, options: .atomic)
            XCTAssertThrowsError(try PendingOrganization(item).recover())
            try Data("bad journal".utf8).write(to: journal)
            next.installRecovery(at: journal)
            XCTAssertTrue(next.journalBlocked)
            XCTAssertEqual(try Data(contentsOf: result.destination), Data("replacement".utf8))
        }
    }

    @MainActor
    func testReadDoesNotBlockShellAndStopCancelsRemainingWork() async throws {
        try await sandbox { model, _, _ in
            var blocked = false
            var completed = false
            model.onBusy = { blocked = $0 }
            model.run("read") {
                try? await Task.sleep(for: .seconds(1))
                guard model.beginMutation() else { return }
                completed = true
            }
            try await Task.sleep(for: .milliseconds(40))
            XCTAssertFalse(blocked)
            model.stop()
            for _ in 0..<100 where model.running { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertFalse(model.running)
            XCTAssertFalse(completed)
            XCTAssertFalse(blocked)
            model.conservingPower = { true }
            model.preferences.autoSave = true
            model.lastBackgroundCycle = model.now
            model.cycle()
            XCTAssertFalse(model.running)
            XCTAssertGreaterThan(try XCTUnwrap(model.nextCheck).timeIntervalSinceNow, 280)
        }
    }

    @MainActor
    func testSafeDefaultsAndPausePersistence() async throws {
        try await sandbox { model, _, defaults in
            XCTAssertFalse(model.preferences.autoSort)
            XCTAssertFalse(model.policy.autoSave)
            XCTAssertFalse(model.policy.autoClose)
            XCTAssertTrue(model.preferences.connected.isEmpty)
            XCTAssertTrue(model.preferences.quitAllowed.isEmpty)
            XCTAssertNil(model.preferences.root)
            XCTAssertNil(model.preferences.downloads)
            XCTAssertEqual(model.policy.idleAfter, 86400)
            model.preferences.autoSave = true
            model.preferences.autoClose = true
            model.preferences.paused = true
            let next = AutomationModel(defaults: defaults, loadExclusions: { .empty(loadedAt: Date()) })
            next.runningApps = { [] }
            XCTAssertTrue(next.preferences.paused)
            XCTAssertFalse(next.policy.autoClose)
            XCTAssertFalse(next.policy.autoSave)
            next.preferences.paused = false
            XCTAssertTrue(next.policy.autoClose)
            XCTAssertTrue(next.policy.autoSave)
        }
    }

    @MainActor
    func testAutomaticMoveNeedsTwoMatchingScansAndUndoSurvivesRestart() async throws {
        try await sandbox { model, base, defaults in
            let url = base.appendingPathComponent("테스트.zip")
            func write(_ value: String) throws {
                try Data(value.utf8).write(to: url, options: .atomic)
                try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)],
                                                      ofItemAtPath: url.path)
            }
            try write("first")
            model.preferences.root = base
            model.preferences.rootIdentity = model.identity(base)
            model.preferences.autoSort = true
            await model.readFiles(automatic: true)
            XCTAssertEqual(model.files.count, 1)
            try write("second")
            await model.readFiles(automatic: true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            model.preferences.paused = true
            await model.readFiles(automatic: true)
            XCTAssertNil(model.lastUndo)
            model.preferences.paused = false
            await model.readFiles(automatic: true)
            XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
            await model.readFiles(automatic: true)
            XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
            let next = AutomationModel(defaults: defaults, loadExclusions: { .empty(loadedAt: Date()) })
            next.runningApps = { [] }
            let moved = try XCTUnwrap(next.lastUndo?.moves.first)
            XCTAssertEqual(try Data(contentsOf: moved.destination), Data("second".utf8))
            next.undo()
            for _ in 0..<150 where next.busy != nil {
                try await Task.sleep(for: .milliseconds(30))
            }
            XCTAssertNil(next.busy)
            XCTAssertEqual(try Data(contentsOf: url), Data("second".utf8))
            XCTAssertFalse(next.preferences.autoSort)
            XCTAssertNil(next.lastUndo)
        }
    }

    @MainActor
    func testIgnoredPathsAndFailedListBlockAutomaticMove() async throws {
        try await sandbox { _, base, defaults in
            let path = base.appendingPathComponent("Private.zip")
            try Data("do not move".utf8).write(to: path)
            try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-600)], ofItemAtPath: path.path)
            let rule = IgnoreRule(addedFrom: .clutter, target: .path(path.path))
            for failed in [false, true] {
                let model = AutomationModel(defaults: defaults, loadExclusions: {
                    if failed { throw CocoaError(.fileReadNoPermission) }
                    return IgnoreMatcher(rules: [rule], loadedAt: Date())
                })
                model.runningApps = { [] }
                model.preferences.root = base
                model.preferences.rootIdentity = model.identity(base)
                model.preferences.autoSort = true
                await model.readFiles(automatic: true)
                await model.readFiles(automatic: true)
                XCTAssertEqual(model.files.count, 0)
                XCTAssertNil(model.lastUndo)
                XCTAssertEqual(try Data(contentsOf: path), Data("do not move".utf8))
            }
        }
    }

    @MainActor
    func testInactiveAutomationDoesNotPoll() async throws {
        try await sandbox { model, _, _ in
            model.runningApps = { XCTFail("Unexpected app inventory"); return [] }
            model.cycle()
            XCTAssertNil(model.busy)
            model.preferences.autoClose = true
            model.preferences.paused = true
            model.cycle()
            XCTAssertNil(model.busy)
            model.preferences.paused = false
            model.canStart = { false }
            model.cycle()
            XCTAssertNil(model.busy)
        }
    }

    @MainActor
    func testChangedFolderDisablesSorting() async throws {
        try await sandbox { model, base, _ in
            model.preferences.root = base
            model.preferences.rootIdentity = "wrong"
            model.preferences.autoSort = true
            await model.readFiles(automatic: true)
            XCTAssertFalse(model.preferences.autoSort)
            XCTAssertNil(model.filesChecked)
            XCTAssertTrue(model.events.first?.warning == true)
        }
    }
}
