import Foundation
@testable import GlintCore
import Testing

/// The tapped-notice relay: a tap that comes before anyone listens (a launch caused by the tap) is held, only the
/// latest one, and handed to the first listener once; taps after that flow to every open listener as before.
/// The live UserNoticeCenter is driven through `deliver(_:)`, so the real notification centre is never touched.
@Suite struct NoticeActivationRelayTests {
    /// The first element of a stream that already holds one (the stream is buffered, nothing waits on time).
    private static func first(_ stream: AsyncStream<UserNoticeKind>) async -> UserNoticeKind? {
        await stream.first { _ in true }
    }

    @Test func aTapBeforeAnyoneListensReachesTheFirstListener() async {
        // Arrange
        let relay = NoticeActivationRelay()
        relay.deliver(.trashSize)

        // Act
        let stream = relay.subscribe()

        // Assert
        #expect(await Self.first(stream) == .trashSize)
        #expect(relay.pending == nil)
    }

    @Test func onlyTheLatestEarlyTapIsHeld() async {
        // Arrange
        let relay = NoticeActivationRelay()
        relay.deliver(.trashSize)
        relay.deliver(.lowDiskSpace)

        // Act
        let stream = relay.subscribe()

        // Assert
        #expect(await Self.first(stream) == .lowDiskSpace)
    }

    @Test func theHeldTapIsDeliveredOnceAndNotToALaterListener() async {
        // Arrange
        let relay = NoticeActivationRelay()
        relay.deliver(.trashSize)
        let firstListener = relay.subscribe()

        // Act
        let secondListener = relay.subscribe()
        relay.deliver(.lowDiskSpace)

        // Assert: the first sees the held tap then the new one; the second only the new one
        var first = firstListener.makeAsyncIterator()
        var second = secondListener.makeAsyncIterator()
        #expect(await first.next() == .trashSize)
        #expect(await first.next() == .lowDiskSpace)
        #expect(await second.next() == .lowDiskSpace)
    }

    @Test func aTapAfterSubscriptionReachesEveryOpenListenerAndIsNotHeld() async {
        // Arrange
        let relay = NoticeActivationRelay()
        let a = relay.subscribe()
        let b = relay.subscribe()

        // Act
        relay.deliver(.trashSize)

        // Assert
        #expect(await Self.first(a) == .trashSize)
        #expect(await Self.first(b) == .trashSize)
        #expect(relay.pending == nil)
    }

    @Test func aTapAfterTheLastListenerLeftIsHeldAgain() async {
        // Arrange
        let relay = NoticeActivationRelay()
        do { _ = relay.subscribe() }   // the stream is dropped at once, which ends it

        // Act
        relay.deliver(.lowDiskSpace)

        // Assert: nobody was listening, so the tap waits for the next listener
        #expect(relay.listenerCount == 0)
        #expect(relay.pending == .lowDiskSpace)
    }

    @Test func installingIsIdempotent() {
        // Arrange
        let relay = NoticeActivationRelay()

        // Act
        let first = relay.markInstalled()
        let second = relay.markInstalled()

        // Assert
        #expect(first && !second)
        #expect(relay.isInstalled)
    }

    @Test func theLiveCenterHoldsATapUntilItsFirstSubscriberWithoutTouchingTheSystemCenter() async {
        // Arrange: no install() here, so UNUserNotificationCenter is never reached
        let center = UserNoticeCenter()
        center.deliver(.trashSize)

        // Act
        let stream = center.activations()
        let later = center.activations()
        center.deliver(.lowDiskSpace)

        // Assert
        var first = stream.makeAsyncIterator()
        var second = later.makeAsyncIterator()
        #expect(await first.next() == .trashSize)
        #expect(await first.next() == .lowDiskSpace)
        #expect(await second.next() == .lowDiskSpace)
    }
}
