import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// AlertsStore over the fake world: one notice per crossing, withdrawn when it clears or its switch goes off, none
/// without permission or without a readable Trash, and a tapped notice opening the matching module.
@Suite struct AlertsStoreTests {
    struct Rig {
        let world: FakeWorld
        let settings: SettingsStore
        let alerts: AlertsStore
    }

    /// A store whose periodic loop ends after its first pass (the scripted sleep throws), on the fake world's clock.
    static func rig(failures: FakeFailures = []) -> Rig {
        let world = FakeWorld(sample: .standard, failures: failures)
        let services = Services.fake(timing: .instant, world: world)
        let settings = SettingsStore(services: services, defaults: TestDefaults.suite("alerts"))
        let alerts = AlertsStore(services: services, settings: settings, now: { world.now },
                                 sleep: { _ in throw CancellationError() })
        return Rig(world: world, settings: settings, alerts: alerts)
    }

    /// The free space in whole gigabytes, rounded up: a low-space threshold of this is just over the reading.
    static func freeGB(_ alerts: AlertsStore) throws -> Int {
        let free = try #require(alerts.diskReading?.free)
        return Int((Double(free) / 1e9).rounded(.up))
    }

    @Test("over the threshold: one notice; checking again: still one; back under: none")
    func lowSpaceLifecycle() async throws {
        let rig = Self.rig()
        await rig.alerts.checkNow()
        #expect(rig.world.postedNotices.isEmpty)            // switches are off by default
        let over = try Self.freeGB(rig.alerts) + 1
        rig.settings.lowSpaceThresholdGB = over
        rig.settings.lowSpaceAlerts = true

        await rig.alerts.checkNow()
        #expect(rig.alerts.authorization == .authorized)    // asked once, when a switch was on
        #expect(rig.world.postedNotices.map(\.kind) == [.lowDiskSpace])
        #expect(rig.world.postedNotices.first?.title == "여유 공간이 부족해요")
        #expect(rig.alerts.activeNotices == [.lowDiskSpace])

        await rig.alerts.checkNow()
        await rig.alerts.refresh()
        #expect(rig.world.postedNotices.count == 1)

        rig.settings.lowSpaceThresholdGB = 1
        await rig.alerts.checkNow()
        #expect(rig.world.postedNotices.isEmpty)
        #expect(rig.alerts.activeNotices.isEmpty)
        #expect(rig.alerts.lastCheckedAt == rig.world.now)
    }

    @Test("turning the switch off withdraws the delivered notice")
    func switchOffWithdraws() async throws {
        let rig = Self.rig()
        await rig.alerts.checkNow()
        rig.settings.lowSpaceThresholdGB = try Self.freeGB(rig.alerts) + 1
        rig.settings.lowSpaceAlerts = true
        await rig.alerts.checkNow()
        #expect(rig.world.postedNotices.count == 1)
        rig.settings.lowSpaceAlerts = false
        await rig.alerts.checkNow()
        #expect(rig.world.postedNotices.isEmpty)
        #expect(rig.alerts.activeNotices.isEmpty)
    }

    @Test("notices refused: nothing is posted, the refusal is the state")
    func noticesDenied() async throws {
        let rig = Self.rig(failures: .noticesDenied)
        await rig.alerts.checkNow()
        rig.settings.lowSpaceThresholdGB = try Self.freeGB(rig.alerts) + 1
        rig.settings.lowSpaceAlerts = true
        rig.settings.trashSizeThresholdGB = 1
        rig.settings.trashSizeAlerts = true
        await rig.alerts.checkNow()
        #expect(rig.alerts.authorization == .denied)
        #expect(rig.world.postedNotices.isEmpty)
        #expect(rig.alerts.activeNotices.isEmpty)
    }

    @Test("a Trash over its threshold notifies; without Full Disk Access it only reports why")
    func trashNotice() async {
        let rig = Self.rig()
        rig.settings.trashSizeThresholdGB = 1                // the sample Trash holds about 1.8 GB
        rig.settings.trashSizeAlerts = true
        await rig.alerts.checkNow()
        #expect(rig.world.postedNotices.map(\.kind) == [.trashSize])
        #expect(rig.world.postedNotices.first?.body == "비울지 Glint에서 확인해 주세요.")

        let gated = Self.rig(failures: .fullDiskAccessDenied)
        gated.settings.trashSizeThresholdGB = 1
        gated.settings.trashSizeAlerts = true
        await gated.alerts.checkNow()
        #expect(gated.alerts.trashReading?.outcome == .needsFullDiskAccess)
        #expect(gated.world.postedNotices.isEmpty)
        #expect(gated.alerts.activeNotices.isEmpty)
    }

