// Adapted from skjing123-sketch/Effi v0.1.1 · ModelTests.swift (used with permission).
import XCTest
import GlintCore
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
