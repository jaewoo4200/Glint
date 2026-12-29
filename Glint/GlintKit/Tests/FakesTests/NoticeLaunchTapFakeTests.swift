import Foundation
import GlintCore
@testable import GlintFakes
import Testing

/// FakeUserNotices keeps the live centre's launch contract: install() is idempotent, a tap before anyone listens is
/// held (only the latest) for the first listener, once.
@Suite struct NoticeLaunchTapFakeTests {
    @Test func installIsIdempotentAndRecorded() {
        // Arrange
        let world = FakeWorld()
        let notices = FakeUserNotices(world: world)
        let before = world.noticeResponderInstalled

        // Act
        notices.install()
        notices.install()

        // Assert
        #expect(!before && world.noticeResponderInstalled)
    }

    @Test func aTapBeforeTheFirstListenerIsDeliveredToItOnce() async {
        // Arrange
        let world = FakeWorld()
        let notices = FakeUserNotices(world: world)
        world.simulateNoticeActivation(.trashSize)
        world.simulateNoticeActivation(.lowDiskSpace)

        // Act
        let first = notices.activations()
        let second = notices.activations()
        world.simulateNoticeActivation(.trashSize)

        // Assert
        var a = first.makeAsyncIterator()
        var b = second.makeAsyncIterator()
        #expect(await a.next() == .lowDiskSpace)
        #expect(await a.next() == .trashSize)
        #expect(await b.next() == .trashSize)
    }
}
