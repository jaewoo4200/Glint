import Darwin
import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// Doubles for the three services the self remover drives, recording what it asked.
final class SelfRemovalDoubles: Sendable {
    let helperStatus: Mutex<HelperStatus>
    let helperAfterUnregister: HelperStatus
    let storedKeys: Mutex<Set<AssistantProvider>>
    let withdrawn = Mutex<[UserNoticeKind]>([])
    let unregisterCalls = Mutex(0)
    let preferencesCleared = Mutex(0)
    let quitCalls = Mutex(0)
    let audit = Mutex<[String]>([])
    /// "prepare" and "move:<leaf>" in the order the run made them.
    let order = Mutex<[String]>([])

    init(helper: HelperStatus = .enabled, afterUnregister: HelperStatus = .notRegistered,
         keys: Set<AssistantProvider> = [.anthropic]) {
        helperStatus = Mutex(helper)
        helperAfterUnregister = afterUnregister
        storedKeys = Mutex(keys)
    }
}

struct DoublePrivileged: PrivilegedRunning {
    let d: SelfRemovalDoubles
    func status() async -> HelperStatus { d.helperStatus.withLock { $0 } }
    func register() async -> HelperStatus { .requiresApproval }
    func unregister() async -> HelperStatus {
        d.unregisterCalls.withLock { $0 += 1 }
        d.helperStatus.withLock { $0 = d.helperAfterUnregister }
        return d.helperAfterUnregister
    }
    func openApprovalSettings() async {}
    func perform(_ request: HelperRequest) async -> HelperReply.Outcome { .ok }
}

struct DoubleKeys: AssistantKeyStoring {
    let d: SelfRemovalDoubles
    func contains(_ provider: AssistantProvider) async throws -> Bool { d.storedKeys.withLock { $0.contains(provider) } }
    func read(_ provider: AssistantProvider) async throws -> String? { nil }
    func save(_ key: String, for provider: AssistantProvider) async throws {}
    func remove(_ provider: AssistantProvider) async throws { _ = d.storedKeys.withLock { $0.remove(provider) } }
}

struct DoubleNotices: UserNoticePosting {
    let d: SelfRemovalDoubles
    func authorization() async -> UserNoticeAuthorization { .authorized }
    func requestAuthorization() async -> UserNoticeAuthorization { .authorized }
    func post(_ notice: UserNotice) async {}
    func withdraw(_ kind: UserNoticeKind) async { d.withdrawn.withLock { $0.append(kind) } }
    func activations() -> AsyncStream<UserNoticeKind> { AsyncStream { $0.finish() } }
    func install() {}
}

/// A fixture home with Glint's folders, its preferences file and a bundle; the "Trash" is a fixture folder.
struct SelfRemovalHarness {
    let fx: Fixture
    let doubles: SelfRemovalDoubles
    let bundleRelative: String
    var failing: Set<String> = []

    init(bundle: String = "Applications/Glint.app", bundleID: String = AppPaths.bundleID,
         doubles: SelfRemovalDoubles = SelfRemovalDoubles(), name: String = #function) throws {
        fx = try Fixture(name: name)
        self.doubles = doubles
        bundleRelative = bundle
        try fx.file("home/Library/Application Support/\(AppPaths.bundleID)/ignore-list.json", bytes: 4096)
        try fx.file("home/Library/Application Support/\(AppPaths.bundleID)/Logs/deletions-2026-11.jsonl", bytes: 8192)
        try fx.file("home/Library/Caches/\(AppPaths.bundleID)/Cache.db", bytes: 2048)
        try fx.file("home/Library/Preferences/\(AppPaths.bundleID).plist", bytes: 512)
        try fx.file("\(bundle)/Contents/MacOS/Glint", bytes: 16384)
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": bundleID], format: .xml, options: 0)
        try info.write(to: fx.root.appending(path: "\(bundle)/Contents/Info.plist"))
        try fx.dir("trash")
    }

    var paths: SelfRemovalPaths {
        SelfRemovalPaths(bundleID: AppPaths.bundleID, homePath: fx.canonicalRoot + "/home",
                         bundlePath: fx.canonicalRoot + "/" + bundleRelative)
    }

