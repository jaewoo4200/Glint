// GlintFakes · the fakes behind alerts and the menu bar's Trash well.
//
// Public API:
//   FakeTrashSizer(world:)           TrashSizing over the fake tree's ~/.Trash (every item inside, hard links once as
//                                    the world sizes them); `.needsFullDiskAccess` under `.fullDiskAccessDenied`.
//   FakeUserNotices(world:)          UserNoticePosting. Authorization starts as the world's `noticeAuthorization`
//                                    (`.notDetermined`); `requestAuthorization` answers `.authorized`, or `.denied`
//                                    under `.noticesDenied`. Posted notices accumulate in `world.postedNotices`
//                                    (one per kind, a repost replaces); `withdraw` removes that kind.
//                                    `world.simulateNoticeActivation(_:)` reaches every open `activations()` stream.
//                                    A tap with no stream open is held (the latest) for the first one, once, as the
//                                    live centre does; `install()` is idempotent (`world.noticeResponderInstalled`).
import Foundation
import GlintCore

public struct FakeTrashSizer: TrashSizing {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func userTrash() async -> TrashReading {
        let path = world.sample.path("~/.Trash")
        let outcome: TrashReading.Outcome
        if world.has(.fullDiskAccessDenied) {
            outcome = .needsFullDiskAccess
        } else if let size = world.size(of: path) {
            let items = world.children(of: path).filter { !$0.name.hasPrefix(".") }.count
            outcome = .measured(bytes: size.bytes, itemCount: items, truncated: false)
        } else {
            outcome = .unreadable(posixCode: ENOENT)
        }
        return TrashReading(outcome: outcome, measuredAt: world.now)
    }
}

public struct FakeUserNotices: UserNoticePosting {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func authorization() async -> UserNoticeAuthorization {
        world.noticeAuthorization
    }

    public func requestAuthorization() async -> UserNoticeAuthorization {
        let current = world.noticeAuthorization
        guard current == .notDetermined else { return current }
        let answer: UserNoticeAuthorization = world.has(.noticesDenied) ? .denied : .authorized
        world.setNoticeAuthorization(answer)
        return answer
    }

    public func post(_ notice: UserNotice) async {
        guard world.noticeAuthorization == .authorized else { return }
        world.recordNotice(notice)
    }

    public func withdraw(_ kind: UserNoticeKind) async {
        world.withdrawNotice(kind)
    }

    public func activations() -> AsyncStream<UserNoticeKind> {
        world.noticeActivations()
    }

    public func install() {
        _ = world.noticeRelay.markInstalled()
    }
}
