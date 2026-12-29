import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Fake disposal and deletion log")
struct DisposalFakeTests {
    @Test func brokenLaunchAgentIsStoppedOnlyWhenItsPlistCanBeTrashed() async throws {
        for fails in [false, true] {
            var sample = SampleData.standard
            let path = sample.path("~/Library/LaunchAgents/com.sample.vpn.agent.plist")
            sample.launchdJobs.append(SampleLaunchdJob(domain: .gui(uid: sample.uid), label: "com.sample.vpn.agent", plistPath: path))
            let world = FakeWorld(sample: sample, failures: fails ? .toolFails : [])
            let rows = Fixture.junk(world, categories: ["brokenLaunchAgents"])
            let candidate = try #require(Fixture.category(rows, "brokenLaunchAgents").items.first { $0.candidate.path == path }).candidate
            let (_, events) = try await Fixture.run(world, [candidate])
            let report = try Fixture.report(events)
            #expect(report.results.map(\.outcome) == [fails ? .failed : .trashed])
            #expect((world.item(at: candidate.path) != nil) == fails)
            #expect(world.launchdJobs.contains { $0.plistPath == candidate.path } == fails)
        }
    }

    @Test("plan: alwaysTrash, synced and dataless refused, admin items set aside, byte estimates")
    func plan() async throws {
        let world = FakeWorld()
        var candidates = try Fixture.candidates(world, "userLogs", ["zoom.us", "Docker Desktop", "CoreSimulator"])
        candidates[1].cloud = .synced
        candidates[2].needsAdmin = true
        let disposal = FakeDisposal(world: world)
        let plan = await disposal.plan(candidates, module: .cleanup, settings: DisposalSettings(alwaysTrash: true))
        #expect(plan.items.map(\.candidate.name) == ["zoom.us"])
        #expect(plan.items.first?.method == .moveToTrash)
        #expect(plan.refused.map(\.refusal) == [.cloudSynced] && plan.needsAdmin.count == 1)
        #expect(plan.estimatedBytes == 34_000_000 && plan.trashBoundBytes == 34_000_000)
        #expect(plan.createdAt == world.now && plan.module == .cleanup)
        let permanent = await disposal.plan([candidates[0]], module: .cleanup, settings: DisposalSettings(alwaysTrash: false))
        #expect(permanent.items.first?.method == .removePermanently && permanent.trashBoundBytes == 0)
        #expect(permanent.runID != plan.runID)
    }