    func remover(paths: SelfRemovalPaths? = nil, privileged: (any PrivilegedRunning)? = nil,
                 clearPreferences: (@Sendable () async -> Void)? = nil) -> SelfRemover {
        let d = doubles
        let trashDir = fx.canonicalRoot + "/trash"
        let failing = failing
        return SelfRemover(environment: fx.environment(), paths: paths ?? self.paths,
                           privileged: privileged ?? DoublePrivileged(d: d), keys: DoubleKeys(d: d), notices: DoubleNotices(d: d),
                           trash: { target, _ in
                               d.order.withLock { $0.append("move:" + target.leaf) }
                               return Self.moveIntoFixtureTrash(target, trashDir: trashDir, failing: failing)
                           },
                           clearPreferences: { d.preferencesCleared.withLock { $0 += 1 }; await clearPreferences?() },
                           quit: { d.quitCalls.withLock { $0 += 1 } },
                           prepareForQuit: { d.order.withLock { $0.append("prepare") } },
                           audit: { line in d.audit.withLock { $0.append(line) } })
    }

    /// renameat from the target's open parent into the fixture Trash (never the real one).
    static func moveIntoFixtureTrash(_ target: borrowing DisposalTarget, trashDir: String,
                                     failing: Set<String>) -> Result<String, Remover.TrashFailure> {
        if failing.contains(target.leaf) { return .failure(.trashFailed(code: Int(EACCES))) }
        guard case .success(let trash) = DirHandle.open(path: trashDir) else { return .failure(.trashFailed(code: Int(ENOENT))) }
        for name in [target.leaf, target.leaf + " 2"]
        where renameatx_np(target.parent.fd, target.leaf, trash.fd, name, UInt32(RENAME_EXCL)) == 0 {
            return .success(trashDir + "/" + name)
        }
        return .failure(.trashFailed(code: Int(errno)))
    }

    func run(_ plan: SelfRemovalPlan, remover: SelfRemover? = nil) async -> SelfRemovalReport? {
        var report: SelfRemovalReport?
        for await event in (remover ?? self.remover()).execute(plan) {
            if case .finished(let r) = event { report = r }
        }
        return report
    }
}

@Suite("Self removal engine")
struct SelfRemoverTests {
    @Test func planListsOnlyLocationsThatExistWithTheirSizes() async throws {
        // Arrange
        let h = try SelfRemovalHarness()

        // Act
        let plan = await h.remover().plan(options: SelfRemovalOptions())

        // Assert
        #expect(plan.dataItems.map(\.kind) == [.supportFolder, .caches, .preferences])
        #expect(plan.dataItems.allSatisfy { $0.bytes > 0 })
        #expect(plan.dataItems[0].bytes >= 12288)
        #expect(plan.appBundle?.kind == .appBundle)
        #expect(plan.bundleSkip == nil)
        #expect(plan.unregistersHelper)
        #expect(plan.assistantKeys == [.anthropic])
        #expect(plan.keptItems.isEmpty)
        #expect(plan.refusals.isEmpty)
        #expect(h.fx.exists("home/Library/Caches/\(AppPaths.bundleID)"))
    }

