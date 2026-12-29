import Foundation
import GlintCore
@testable import GlintFakes
import Testing

/// FakeMaintenance and FakeLoginItems over the sample world: what a scan lists, what a plan admits, and what a run
/// changes in the world (loaded jobs, the plist in the Trash, the deletion records, the classic list).
@Suite struct PerformanceFakeTests {
    private func item(_ scan: LoginItemsScan, _ label: String) throws -> LoginItem {
        try #require(scan.items.first { $0.label == label }, "no item \(label)")
    }

    /// The sample ignore list hides Spotify (bundle id): lift that rule so its agent can be acted on.
    private func unignoreSpotify(_ world: FakeWorld) {
        world.setIgnoreRules(world.ignoreRules.filter {
            if case .bundleID(let id) = $0.target { return !id.lowercased().contains("spotify") }
            return true
        })
    }

    @Test func maintenanceScanPlanAndRunUseTheWorld() async throws {
        let world = FakeWorld()
        let maintenance = FakeMaintenance(world: world)
        let scan = await maintenance.scan()
        #expect(scan.tasks.map(\.id) == MaintenanceTaskID.allCases)
        let volume = try #require(world.sample.volumes.first { $0.isStartup })
        #expect(scan.task(.purgeableSpace)?.purgeable?.purgeable == world.usage(of: volume).purgeable)
        #expect(scan.task(.purgeableSpace)?.availability == .ready)
        world.setFailures([.purgeableRecoveryUnavailable])
        #expect(await maintenance.scan().task(.purgeableSpace)?.availability == .reportOnly)
        world.setFailures([])
        let snapshots = try #require(scan.task(.localSnapshots))
        #expect(snapshots.availability == .ready && snapshots.snapshots.map(\.id) == ["2026-10-21-093012", "2026-10-22-071500"])
        #expect(scan.task(.flushDNSCache)?.availability == .needsAdministrator)

        let plan = await maintenance.plan(MaintenanceSelection(snapshotDates: ["2026-10-22-071500", "2000-01-01-000000"]))
        #expect(plan.steps.count == 1 && plan.refused.count == 1)
        let events = try await collect(maintenance.execute(plan), "maintenance")
        #expect(events.count == 3)
        if case .finished(let report)? = events.last { #expect(report.doneCount == 1) } else { Issue.record("no report") }
        #expect(world.calls.contains(.toolRun(.tmutilDeleteLocalSnapshot(date: "2026-10-22-071500"))))
        #expect(await maintenance.scan().task(.localSnapshots)?.snapshots.map(\.id) == ["2026-10-21-093012"])

        world.setFailures(.toolFails)
        if case .failed? = await maintenance.scan().task(.localSnapshots)?.availability {} else { Issue.record("toolFails not reported") }
        let failed = try await collect(maintenance.execute(plan), "maintenance failing")
        if case .finished(let report)? = failed.last { #expect(report.notDoneCount == 1) } else { Issue.record("no report") }
    }

    @Test func loginItemsScanMatchesTheSample() async throws {
        let world = FakeWorld()
        let scan = await FakeLoginItems(world: world).scan()
        #expect(scan.classicListAvailable && scan.access[.userLaunchAgent] == .readable)
        let keystone = try item(scan, "com.google.keystone.agent")
        #expect(keystone.kind == .userLaunchAgent && keystone.state == .loaded && keystone.availableActions == [.disable, .remove])
        #expect(keystone.loadedFrom == keystone.plistURL?.path(percentEncoded: false))
        let spotify = try item(scan, "com.spotify.webhelper")
        #expect(spotify.state == .running && spotify.ownerAppName == "Spotify" && spotify.name == "Spotify")
        let vpn = try item(scan, "com.sample.vpn.agent")
        #expect(vpn.protection == .vpn && vpn.availableActions.isEmpty && vpn.programExists == false)
        let docker = try item(scan, "com.docker.vmnetd")
        #expect(docker.kind == .localLaunchDaemon && docker.state == .loaded && docker.availableActions.isEmpty && docker.ownerAppName == "Docker Desktop")

        let services = scan.items(of: .appService)
        #expect(services.count == 4 && services.allSatisfy { $0.availableActions.isEmpty })
        #expect(try item(scan, "com.kakao.KakaoTalkMac.KakaoTalkHelper").state == .loaded)
        #expect(try item(scan, "com.docker.helper").state == .running)
        #expect(try item(scan, "com.tinyspeck.slackmacgap.ShipIt").state == .disabled)
        #expect(try item(scan, "us.zoom.ZoomDaemon").state == .running && (try item(scan, "us.zoom.ZoomDaemon")).domain == .system)

        let classic = scan.items(of: .classicLoginItem)
        #expect(classic.count == 3 && classic.allSatisfy { $0.availableActions == [.remove] })
        #expect(try item(scan, "Figma").ownerBundleID == "com.figma.desktop")
        #expect(try item(scan, "Old Launcher").state == .unknown)
        let order = scan.items.map { LoginItem.kindOrder.firstIndex(of: $0.kind)! }
        #expect(order == order.sorted())
    }

    @Test func planAndRunDisableRemoveAndUnregister() async throws {
        let world = FakeWorld()
        let fake = FakeLoginItems(world: world)
        let scan = await fake.scan()
        // The owner app's ignore rule covers its agent.
        let ignored = await fake.plan([LoginItemRequest(item: try item(scan, "com.spotify.webhelper"), action: .remove)])
        #expect(ignored.isEmpty && ignored.refused.map(\.refusal) == [.ignoredByUser])
        unignoreSpotify(world)
        let plan = await fake.plan([
            LoginItemRequest(item: try item(scan, "com.google.keystone.agent"), action: .disable),
            LoginItemRequest(item: try item(scan, "com.spotify.webhelper"), action: .remove),
            LoginItemRequest(item: try item(scan, "com.sample.vpn.agent"), action: .remove),
            LoginItemRequest(item: try item(scan, "com.docker.vmnetd"), action: .remove),
            LoginItemRequest(item: try item(scan, "Figma"), action: .remove),
        ])
        #expect(plan.steps.map(\.item.label) == ["com.google.keystone.agent", "com.spotify.webhelper", "Figma"])
        #expect(plan.refused.map(\.refusal) == [.denylisted("com.sample.vpn.agent"), .privilegedTargetNotAllowed])
        let spotifyStep = try #require(plan.steps.first { $0.item.label == "com.spotify.webhelper" })
        #expect(spotifyStep.bootsOut && spotifyStep.candidate != nil)
        #expect(plan.disposal?.items.count == 1 && plan.disposal?.module == .performance)

        let events = try await collect(fake.execute(plan), "login items")
        #expect(events.count == 5)
        guard case .finished(let report)? = events.last else { Issue.record("no report"); return }
        #expect(report.doneCount == 3 && report.results.map(\.step.item.label) == plan.steps.map(\.item.label))
        let spotifyPath = world.sample.path("~/Library/LaunchAgents/com.spotify.webhelper.plist")
        #expect(world.isRemoved(spotifyPath))
        #expect(world.item(at: world.sample.home + "/.Trash/com.spotify.webhelper.plist") != nil)
        #expect(world.launchdJobs.allSatisfy { $0.label != "com.google.keystone.agent" && $0.label != "com.spotify.webhelper" })
        #expect(world.deletionRecords.filter { $0.module == .performance }.count == 2)
        #expect(world.classicLoginItems.map(\.name) == ["카카오톡", "Old Launcher"])
        #expect(world.calls.contains(.toolRun(.launchctlBootout(domain: .gui(uid: world.sample.uid), label: "com.google.keystone.agent"))))

        let after = await fake.scan()
        #expect(try item(after, "com.google.keystone.agent").state == .notLoaded)
        #expect(try item(after, "com.google.keystone.agent").availableActions == [.enable, .remove])
        #expect(after.items.allSatisfy { $0.label != "com.spotify.webhelper" })
        #expect(after.items(of: .classicLoginItem).count == 2)

        let enable = await fake.plan([LoginItemRequest(item: try item(after, "com.google.keystone.agent"), action: .enable)])
        let enabled = try await collect(fake.execute(enable), "enable")
        if case .finished(let r)? = enabled.last { #expect(r.doneCount == 1) } else { Issue.record("no report") }
        #expect(world.launchdJobs.contains { $0.label == "com.google.keystone.agent" })
        #expect(try item(await fake.scan(), "com.google.keystone.agent").state == .loaded)
    }

    @Test func aFailedTrashBringsTheJobBack() async throws {
        let world = FakeWorld(failures: .partialDisposalFailure)
        unignoreSpotify(world)
        let fake = FakeLoginItems(world: world)
        let scan = await fake.scan()
        let plan = await fake.plan([
            LoginItemRequest(item: try item(scan, "com.google.keystone.agent"), action: .remove),
            LoginItemRequest(item: try item(scan, "com.spotify.webhelper"), action: .remove),   // the 2nd planned item fails
        ])
        let events = try await collect(fake.execute(plan), "partial")
        guard case .finished(let report)? = events.last else { Issue.record("no report"); return }
        let spotify = try #require(report.results.first { $0.step.item.label == "com.spotify.webhelper" })
        #expect(spotify.outcome == .failed && spotify.jobRestored && spotify.failure == .refused(.busy))
        #expect(spotify.toolResults.map(\.command) == [.launchctlBootout(domain: .gui(uid: world.sample.uid), label: "com.spotify.webhelper"),
                                                      .launchctlBootstrap(domain: .gui(uid: world.sample.uid), plistPath: world.sample.path("~/Library/LaunchAgents/com.spotify.webhelper.plist"))])
        #expect(world.launchdJobs.contains { $0.label == "com.spotify.webhelper" })
        #expect(report.results.first { $0.step.item.label == "com.google.keystone.agent" }?.outcome == .done)
        #expect(world.isRemoved(world.sample.path("~/Library/LaunchAgents/com.google.keystone.agent.plist")))
    }

    @Test func toolFailuresMakeTheDomainUnreadableAndBootoutsFail() async throws {
        let world = FakeWorld()
        let fake = FakeLoginItems(world: world)
        let scan = await fake.scan()
        let plan = await fake.plan([LoginItemRequest(item: try item(scan, "com.google.keystone.agent"), action: .disable)])
        world.setFailures(.toolFails)
        let events = try await collect(fake.execute(plan), "toolFails")
        guard case .finished(let report)? = events.last else { Issue.record("no report"); return }
        #expect(report.results.first?.outcome == .failed)
        let unreadable = await fake.scan()
        #expect(try item(unreadable, "com.google.keystone.agent").state == .unknown)
        #expect(try item(unreadable, "com.google.keystone.agent").availableActions == [.remove])
        let classic = FakeClassicLoginItems(world: world)
        if case .failure = classic.remove(world.classicLoginItems[0]) {} else { Issue.record("classic removal succeeded under toolFails") }
    }
}