    @Test("permanent removal frees the bytes on the volume and the items are gone")
    func permanentRemoval() async throws {
        let world = FakeWorld()
        let volumes = FakeVolumes(world: world)
        let before = try await volumes.usage(for: URL(filePath: "/"))
        let candidates = try Fixture.candidates(world, "xcodeDerivedData", ["Tidy-bxqkzjgnhfmwrcdvtloaeypuisx"])
            + Fixture.candidates(world, "devNode", ["_cacache"])
        let (_, events) = try await Fixture.run(world, candidates)
        let report = try Fixture.report(events)
        let expected: ByteCount = 1_940_000_000 + 2_310_000_000 + 96_000_000 + 4_000_000
        #expect(report.freedBytes == expected && report.trashedBytes == 0)
        #expect(report.results.allSatisfy { $0.outcome == .removed && $0.failure == nil })
        #expect(report.measuredDelta == expected)
        for c in candidates { #expect(world.item(at: c.path) == nil) }
        let after = try await volumes.usage(for: URL(filePath: "/"))
        #expect(after.available - before.available == expected)
        #expect(report.finishedAt > report.startedAt)
    }

    @Test("moving to the Trash keeps the inode; Put Back restores the item")
    func trashAndPutBack() async throws {
        let world = FakeWorld()
        let candidate = try Fixture.candidates(world, "mailDownloads", ["회의자료.zip"])[0]
        let inode = try #require(world.item(at: candidate.path)).inode
        let (plan, events) = try await Fixture.run(world, [candidate])
        #expect(plan.items.first?.method == .moveToTrash)
        let report = try Fixture.report(events)
        let result = try #require(report.results.first)
        #expect(result.outcome == .trashed && result.freedBytes == 0 && report.trashedBytes == 18_200_000)
        #expect(result.trashedPath == Fixture.path("~/.Trash/회의자료.zip"))
        #expect(world.item(at: Fixture.path("~/.Trash/회의자료.zip"))?.inode == inode)
        #expect(world.item(at: candidate.path) == nil)

        let record = try #require(world.deletionRecords.last)
        let disposal = FakeDisposal(world: world)
        let restored = try await disposal.putBack(record)
        #expect(restored.path(percentEncoded: false) == candidate.path)
        #expect(world.item(at: candidate.path)?.inode == inode)
        await #expect(throws: GlintError.permissionDenied(path: candidate.path, posixCode: EEXIST)) {
            _ = try await disposal.putBack(record)   // the original name is taken again
        }
        world.remove(candidate.path)
        await #expect(throws: GlintError.notFound(path: Fixture.path("~/.Trash/회의자료.zip"))) {
            _ = try await disposal.putBack(record)   // nothing left in the Trash
        }
    }

    @Test("a second item with the same name lands in the Trash as \"name 1\"")
    func trashNameCollision() async throws {
        let world = FakeWorld()
        world.insert(SampleItem(path: Fixture.path("~/Downloads/old-invoices.zip"), kind: .file, bytes: 2_000_000,
                                modified: world.sample.daysAgo(40), ownerUID: world.sample.uid))
        let root = try FakeSafetyPolicy(world: world).makeRoot(.installers(.downloads)).get()
        let candidate = try FakeSafetyPolicy(world: world).admit(Fixture.url("~/Downloads/old-invoices.zip"), root: root,
                                                                 origin: .installer(.zip), disposal: .moveToTrash,
                                                                 ignore: world.ignoreMatcher).get()
        let (_, events) = try await Fixture.run(world, [candidate])
        #expect(try Fixture.report(events).results.first?.trashedPath == Fixture.path("~/.Trash/old-invoices 1.zip"))
    }

    @Test("the deletion log and the disposal agree, record for record")
    func logAgreesWithDisposal() async throws {
        let world = FakeWorld()
        let candidates = try Fixture.candidates(world, "userLogs", ["zoom.us", "Docker Desktop", "CoreSimulator"])
            + Fixture.candidates(world, "mailDownloads", ["회의자료.zip", "IMG_2209.HEIC"])
        let (plan, events) = try await Fixture.run(world, candidates)
        let report = try Fixture.report(events)
        let log = FakeDeletionLog(world: world)
        let records = await log.recent(days: 1)
        #expect(records.count == 2 * candidates.count)
        #expect(records == world.deletionRecords.reversed())
        for result in report.results {
            let mine = records.filter { $0.path == result.path && $0.runID == plan.runID }
            let intent = try #require(mine.first { $0.phase == .intent })
            let outcome = try #require(mine.first { $0.phase == .result })
            #expect(intent.outcome == nil && intent.method == result.method && intent.module == .cleanup)
            #expect(outcome.outcome == result.outcome && outcome.freedBytes == result.freedBytes)
            #expect(outcome.trashedPath == result.trashedPath && outcome.fingerprint == intent.fingerprint)
            if case .moveToTrash = result.method {
                #expect(intent.stagingName?.hasPrefix(".glint-trash-") == true)
            }
            #expect(intent.bytes == candidates.first { $0.path == result.path }?.allocatedBytes)
        }
        #expect(records.filter { $0.phase == .result }.reduce(0) { $0 + $1.freedBytes } == report.freedBytes)
        #expect(await FakeDisposal(world: world).reconcile().isEmpty)
    }

    @Test("reconcile lists intent records without a result")
    func reconcile() async throws {
        let world = FakeWorld()
        let candidate = try Fixture.candidates(world, "userLogs", ["zoom.us"])[0]
        let orphan = DeletionRecord(ts: world.now, runID: world.nextUUID(), phase: .intent, module: .cleanup,
                                    origin: candidate.origin, path: candidate.path, fingerprint: candidate.fingerprint,
                                    bytes: candidate.allocatedBytes, method: .removePermanently)
        try await FakeDeletionLog(world: world).append(orphan)
        #expect(await FakeDisposal(world: world).reconcile() == [orphan])
        world.advance(by: .seconds(40 * 86_400))
        #expect(await FakeDeletionLog(world: world).recent(days: 31).isEmpty)
    }

    @Test("execute revalidates: expired plans, running owners, replaced and vanished items, new ignore rules")
    func revalidation() async throws {
        let world = FakeWorld()
        let disposal = FakeDisposal(world: world)

        let expiredPlan = await disposal.plan(try Fixture.candidates(world, "userLogs", ["zoom.us"]), module: .cleanup,
                                              settings: DisposalSettings(alwaysTrash: false))
        world.advance(by: .seconds(901))
        let expired = try Fixture.report(try await collect(disposal.execute(expiredPlan)))
        #expect(expired.results.map(\.outcome) == [.skipped])
        #expect(expired.results.first?.failure == .refused(.planExpired))

        var slack = try Fixture.candidates(world, "userLogs", ["Docker Desktop"])[0]
        slack.ownerHint = OwnerHint(bundleIDs: ["com.tinyspeck.slackmacgap"])
        let names = ["CoreSimulator", "zoom.us", "Homebrew"]
        let others = try Fixture.candidates(world, "userLogs", names)
        world.simulateReplace(at: others[0].path)
        world.remove(others[1].path)
        try await FakeIgnoreStore(world: world).add([IgnoreRule(addedFrom: .cleanup, target: .path(others[2].path))])
        let (_, events) = try await Fixture.run(world, [slack] + others)
        let results = try Fixture.report(events).results
        #expect(results.map(\.outcome) == [.skipped, .failed, .skipped, .failed])
        #expect(results.map(\.failure) == [.refused(.ownerRunning("Slack")), .refused(.changed("inode")),
                                           .refused(.vanished), .refused(.ignoredByUser)])
        #expect(world.deletionRecords.isEmpty)
    }

    @Test("single flight: two runs never interleave, waitUntilIdle waits for both")
    func singleFlight() async throws {
        let world = FakeWorld()
        let disposal = FakeDisposal(world: world, timing: .paced(.milliseconds(2)))
        let a = await disposal.plan(try Fixture.candidates(world, "userLogs", ["zoom.us", "Docker Desktop"]),
                                    module: .cleanup, settings: DisposalSettings(alwaysTrash: false))
        let b = await disposal.plan(try Fixture.candidates(world, "devNode", ["Yarn", "ms-playwright"]),
                                    module: .cleanup, settings: DisposalSettings(alwaysTrash: false))
        let streamA = disposal.execute(a)
        let streamB = disposal.execute(b)
        async let eventsA = collect(streamA)
        async let eventsB = collect(streamB)
        await disposal.waitUntilIdle()
        #expect(!world.hasPendingDisposals)
        _ = try await (eventsA, eventsB)
        let runs = world.deletionRecords.map(\.runID)
        #expect(runs.count == 8)
        let firstRun = runs[0]
        let switchIndex = runs.firstIndex { $0 != firstRun } ?? runs.count
        #expect(runs[switchIndex...].allSatisfy { $0 != firstRun }, "records of two runs interleave")
    }
}