    @Test("the Trash is sized at most every 5 minutes, except on 지금 확인")
    func trashInterval() async throws {
        let rig = Self.rig()
        await rig.alerts.refresh()
        let first = try #require(rig.alerts.trashReading?.bytes)
        let path = rig.world.sample.path("~/.Trash") + "/큰 파일.dmg"
        rig.world.insert(SampleItem(path: path, kind: .file, bytes: 6_000_000_000, modified: rig.world.now,
                                    ownerUID: rig.world.sample.uid))

        rig.world.advance(by: .seconds(299))
        await rig.alerts.refresh()
        #expect(rig.alerts.trashReading?.bytes == first)
        rig.world.advance(by: .seconds(1))
        await rig.alerts.refresh()
        #expect(rig.alerts.trashReading?.bytes == first + 6_000_000_000)

        rig.world.advance(by: .seconds(10))
        await rig.alerts.checkNow()
        #expect(rig.alerts.trashReading?.measuredAt == rig.world.now)
    }

    @Test("a run that changed the Trash has it sized again at once, whatever the reading's age")
    func trashChangedSizesAgain() async throws {
        let rig = Self.rig()
        await rig.alerts.refresh()
        let first = try #require(rig.alerts.trashReading?.bytes)
        let path = rig.world.sample.path("~/.Trash") + "/옮긴 파일.zip"
        rig.world.insert(SampleItem(path: path, kind: .file, bytes: 2_000_000_000, modified: rig.world.now,
                                    ownerUID: rig.world.sample.uid))

        rig.world.advance(by: .seconds(30))
        await rig.alerts.refresh()                       // opening the menu bar window keeps the 5-minute sizing
        #expect(rig.alerts.trashReading?.bytes == first)
        await rig.alerts.trashChanged()                  // a run just moved it there
        #expect(rig.alerts.trashReading?.bytes == first + 2_000_000_000)
        #expect(rig.alerts.trashReading?.measuredAt == rig.world.now)
    }

    @Test("a checkup run that moves items to the Trash refreshes the menu bar's Trash reading through AppModel")
    func runRefreshesTrashReading() async throws {
        let world = FakeWorld(sample: .standard)
        let model = AppModel(services: Services.fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.suite("alerts-run"))
        await model.alerts.refresh()
        let before = try #require(model.alerts.trashReading?.bytes)
        model.checkup.scan()
        await model.checkup.awaitTask()
        let plan = await model.checkup.plan()
        try #require(plan.trashCount > 0)
        model.checkup.run(plan)
        await model.checkup.awaitTask()
        let report = try #require(model.checkup.report)
        #expect(report.trashedBytes > 0)
        // The refresh is a task of its own (the done screen never waits for the Trash to be sized).
        for _ in 0..<200 where model.alerts.trashReading?.bytes == before { await Task.yield() }
        #expect(model.alerts.trashReading?.bytes == before + report.trashedBytes)
    }

    @Test("a changed setting is checked at once through the settings watch")
    func settingsWatch() async throws {
        let rig = Self.rig()
        rig.alerts.start()
        defer { rig.alerts.stop() }
        for _ in 0..<1_000 where rig.alerts.lastCheckedAt == nil { await Task.yield() }
        let threshold = try Self.freeGB(rig.alerts) + 1
        rig.settings.lowSpaceThresholdGB = threshold
        rig.settings.lowSpaceAlerts = true
        for _ in 0..<1_000 where rig.world.postedNotices.isEmpty { await Task.yield() }
        #expect(rig.world.postedNotices.map(\.kind) == [.lowDiskSpace])
        rig.settings.lowSpaceAlerts = false
        for _ in 0..<1_000 where !rig.world.postedNotices.isEmpty { await Task.yield() }
        #expect(rig.world.postedNotices.isEmpty)
    }

    @Test("a tapped notice opens its module and asks for the main window; the delivered notice is withdrawn")
    func activationRoutes() async throws {
        let world = FakeWorld(sample: .standard)
        let model = AppModel(services: .fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.suite("alerts"))
        model.select(.applications)
        model.alerts.start()
        defer { model.alerts.stop() }

        world.simulateNoticeActivation(.trashSize)
        for _ in 0..<1_000 where model.selectedModule != .cleanup { await Task.yield() }
        #expect(model.selectedModule == .cleanup)
        #expect(model.mainWindowRequest == 1)

        world.simulateNoticeActivation(.lowDiskSpace)
        for _ in 0..<1_000 where model.selectedModule != .checkup { await Task.yield() }
        #expect(model.selectedModule == .checkup)
        #expect(model.mainWindowRequest == 2)
    }

    @Test("the Trash notice lands on 정리's review of the Trash when the scan has results")
    func activationShowsTrashReview() async {
        let model = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("alerts"))
        model.cleanup.startScan()
        await model.cleanup.awaitTask()
        #expect(model.cleanup.phase == .results)
        model.openNotice(.trashSize)
        #expect(model.selectedModule == .cleanup)
        #expect(model.cleanup.showsReview)
        #expect(model.cleanup.selectedCategoryID == AppModel.trashCategoryID)
    }
}
