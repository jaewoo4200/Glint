import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// HelperStore over the fake world: register → approval → enabled, ping, unregister, a refused approval, and the
/// `-GlintFakeHelper` launch argument the captures use.
@Suite struct HelperStoreTests {
    @Test func registerOpensApprovalThenPingAndUnregister() async {
        let world = FakeWorld()
        let store = HelperStore(services: .fake(timing: .instant, world: world))
        await store.refresh()
        #expect(store.status == .notRegistered && !store.isBusy && store.lastPing == nil)

        await store.register()
        #expect(store.status == .requiresApproval && world.calls.contains(.openLoginItemsSettings))

        world.approveHelper()
        await store.refresh()
        #expect(store.status == .enabled)

        await store.ping()
        #expect(store.lastPing == .ok && world.calls.contains(.helper(.ping)))

        await store.unregister()
        #expect(store.status == .notRegistered && store.lastPing == nil && world.helperStatus == .notRegistered)
    }

    @Test func refusedApprovalStaysWaitingAndPingFailsWithoutTheHelper() async {
        let world = FakeWorld(failures: .helperApprovalRefused)
        let store = HelperStore(services: .fake(timing: .instant, world: world))
        await store.register()
        world.approveHelper()
        await store.refresh()
        #expect(store.status == .requiresApproval)
        await store.ping()
        if case .failed? = store.lastPing {} else { Issue.record("a ping without the helper must fail") }
    }

    @Test func statusChangeClearsTheLastPing() async {
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let store = HelperStore(services: .fake(timing: .instant, world: world))
        await store.ping()
        #expect(store.lastPing == .ok)
        world.setHelperStatus(.notRegistered)
        await store.refresh()
        #expect(store.status == .notRegistered && store.lastPing == nil)
    }

    @Test func fakeHelperLaunchArgument() {
        #expect(AppLaunch.fakeHelper(arguments: ["Glint", "-GlintFakeHelper", "enabled"]) == .enabled)
        #expect(AppLaunch.fakeHelper(arguments: ["Glint", "-GlintFakeHelper", "requiresApproval"]) == .requiresApproval)
        #expect(AppLaunch.fakeHelper(arguments: ["Glint", "-GlintFakeHelper", "bogus"]) == nil)
        #expect(AppLaunch.fakeHelper(arguments: ["Glint"]) == nil)
        let model = AppModel(services: .fake(timing: .instant), mode: .fake)
        #expect(model.helper.status == .notRegistered)
    }
}

/// 성능 with the privileged helper (D8-1): the whole maintenance tasks as opt-in rows, their plan and run, the helper
/// link while it is off, the purgeable space's measured gain, and the system-scope login items.
@Suite struct PerformanceHelperTests {
    private func scanned(_ world: FakeWorld) async -> PerformanceStore {
        let store = PerformanceStore(services: .fake(timing: .instant, world: world))
        store.startScan()
        await store.awaitTask()
        return store
    }

    private func task(_ store: PerformanceStore, _ id: MaintenanceTaskID) throws -> MaintenanceTask {
        try #require(store.tasks.first { $0.id == id })
    }

    @Test func wholeTasksPlanAndRunWithTheHelper() async throws {
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let services = Services.fake(timing: .instant, world: world)
        let store = PerformanceStore(services: services)
        store.startScan()
        await store.awaitTask()
        #expect(store.helperStatus == .enabled && store.wholeTasks.map(\.id) == [.purgeableSpace, .flushDNSCache, .reindexSpotlight])
        #expect(store.wholeTasks.allSatisfy { store.tail(of: $0) == .selectable })
        #expect(store.chosenTaskCount == 0 && store.selectedCount == 0)      // nothing preselected
        let estimate = try #require(try task(store, .purgeableSpace).purgeable?.purgeable)
        let freeBefore = try await services.volumes.usage(for: URL(filePath: "/")).available

        for id in [MaintenanceTaskID.flushDNSCache, .reindexSpotlight, .purgeableSpace] { store.toggle(id) }
        #expect(store.chosenTaskCount == 3 && store.selectedCount == 3)
        let plan = await store.plan()
        #expect(plan.tasks == [.purgeableSpace, .flushDNSCache, .reindexSpotlight] && plan.taskCount == 3 && plan.snapshotCount == 0)
        #expect(plan.stepCount == 3 && plan.purgeableEstimate == estimate && PerformanceConfirmSheet.isDestructive(plan))

        store.run(plan)
        await store.awaitTask()
        #expect(store.phase == .done && store.runGroups == [.tasks] && store.runCompleted == 3)
        let report = try #require(store.report)
        #expect(report.doneTaskCount == 3 && report.snapshotCount == 0 && report.notDoneCount == 0)
        #expect(report.freedBytes == estimate)
        let freeAfter = try await services.volumes.usage(for: URL(filePath: "/")).available
        #expect(freeAfter - freeBefore == report.freedBytes)
        #expect(world.calls.contains(.helper(.flushDNSCache)) && world.calls.contains(.helper(.reindexSpotlight(volumePath: "/"))))
    }

    @Test func withoutTheHelperAdminTasksLinkToSettingsAndCannotBeChecked() async throws {
        let store = await scanned(FakeWorld())
        let dns = try task(store, .flushDNSCache)
        let spotlight = try task(store, .reindexSpotlight)
        #expect(store.tail(of: dns) == .needsHelper && store.tail(of: spotlight) == .needsHelper)
        store.toggle(.flushDNSCache)
        #expect(!store.isChosen(.flushDNSCache) && store.selectedCount == 0)
        #expect(store.adminTasks.map(\.id) == [.flushDNSCache, .reindexSpotlight])

        let reportOnly = await scanned(FakeWorld(failures: .purgeableRecoveryUnavailable))
        let purgeable = try task(reportOnly, .purgeableSpace)
        #expect(reportOnly.tail(of: purgeable) == .reportOnly)
        reportOnly.toggle(.purgeableSpace)
        #expect(reportOnly.chosenTaskCount == 0)
    }

    @Test func failedTaskRetriesAsATask() async throws {
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let store = await scanned(world)
        store.toggle(.flushDNSCache)
        let plan = await store.plan()
        world.setFailures(.helperFails)
        store.run(plan)
        await store.awaitTask()
        let report = try #require(store.report)
        #expect(report.failedSteps.map(\.step.task) == [.flushDNSCache] && report.retryableCount == 1)
        world.setFailures([])
        let retry = await store.retryPlan(report)
        #expect(retry.isRetry && retry.tasks == [.flushDNSCache] && retry.stepCount == 1)
    }

    @Test func systemScopeLoginItemsActThroughTheHelper() async throws {
        let off = await scanned(FakeWorld())
        let shown = try #require(off.items.first { $0.label == "com.docker.vmnetd" })
        #expect(shown.kind == .localLaunchDaemon && !off.canSelect(shown))

        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let store = await scanned(world)
        let daemon = try #require(store.items.first { $0.label == "com.docker.vmnetd" })
        #expect(daemon.viaHelper && store.canSelect(daemon) && daemon.allows(.remove))
        store.toggle(daemon)
        store.setAction(daemon, .remove)
        let plan = await store.plan()
        #expect(plan.trashCount == 1 && plan.stepCount == 1 && plan.refusedCount == 0)
        store.run(plan)
        await store.awaitTask()
        let report = try #require(store.report)
        #expect(report.doneCount == 1 && report.trashedCount == 1)
        #expect(world.isRemoved("/Library/LaunchDaemons/com.docker.vmnetd.plist"))
        #expect(world.calls.contains { if case .helper(.trash) = $0 { true } else { false } })
    }
}