    @Test func runMovesEverythingToTheTrashUnregistersTheHelperAndQuits() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(!report.hasFailures)
        #expect(report.quits)
        #expect(h.doubles.quitCalls.withLock { $0 } == 1)
        #expect(h.doubles.unregisterCalls.withLock { $0 } == 1)
        #expect(h.doubles.storedKeys.withLock { $0 }.isEmpty)
        #expect(Set(h.doubles.withdrawn.withLock { $0 }) == Set(UserNoticeKind.allCases))
        #expect(h.doubles.preferencesCleared.withLock { $0 } == 1)
        #expect(!h.fx.exists("home/Library/Application Support/\(AppPaths.bundleID)"))
        #expect(!h.fx.exists("home/Library/Preferences/\(AppPaths.bundleID).plist"))
        #expect(!h.fx.exists("Applications/Glint.app"))
        #expect(h.fx.exists("trash/Glint.app"))
        #expect(h.fx.exists("trash/\(AppPaths.bundleID)"))
        #expect(h.doubles.audit.withLock { $0 }.count >= 2 * plan.trashItems.count)
    }

    @Test func windowRestorationGoesOffBeforeAnySettingsOrHistoryMoves() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Act
        _ = try #require(await h.run(plan, remover: remover))

        // Assert: once, and ahead of the first move (the saved window state is among what moves)
        let order = h.doubles.order.withLock { $0 }
        #expect(order.first == "prepare")
        #expect(order.filter { $0 == "prepare" }.count == 1)
        #expect(order.count > 1)
    }

    @Test func keepingSettingsAndHistoryLeavesWindowRestorationAlone() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions(removeSettingsAndHistory: false))

        // Act
        _ = try #require(await h.run(plan, remover: remover))

        // Assert: the saved state stays, so nothing needs to stop the app writing it
        #expect(!h.doubles.order.withLock { $0 }.contains("prepare"))
    }

    @Test func optionOffKeepsSettingsAndHistory() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        let remover = h.remover()

        // Act
        let plan = await remover.plan(options: SelfRemovalOptions(removeSettingsAndHistory: false))
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(plan.dataItems.isEmpty)
        #expect(plan.keptItems.map(\.kind) == [.supportFolder, .caches, .preferences])
        #expect(h.fx.exists("home/Library/Application Support/\(AppPaths.bundleID)/ignore-list.json"))
        #expect(h.fx.exists("home/Library/Preferences/\(AppPaths.bundleID).plist"))
        #expect(h.doubles.preferencesCleared.withLock { $0 } == 0)
        #expect(!h.fx.exists("Applications/Glint.app"))
        #expect(report.quits)
    }

    @Test func helperIsLeftAloneWhenItWasNeverRegistered() async throws {
        // Arrange
        let h = try SelfRemovalHarness(doubles: SelfRemovalDoubles(helper: .notRegistered, keys: []))
        let remover = h.remover()

        // Act
        let plan = await remover.plan(options: SelfRemovalOptions())
        _ = await h.run(plan, remover: remover)

        // Assert
        #expect(!plan.unregistersHelper)
        #expect(plan.assistantKeys.isEmpty)
        #expect(h.doubles.unregisterCalls.withLock { $0 } == 0)
    }

    @Test func aHelperThatStaysRegisteredIsAFailureAndGlintDoesNotQuit() async throws {
        // Arrange
        let h = try SelfRemovalHarness(doubles: SelfRemovalDoubles(helper: .enabled, afterUnregister: .enabled))
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(report.failures.map(\.subject) == [.helper])
        #expect(report.failures.first?.outcome == .failed(.helperStillRegistered))
        #expect(!report.quits)
        #expect(h.doubles.quitCalls.withLock { $0 } == 0)
        #expect(h.fx.exists("Applications/Glint.app"))
        #expect(h.doubles.preferencesCleared.withLock { $0 } == 0)
        #expect(h.doubles.storedKeys.withLock { $0 } == [.anthropic])
    }

    @Test func aFailedMoveIsReportedTheRestStillRunsAndGlintDoesNotQuit() async throws {
        // Arrange
        var h = try SelfRemovalHarness()
        h.failing = [AppPaths.bundleID]   // the caches and support folders share the leaf name
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(Set(report.failures.map(\.subject)) == [.item(.supportFolder), .item(.caches)])
        #expect(report.failures.allSatisfy { $0.path.hasSuffix(AppPaths.bundleID) })
        #expect(!report.quits)
        #expect(h.doubles.quitCalls.withLock { $0 } == 0)
        #expect(h.fx.exists("home/Library/Caches/\(AppPaths.bundleID)/Cache.db"))
        #expect(!h.fx.exists("home/Library/Preferences/\(AppPaths.bundleID).plist"))
        #expect(!h.fx.exists("Applications/Glint.app"))
    }

    @Test func aDevelopmentBuildKeepsItsBundleAndSaysWhy() async throws {
        // Arrange
        let h = try SelfRemovalHarness(bundle: "DerivedData/Glint/Build/Products/Debug/Glint.app")
        let remover = h.remover()

        // Act
        let plan = await remover.plan(options: SelfRemovalOptions())
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(plan.appBundle == nil)
        #expect(plan.bundleSkip == .developmentBuild)
        #expect(h.fx.exists("DerivedData/Glint/Build/Products/Debug/Glint.app/Contents/MacOS/Glint"))
        #expect(report.results.contains { $0.subject == .item(.appBundle) && $0.outcome == .skipped(.developmentBuild) })
        #expect(report.quits)
    }

    @Test func aBundleOfAnotherAppIsNeverMoved() async throws {
        // Arrange
        let h = try SelfRemovalHarness(bundleID: "com.example.Other")

        // Act
        let plan = await h.remover().plan(options: SelfRemovalOptions())

        // Assert
        #expect(plan.appBundle == nil)
        #expect(plan.bundleSkip == .notGlint)
    }

    @Test func aPathOutsideTheAllowListIsRefused() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        try h.fx.file("home/Documents/keep.txt", bytes: 100)
        let remover = h.remover()
        var plan = await remover.plan(options: SelfRemovalOptions())
        plan.dataItems[0].path = h.fx.canonicalRoot + "/home/Documents/keep.txt"

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(report.failures.first?.outcome == .failed(.refused(.outsideAllowList)))
        #expect(h.fx.exists("home/Documents/keep.txt"))
        #expect(!report.quits)
    }

    @Test func symlinkedLocationsAreRefusedAtPlanAndAtRun() async throws {
        // Arrange: the caches folder is a link elsewhere at plan time
        let h = try SelfRemovalHarness()
        try h.fx.file("elsewhere/precious.bin", bytes: 100)
        try FileManager.default.removeItem(at: h.fx.root.appending(path: "home/Library/Caches/\(AppPaths.bundleID)"))
        try h.fx.symlink("home/Library/Caches/\(AppPaths.bundleID)", to: h.fx.canonicalRoot + "/elsewhere")
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())
        // ...and the support folder turns into a link between the plan and the run.
        let support = h.fx.root.appending(path: "home/Library/Application Support/\(AppPaths.bundleID)")
        try FileManager.default.moveItem(at: support, to: h.fx.root.appending(path: "moved-support"))
        try h.fx.symlink("home/Library/Application Support/\(AppPaths.bundleID)", to: h.fx.canonicalRoot + "/elsewhere")

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(plan.refusals[.caches] == .symlink)
        #expect(!plan.dataItems.contains { $0.kind == .caches })
        #expect(report.results.contains { $0.subject == .item(.caches) && $0.outcome == .failed(.refused(.symlink)) })
        #expect(report.results.contains { $0.subject == .item(.supportFolder) && $0.outcome == .failed(.refused(.symlink)) })
        #expect(h.fx.exists("elsewhere/precious.bin"))
        #expect(h.fx.exists("moved-support/ignore-list.json"))
        #expect(!report.quits)
    }

    @Test func anItemReplacedSinceThePlanIsRefused() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())
        let prefs = h.fx.root.appending(path: "home/Library/Preferences/\(AppPaths.bundleID).plist")
        try FileManager.default.moveItem(at: prefs, to: h.fx.root.appending(path: "old.plist"))
        try h.fx.file("home/Library/Preferences/\(AppPaths.bundleID).plist", bytes: 64)

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(report.results.contains { $0.subject == .item(.preferences) && $0.outcome == .failed(.refused(.changed)) })
        #expect(h.fx.exists("home/Library/Preferences/\(AppPaths.bundleID).plist"))
    }

    @Test func aLocationThatVanishedSinceThePlanIsSkipped() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())
        try FileManager.default.removeItem(at: h.fx.root.appending(path: "home/Library/Caches/\(AppPaths.bundleID)"))

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(report.results.contains { $0.subject == .item(.caches) && $0.outcome == .skipped(.vanished) })
        #expect(report.quits)
    }

    @Test func aHomeOutsideTheFixtureIsRefusedInATestProcess() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        let outside = SelfRemovalPaths(bundleID: AppPaths.bundleID, homePath: "/private/var/empty/glint-test-home",
                                       bundlePath: "/private/var/empty/Glint.app")

        // Act
        let plan = await h.remover(paths: outside).plan(options: SelfRemovalOptions())

        // Assert
        #expect(plan.trashItems.isEmpty)
        #expect(plan.refusals.count == SelfRemovalItemKind.allCases.count)
        #expect(plan.refusals.values.allSatisfy { $0 == .outsideTestFixture })
    }

    @Test func allowListIsBuiltFromTheBundleIDOnly() {
        // Arrange
        let paths = SelfRemovalPaths(bundleID: "com.jaewoolee.Glint", homePath: "/Users/me/", bundlePath: "/Applications/Glint.app")

        // Act
        let all = SelfRemovalItemKind.allCases.map(paths.path(for:))

        // Assert
        #expect(all == ["/Users/me/Library/Application Support/com.jaewoolee.Glint",
                        "/Users/me/Library/Caches/com.jaewoolee.Glint",
                        "/Users/me/Library/HTTPStorages/com.jaewoolee.Glint",
                        "/Users/me/Library/Saved Application State/com.jaewoolee.Glint.savedState",
                        "/Users/me/Library/Preferences/com.jaewoolee.Glint.plist",
                        "/Applications/Glint.app"])
        #expect(paths.kind(of: "/Users/me/Library/Caches/com.jaewoolee.Glint/") == .caches)
        #expect(paths.kind(of: "/Users/me/Library/Caches") == nil)
        #expect(paths.bundleSkip == nil)
        #expect(SelfRemovalPaths(bundleID: "x", homePath: "/h", bundlePath: "/x/Build/Products/Debug/Glint.app").bundleSkip == .developmentBuild)
        #expect(SelfRemovalPaths(bundleID: "x", homePath: "/h", bundlePath: "/private/var/folders/a/AppTranslocation/b/d/Glint.app").bundleSkip == .translocated)
    }
}
