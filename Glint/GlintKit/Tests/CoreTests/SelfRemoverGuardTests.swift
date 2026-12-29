import Darwin
import Foundation
@testable import GlintCore
import Synchronization
import Testing

/// A helper double whose unregister waits until the test opens the gate (a run caught in its first step).
struct GatedPrivileged: PrivilegedRunning {
    let entered: AsyncStream<Void>.Continuation
    let gate: AsyncStream<Void>
    func status() async -> HelperStatus { .enabled }
    func register() async -> HelperStatus { .requiresApproval }
    func unregister() async -> HelperStatus {
        entered.yield()
        for await _ in gate { break }
        return .notRegistered
    }
    func openApprovalSettings() async {}
    func perform(_ request: HelperRequest) async -> HelperReply.Outcome { .ok }
}

/// The self remover's guards: unreadable locations, the order of the preferences steps, the helper's final state,
/// a hand-built plan, sizes that cannot be measured, cancellation and the test-process guards of the live collaborators.
@Suite("Self removal engine guards", .serialized)
struct SelfRemoverGuardTests {
    /// chmod on a fixture folder, restored by the caller's defer (the fixture cannot be removed otherwise).
    private static func setMode(_ h: SelfRemovalHarness, _ relative: String, _ mode: mode_t) {
        _ = chmod(h.fx.canonicalRoot + "/" + relative, mode)
    }

    @Test func anUnreadableDataLocationIsRefusedListedAndBlocksTheQuit() async throws {
        // Arrange: the Caches folder cannot be opened (EACCES), so neither can Caches/<bundle id>
        let h = try SelfRemovalHarness()
        Self.setMode(h, "home/Library/Caches", 0)
        defer { Self.setMode(h, "home/Library/Caches", 0o755) }
        let remover = h.remover()

        // Act
        let plan = await remover.plan(options: SelfRemovalOptions())
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(plan.refusals[.caches] == .unreadable)
        #expect(!plan.dataItems.contains { $0.kind == .caches })
        #expect(report.results.contains { $0.subject == .item(.caches) && $0.outcome == .failed(.refused(.unreadable)) })
        #expect(!report.quits)
        #expect(h.doubles.quitCalls.withLock { $0 } == 0)
    }

    @Test func anUnreadableBundleIsRefusedNotReportedAsVanished() async throws {
        // Arrange
        let h = try SelfRemovalHarness()
        Self.setMode(h, "Applications", 0)
        defer { Self.setMode(h, "Applications", 0o755) }
        let remover = h.remover()

        // Act
        let plan = await remover.plan(options: SelfRemovalOptions())
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(plan.refusals[.appBundle] == .unreadable)
        #expect(plan.bundleSkip == nil && plan.appBundle == nil)
        #expect(report.results.contains { $0.subject == .item(.appBundle) && $0.outcome == .failed(.refused(.unreadable)) })
        #expect(!report.quits)
    }

    @Test func thePreferencesFileMovesBeforeTheDomainIsCleared() async throws {
        // Arrange: clearing the domain rewrites the plist atomically (a new inode), as cfprefsd may
        let h = try SelfRemovalHarness()
        let plist = h.fx.canonicalRoot + "/home/Library/Preferences/\(AppPaths.bundleID).plist"
        let remover = h.remover(clearPreferences: {
            guard FileManager.default.fileExists(atPath: plist) else { return }
            let fresh = plist + ".tmp"
            FileManager.default.createFile(atPath: fresh, contents: Data(count: 64))
            _ = rename(fresh, plist)
        })
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(report.results.contains { $0.subject == .item(.preferences) && $0.outcome != .failed(.refused(.changed)) })
        #expect(!report.hasFailures)
        #expect(report.quits)
        #expect(h.fx.exists("trash/\(AppPaths.bundleID).plist"))
        let data = report.results.firstIndex { $0.subject == .item(.preferences) }
        let domain = report.results.firstIndex { $0.subject == .preferencesDomain }
        #expect(try #require(data) < (try #require(domain)))
    }

    @Test func aHelperStateThatCannotBeReadAfterUnregisterIsAFailure() async throws {
        // Arrange
        let doubles = SelfRemovalDoubles(helper: .enabled, afterUnregister: .unavailable(reason: "SMAppService refused"))
        let h = try SelfRemovalHarness(doubles: doubles)
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(report.failures.map(\.subject) == [.helper])
        #expect(report.failures.first?.outcome == .failed(.helperUnconfirmed))
        #expect(!report.quits)
        #expect(h.doubles.quitCalls.withLock { $0 } == 0)
    }

