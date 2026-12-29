import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// An uninstall unregisters the classic "open at login" entries of the app it moved to the Trash, and only those.
/// The disposal is a stub that reports every item trashed without touching a file (no real Trash in tests).
@Suite struct UninstallLoginItemTests {
    /// Plans every candidate as asked and reports it `.trashed` (or `.failed` for the paths in `failing`).
    final class StubTrashingDisposal: Disposing, Sendable {
        let failing: Set<String>
        /// Called when the run "moves" its items (the classic list then resolves its entries anew).
        let onExecute: @Sendable () -> Void
        init(failing: Set<String> = [], onExecute: @escaping @Sendable () -> Void = {}) {
            self.failing = failing
            self.onExecute = onExecute
        }
        func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan {
            DisposalPlan(runID: UUID(), module: module, createdAt: Date(),
                         items: candidates.map { PlannedDisposal(candidate: $0, method: $0.preferredDisposal) },
                         refused: [], needsAdmin: [], cloudSynced: [], estimatedBytes: 0, trashBoundBytes: 0)
        }
        func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent> {
            let failing = failing
            onExecute()
            return AsyncStream { continuation in
                let results = plan.items.map { item in
                    let failed = failing.contains(item.candidate.path)
                    return DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path,
                                              method: item.method, outcome: failed ? .failed : .trashed, freedBytes: 0,
                                              trashedPath: failed ? nil : "/fixture-trash/" + item.candidate.name,
                                              failure: failed ? .refused(.busy) : nil)
                }
                for r in results { continuation.yield(.item(r)) }
                continuation.yield(.finished(DisposalReport(runID: plan.runID, module: plan.module, startedAt: Date(), finishedAt: Date(),
                                                            results: results, freedBytes: 0, trashedBytes: 0)))
                continuation.finish()
            }
        }
        func waitUntilIdle() async {}
        func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL { throw GlintError.notFound(path: record.path) }
        func reconcile() async -> [DeletionRecord] { [] }
    }

    /// What an entry looks like once its bundle has moved; nil: the entry is no longer listed.
    typealias AfterMove = @Sendable (ClassicLoginItem) -> ClassicLoginItem?

    /// The classic list as a table; `remove` finds the entry by id in the list as it is now and can be told to fail.
    /// LaunchServices resolves an entry's URL at every snapshot, so after the bundle moved (`bundleMoved()`) every
    /// snapshot shows the entries as `afterMove` says: in the Trash, without a URL, or gone.
    final class StubClassicList: ClassicLoginItemAccess, Sendable {
        let items: Mutex<[ClassicLoginItem]>
        let removed = Mutex<[UInt32]>([])
        let fails: Bool
        let afterMove: AfterMove?
        private let moved = Mutex(false)

        init(_ items: [ClassicLoginItem], fails: Bool = false, afterMove: AfterMove? = nil) {
            self.items = Mutex(items)
            self.fails = fails
            self.afterMove = afterMove
        }

        func bundleMoved() { moved.withLock { $0 = true } }

        private func snapshot(of list: [ClassicLoginItem]) -> [ClassicLoginItem] {
            guard let afterMove, moved.withLock({ $0 }) else { return list }
            return list.compactMap(afterMove)
        }

        /// LaunchServices gives no list at all (set by a test before the plan is made).
        let unreadable = Mutex(false)

        func list() -> [ClassicLoginItem]? {
            unreadable.withLock { $0 } ? nil : items.withLock { snapshot(of: $0) }
        }

        func remove(_ item: ClassicLoginItem, accepting: (URL?) -> Bool) -> Result<Void, GlintError> {
            if fails { return .failure(.toolFailed(command: "LSSharedFileListItemRemove", status: -50, stderr: item.name)) }
            return items.withLock { list in
                guard snapshot(of: list).contains(where: { $0.itemID == item.itemID && accepting($0.url) }),
                      let index = list.firstIndex(where: { $0.itemID == item.itemID }) else {
                    return .failure(.notFound(path: item.name))
                }
                list.remove(at: index)
                removed.withLock { $0.append(item.itemID) }
                return .success(())
            }
        }
    }

    struct Harness {
        let lib: LibraryFixture
        let log: JSONLDeletionLog
        let classic: StubClassicList
        let uninstaller: Uninstaller
        let resources: [AppResource]

        init(quitOutcome: QuitOutcome = .quit, running: Bool = false, classicFails: Bool = false,
             afterMove: AfterMove? = nil,
             failingPaths: (LibraryFixture) -> Set<String> = { _ in [] }) async throws {
            lib = try LibraryFixture()
            log = JSONLDeletionLog(directory: lib.fx.root.appending(path: "logs"))
            let alpha = lib.alpha.url
            let classic = StubClassicList([
                ClassicLoginItem(itemID: 11, name: "Alpha", url: alpha),
                ClassicLoginItem(itemID: 12, name: "Alpha Helper", url: alpha.appending(path: "Contents/Library/LoginItems/Helper.app")),
                ClassicLoginItem(itemID: 13, name: "Alpha2", url: alpha.deletingLastPathComponent().appending(path: "Alpha.app2")),
                ClassicLoginItem(itemID: 14, name: "Alphabet", url: alpha.deletingLastPathComponent().appending(path: "Alpha.appendix")),
                ClassicLoginItem(itemID: 15, name: "Beta", url: lib.beta.url),
                ClassicLoginItem(itemID: 16, name: "Gone", url: nil),
            ], fails: classicFails, afterMove: afterMove)
            self.classic = classic
            let runningApps = running ? [RunningAppInfo(pid: 77, bundleID: "com.example.alpha", localizedName: "Alpha", bundleURL: alpha)] : []
            uninstaller = Uninstaller(policy: lib.policy, environment: lib.fx.environment(),
                                      disposal: StubTrashingDisposal(failing: failingPaths(lib), onExecute: { classic.bundleMoved() }),
                                      processes: StubProcesses(running: runningApps, quitOutcome: quitOutcome),
                                      tools: StubTools(loaded: [:]), log: log, ignoreStore: InMemoryIgnoreStore(),
                                      classic: classic, quitTimeout: .milliseconds(10))
            let finder = lib.finder()
            let index = try await finder.buildIndex()
            resources = await finder.resources(for: lib.alpha, in: index, catalog: [lib.alpha, lib.beta], ignore: .empty())
        }

        var bundleOnly: [AppResource] { resources.filter { $0.kind == .bundle } }
        var bundlePath: String { EngineEnvironment.normalized(lib.alpha.url.path(percentEncoded: false)) }

        func run(_ plan: UninstallPlan) async throws -> UninstallReport {
            var report: UninstallReport?
            for await event in uninstaller.execute(plan) { if case .finished(let r) = event { report = r } }
            return try #require(report)
        }
    }

    @Test func thePlanListsTheEntriesThatOpenTheAppOrSomethingInsideIt() async throws {
        // Arrange
        let h = try await Harness()
        let selection = UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)
        // Act
        let plan = await h.uninstaller.makePlan([selection], mode: .uninstall)
        // Assert
        #expect(plan.loginItems.map(\.item.itemID) == [11, 12])
        #expect(plan.loginItems.allSatisfy { $0.appID == h.lib.alpha.id })
    }

    @Test func anUninstallUnregistersTheAppsEntriesAndRecordsIntentAndResult() async throws {
        let h = try await Harness()
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)], mode: .uninstall)
        let report = try await h.run(plan)
        #expect(h.classic.removed.withLock { $0 } == [11, 12])
        #expect(report.loginItemResults.map(\.outcome) == [.unregistered, .unregistered])
        #expect(h.classic.list()?.map(\.itemID) == [13, 14, 15, 16])   // unrelated entries stay
        let records = await h.log.recent(days: 1).filter {
            if case .tool(.unregisterClassicLoginItem) = $0.method { true } else { false }
        }
        #expect(records.filter { $0.phase == .intent }.count == 2)
        #expect(records.filter { $0.phase == .result }.allSatisfy { $0.outcome == .removed })
        #expect(records.filter { $0.phase == .result }.count == 2)
        #expect(!report.notes.contains(UninstallToken.loginItemNotUnregistered))
    }

    @Test func aSkippedAppKeepsItsEntries() async throws {
        let h = try await Harness(quitOutcome: .timedOut, running: true)
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)], mode: .uninstall)
        let report = try await h.run(plan)
        #expect(h.classic.removed.withLock { $0 }.isEmpty)
        #expect(report.loginItemResults.map(\.outcome) == [.kept, .kept])
        #expect(report.skippedApps.map(\.appID) == [h.lib.alpha.id])
    }

    @Test func aBundleThatDidNotReachTheTrashKeepsItsEntries() async throws {
        let h = try await Harness(failingPaths: { [EngineEnvironment.normalized($0.alpha.url.path(percentEncoded: false))] })
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)], mode: .uninstall)
        let report = try await h.run(plan)
        #expect(h.classic.removed.withLock { $0 }.isEmpty)
        #expect(report.loginItemResults.map(\.outcome) == [.kept, .kept])
    }

    @Test func resetAndLeftoversModesNeverTouchTheEntries() async throws {
        let h = try await Harness()
        let selection = UninstallSelection(subject: .app(h.lib.alpha), resources: h.resources)
        let reset = await h.uninstaller.makePlan([selection], mode: .reset)
        let leftovers = await h.uninstaller.makePlan([selection], mode: .leftovers)
        #expect(reset.loginItems.isEmpty && leftovers.loginItems.isEmpty)
        _ = try await h.run(reset)
        #expect(h.classic.removed.withLock { $0 }.isEmpty)
    }

    @Test func anAppWhoseBundleIsNotSelectedListsNoEntries() async throws {
        let h = try await Harness()
        let caches = h.resources.filter { $0.kind == .caches }
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: caches)], mode: .uninstall)
        #expect(plan.loginItems.isEmpty)
    }

    @Test func aFailedUnregisterIsAReportedPartialResultWithTheSettingsNote() async throws {
        let h = try await Harness(classicFails: true)
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)], mode: .uninstall)
        let report = try await h.run(plan)
        #expect(report.completedApps == [h.lib.alpha.id])
        #expect(report.disposal.results.map(\.outcome) == [.trashed])
        #expect(report.loginItemResults.map(\.outcome) == [.failed, .failed])
        #expect(report.notes.contains(UninstallToken.loginItemNotUnregistered))
        let results = await h.log.recent(days: 1).filter { $0.phase == .result }
        #expect(results.filter { $0.outcome == .failed }.count == 2)
    }

    @Test func anAppWhoseBundleThePlanDoesNotMoveListsNoEntries() async throws {
        // Arrange: the bundle is selected, but the plan refused it (it is not among the paths the run moves)
        let h = try await Harness()
        let selection = UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)

        // Act
        let refused = UninstallLoginItems.planned([selection], mode: .uninstall, entries: h.classic.list(), disposedPaths: [])
        let moved = UninstallLoginItems.planned([selection], mode: .uninstall, entries: h.classic.list(), disposedPaths: [h.bundlePath])

        // Assert: the sheet promises an unregistration only for a bundle the run really moves
        #expect(refused.isEmpty)
        #expect(moved.map(\.item.itemID) == [11, 12])
    }

    @Test func aListThatCannotBeReadAtPlanTimeSendsTheUserToTheLoginItemsSettings() async throws {
        // Arrange: LaunchServices gives no list, so the plan cannot name the app's entries
        let h = try await Harness()
        h.classic.unreadable.withLock { $0 = true }
        let selection = UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)

        // Act
        let plan = await h.uninstaller.makePlan([selection], mode: .uninstall)
        let report = try await h.run(plan)
        let reset = await h.uninstaller.makePlan([selection], mode: .reset)

        // Assert: nothing is promised, nothing is unregistered, and the user is told where to look
        #expect(plan.loginItems.isEmpty && plan.loginItemsUnknown)
        #expect(report.loginItemResults.isEmpty)
        #expect(report.notes.filter { $0 == UninstallToken.openLoginItemsSettings }.count == 1)
        #expect(!reset.loginItemsUnknown)
    }

    // MARK: After the move (LaunchServices resolves the entries again once the bundle is in the Trash)

    /// The stub disposal reports the bundle at "/fixture-trash/<name>": the entries follow it there.
    private static let followsTheBundleToTheTrash: AfterMove = { entry in
        switch entry.itemID {
        case 11: ClassicLoginItem(itemID: 11, name: entry.name, url: URL(filePath: "/fixture-trash/Alpha.app", directoryHint: .isDirectory))
        case 12: ClassicLoginItem(itemID: 12, name: entry.name,
                                  url: URL(filePath: "/fixture-trash/Alpha.app/Contents/Library/LoginItems/Helper.app"))
        default: entry
        }
    }

    @Test func entriesThatFollowTheBundleToTheTrashAreStillUnregistered() async throws {
        // Arrange
        let h = try await Harness(afterMove: Self.followsTheBundleToTheTrash)
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)], mode: .uninstall)

        // Act
        let report = try await h.run(plan)

        // Assert
        #expect(h.classic.removed.withLock { $0 } == [11, 12])
        #expect(report.loginItemResults.map(\.outcome) == [.unregistered, .unregistered])
        #expect(!report.notes.contains(UninstallToken.loginItemNotUnregistered))
        #expect(h.classic.list()?.map(\.itemID) == [13, 14, 15, 16])
    }

    @Test func entriesThatResolveToNothingAfterTheMoveAreStillUnregistered() async throws {
        // Arrange: once the bundle is gone from its place the entries have no URL at all
        let h = try await Harness(afterMove: { entry in
            [11, 12].contains(entry.itemID) ? ClassicLoginItem(itemID: entry.itemID, name: entry.name, url: nil) : entry
        })
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)], mode: .uninstall)

        // Act
        let report = try await h.run(plan)

        // Assert: by id only; the unrelated entry that never had a URL (16) stays
        #expect(h.classic.removed.withLock { $0 } == [11, 12])
        #expect(report.loginItemResults.map(\.outcome) == [.unregistered, .unregistered])
        #expect(h.classic.list()?.map(\.itemID) == [13, 14, 15, 16])
    }

    @Test func anEntryThatPointsElsewhereOrIsGoneByThenIsLeftAloneAndIsNotAFailure() async throws {
        // Arrange: entry 11 now opens another app that is not in a Trash; entry 12 is no longer listed
        let h = try await Harness(afterMove: { entry in
            switch entry.itemID {
            case 11: ClassicLoginItem(itemID: 11, name: entry.name, url: URL(filePath: "/Applications/Elsewhere.app", directoryHint: .isDirectory))
            case 12: nil
            default: entry
            }
        })
        let plan = await h.uninstaller.makePlan([UninstallSelection(subject: .app(h.lib.alpha), resources: h.bundleOnly)], mode: .uninstall)

        // Act
        let report = try await h.run(plan)

        // Assert
        #expect(h.classic.removed.withLock { $0 }.isEmpty)
        #expect(report.loginItemResults.map(\.outcome) == [.kept, .kept])
        #expect(!report.notes.contains(UninstallToken.loginItemNotUnregistered))
    }

    @Test func afterTheMoveAnEntryIsTheAppsWhenItHasNoURLItsOldURLOrAPlaceInATrash() {
        // Arrange
        let planned = ClassicLoginItem(itemID: 1, name: "Foo", url: URL(filePath: "/Applications/Foo.app", directoryHint: .isDirectory))
        let trashed = [URL(filePath: "/Users/me/.Trash/Foo 2.app", directoryHint: .isDirectory)]
        func accepted(_ path: String?, trashedBundles: [URL] = trashed) -> Bool {
            UninstallLoginItems.isStillTheAppsEntry(path.map { URL(filePath: $0) }, planned: planned, trashedBundles: trashedBundles)
        }

        // Assert
        #expect(accepted(nil))
        #expect(accepted("/Applications/Foo.app/"))
        #expect(accepted("/Users/me/.Trash/Foo 2.app"))                            // where the run put it (renamed)
        #expect(accepted("/Users/me/.Trash/Foo 2.app/Contents/Library/LoginItems/H.app"))
        #expect(accepted("/Users/me/.Trash/Foo.app", trashedBundles: []))          // a route that gave no Trash path
        #expect(accepted("/Volumes/Data/.Trashes/501/Foo.app", trashedBundles: []))
        #expect(!accepted("/Applications/Elsewhere.app"))
        #expect(!accepted("/Users/me/.Trash/Elsewhere.app"))
        #expect(!accepted("/Users/me/.Trash/Foo 2.app2"))
        #expect(!accepted("/Users/me/Trash notes/Foo.app", trashedBundles: []))
    }

    // MARK: Matching

    @Test func matchingIsPathComponentSafe() {
        let bundle = URL(filePath: "/Applications/Foo.app", directoryHint: .isDirectory)
        func item(_ path: String?) -> ClassicLoginItem { ClassicLoginItem(itemID: 1, name: "x", url: path.map { URL(filePath: $0) }) }
        #expect(ClassicLoginItemTarget.points(item("/Applications/Foo.app"), into: bundle))
        #expect(ClassicLoginItemTarget.points(item("/Applications/Foo.app/"), into: bundle))
        #expect(ClassicLoginItemTarget.points(item("/Applications/Foo.app/Contents/Library/LoginItems/H.app"), into: bundle))
        #expect(ClassicLoginItemTarget.points(item("/Applications/Other/../Foo.app"), into: bundle))
        #expect(!ClassicLoginItemTarget.points(item("/Applications/Foo.app2"), into: bundle))
        #expect(!ClassicLoginItemTarget.points(item("/Applications/Foo.appendix"), into: bundle))
        #expect(!ClassicLoginItemTarget.points(item("/Applications"), into: bundle))
        #expect(!ClassicLoginItemTarget.points(item(nil), into: bundle))
        #expect(!ClassicLoginItemTarget.points(ClassicLoginItem(itemID: 2, name: "web", url: URL(string: "https://example.com/Applications/Foo.app")), into: bundle))
    }
}
