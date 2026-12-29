import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite struct FakeTrashSizerTests {
    @Test func measuresTheSampleTrash() async throws {
        let world = FakeWorld()
        let reading = await FakeTrashSizer(world: world).userTrash()
        let expected = try #require(world.size(of: world.sample.path("~/.Trash")))
        #expect(reading.bytes == expected.bytes)
        #expect(reading.itemCount == world.children(of: world.sample.path("~/.Trash")).filter { !$0.name.hasPrefix(".") }.count)
        #expect(reading.measuredAt == world.now)
    }

    @Test func needsFullDiskAccessWhenDenied() async {
        let world = FakeWorld(failures: [.fullDiskAccessDenied])
        let reading = await FakeTrashSizer(world: world).userTrash()
        #expect(reading.outcome == .needsFullDiskAccess)
        #expect(reading.bytes == nil)
    }
}

@Suite struct FakeUserNoticesTests {
    @Test func authorizationIsAskedOnceAndPostsReplacePerKind() async {
        let world = FakeWorld()
        let notices = FakeUserNotices(world: world)
        #expect(await notices.authorization() == .notDetermined)
        await notices.post(UserNotice(kind: .trashSize, title: "x", body: "y"))
        #expect(world.postedNotices.isEmpty)
        #expect(await notices.requestAuthorization() == .authorized)
        #expect(await notices.requestAuthorization() == .authorized)
        await notices.post(UserNotice(kind: .trashSize, title: "first", body: "1"))
        await notices.post(UserNotice(kind: .lowDiskSpace, title: "disk", body: "2"))
        await notices.post(UserNotice(kind: .trashSize, title: "second", body: "3"))
        #expect(world.postedNotices.map(\.title) == ["disk", "second"])
        await notices.withdraw(.lowDiskSpace)
        #expect(world.postedNotices.map(\.kind) == [.trashSize])
    }

    @Test func deniedSwitchRefusesAndStays() async {
        let world = FakeWorld(failures: [.noticesDenied])
        let notices = FakeUserNotices(world: world)
        #expect(await notices.requestAuthorization() == .denied)
        world.setFailures([])
        #expect(await notices.authorization() == .denied)
        await notices.post(UserNotice(kind: .lowDiskSpace, title: "x", body: "y"))
        #expect(world.postedNotices.isEmpty)
    }

    @Test func activationsReachEveryOpenStream() async throws {
        let world = FakeWorld()
        let notices = FakeUserNotices(world: world)
        let stream = notices.activations()
        let received = Task { await stream.first { _ in true } }
        await Task.yield()
        world.simulateNoticeActivation(.trashSize)
        #expect(await received.value == .trashSize)
    }
}

@Suite struct FakeProcessMonitorTests {
    @Test func scanIsSortedAndFollowsRunningApps() async {
        let world = FakeWorld()
        let monitor = FakeProcessMonitor(world: world)
        let before = world.now
        let scan = await monitor.scan(interval: .seconds(2))
        #expect(world.now == before.addingTimeInterval(2))
        #expect(scan.sampledAt == world.now)
        #expect(scan.processes.first?.name == "swift-frontend")
        #expect(scan.processes.contains { $0.name == "Google Chrome" && $0.isApp && $0.isActionable })
        #expect(scan.processes.contains { $0.protection == .glint })
        #expect(scan.processes.contains { $0.protection == .system })
        #expect(!scan.processes.contains { $0.name == "Xcode" })
        world.quit(bundleID: "com.google.Chrome")
        let after = await monitor.scan(interval: .seconds(2))
        #expect(!after.processes.contains { $0.name == "Google Chrome" })
        #expect(after.heavy().allSatisfy { $0.cpuCores >= 0.25 || $0.memoryBytes >= 1 << 30 })
    }
}