    @Test func executeSkipsADevelopmentBuildBundleEvenInAHandBuiltPlan() async throws {
        // Arrange: the planner skipped the bundle; app code puts it back
        let h = try SelfRemovalHarness(bundle: "DerivedData/Glint/Build/Products/Debug/Glint.app")
        let remover = h.remover()
        var plan = await remover.plan(options: SelfRemovalOptions())
        let target = try SelfRemover.openTarget(h.paths.bundlePath).get()
        plan.appBundle = SelfRemovalItem(kind: .appBundle, path: h.paths.bundlePath, bytes: 1, fingerprint: target.fingerprint)

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(h.fx.exists("DerivedData/Glint/Build/Products/Debug/Glint.app/Contents/MacOS/Glint"))
        #expect(report.results.contains { $0.subject == .item(.appBundle) && $0.outcome == .skipped(.developmentBuild) })
    }

    @Test func executeReChecksTheBundleIdentifierBeforeMovingTheBundle() async throws {
        // Arrange: after the plan, the bundle's Info.plist names another app
        let h = try SelfRemovalHarness()
        let remover = h.remover()
        let plan = await remover.plan(options: SelfRemovalOptions())
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": "com.example.Other"], format: .xml, options: 0)
        try info.write(to: h.fx.root.appending(path: "Applications/Glint.app/Contents/Info.plist"))

        // Act
        let report = try #require(await h.run(plan, remover: remover))

        // Assert
        #expect(plan.appBundle != nil)
        #expect(h.fx.exists("Applications/Glint.app/Contents/MacOS/Glint"))
        #expect(report.results.contains { $0.subject == .item(.appBundle) && $0.outcome == .skipped(.notGlint) })
    }

    @Test func aLocationWhoseSizeCannotBeMeasuredSaysSo() async throws {
        // Arrange: the caches folder itself cannot be opened, its parent can
        let h = try SelfRemovalHarness()
        Self.setMode(h, "home/Library/Caches/\(AppPaths.bundleID)", 0)
        defer { Self.setMode(h, "home/Library/Caches/\(AppPaths.bundleID)", 0o755) }

        // Act
        let plan = await h.remover().plan(options: SelfRemovalOptions())

        // Assert
        let caches = try #require(plan.dataItems.first { $0.kind == .caches })
        #expect(caches.sizeUnknown)
        #expect(plan.dataItems.filter { $0.kind != .caches }.allSatisfy { !$0.sizeUnknown })
    }

    @Test func aRunWhoseStreamIsDroppedDoesNotQuit() async throws {
        // Arrange: the run waits in its first step
        let h = try SelfRemovalHarness()
        let (entered, enteredContinuation) = AsyncStream.makeStream(of: Void.self)
        let (gate, gateContinuation) = AsyncStream.makeStream(of: Void.self)
        let remover = h.remover(privileged: GatedPrivileged(entered: enteredContinuation, gate: gate))
        let plan = await remover.plan(options: SelfRemovalOptions())
        let (ended, endedContinuation) = AsyncStream.makeStream(of: Bool.self)

        // Cancel the consumer while the helper is in flight, then let that one operation finish.
        let consumer = Task {
            let stream = remover.execute(plan, whenEnded: { endedContinuation.yield($0); endedContinuation.finish() })
            for await _ in stream { }
        }
        for await _ in entered { break }
        consumer.cancel()
        await consumer.value
        gateContinuation.finish()
        var quitRequested: Bool?
        for await value in ended { quitRequested = value }

        // Assert
        #expect(quitRequested == false)
        #expect(h.doubles.quitCalls.withLock { $0 } == 0)
        #expect(h.doubles.preferencesCleared.withLock { $0 } == 0)
        #expect(h.doubles.storedKeys.withLock { $0 } == [.anthropic])
        #expect(h.fx.exists("Applications/Glint.app"))
        #expect(h.fx.exists("home/Library/Caches/\(AppPaths.bundleID)/Cache.db"))
    }

    @Test func theSystemTrashRefusesInATestProcess() throws {
        // Arrange
        let fx = try Fixture(name: #function)
        try fx.file("keep.bin", bytes: 64)
        let target = try SelfRemover.openTarget(fx.canonicalRoot + "/keep.bin").get()

        // Act
        let result = SelfRemover.systemTrash(target, ".glint-trash-test")

        // Assert
        #expect(result == .failure(.trashUnsupported(code: Int(EPERM))))
        #expect(fx.exists("keep.bin"))
    }
}
