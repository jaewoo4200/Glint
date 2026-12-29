// GlintCore platform · NoticeActivationRelay: hands tapped notices to the `activations()` streams, and holds one that
// arrives before anybody listens. A tap on a Glint notice while Glint is not running launches the app, and the system
// reports the tap during launch, long before the alerts store subscribes; the relay keeps the latest such tap and
// gives it to the first subscriber, once. The live UserNoticeCenter and the fake share it, so both keep one contract.
import Foundation
import Synchronization

public final class NoticeActivationRelay: Sendable {
    private struct State {
        var subscribers: [Int: AsyncStream<UserNoticeKind>.Continuation] = [:]
        var next = 0
        var pending: UserNoticeKind?
        var installed = false
    }

    private let state = Mutex(State())

    public init() {}

    /// The tap held for the first subscriber, if any.
    public var pending: UserNoticeKind? { state.withLock { $0.pending } }

    /// Open `subscribe()` streams.
    public var listenerCount: Int { state.withLock { $0.subscribers.count } }

    public var isInstalled: Bool { state.withLock { $0.installed } }

    /// True the first time only: the caller installs its responder then, and never again.
    public func markInstalled() -> Bool {
        state.withLock { s in
            defer { s.installed = true }
            return !s.installed
        }
    }

    /// A stream of taps from now on; the first subscriber also gets the held tap, which is then cleared.
    public func subscribe() -> AsyncStream<UserNoticeKind> {
        AsyncStream { continuation in
            let id = state.withLock { s -> Int in
                let id = s.next
                s.next += 1
                s.subscribers[id] = continuation
                if let held = s.pending {
                    s.pending = nil
                    continuation.yield(held)
                }
                return id
            }
            continuation.onTermination = { [weak self] _ in
                _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
            }
        }
    }

    /// The user tapped the notice of `kind`: every open stream gets it, or it is held when there is none.
    public func deliver(_ kind: UserNoticeKind) {
        let subscribers = state.withLock { s -> [AsyncStream<UserNoticeKind>.Continuation] in
            if s.subscribers.isEmpty { s.pending = kind }
            return Array(s.subscribers.values)
        }
        for subscriber in subscribers { subscriber.yield(kind) }
    }
}
