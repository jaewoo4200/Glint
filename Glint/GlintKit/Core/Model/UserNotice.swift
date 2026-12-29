// GlintCore model · UserNotice: the two user notifications Glint sends (research/DECISIONS.md D7-1): free space on
// the start-up disk under the user's threshold, and the Trash over it. A notice only opens Glint on the matching
// screen; nothing is deleted from a notification.
import Foundation

public enum UserNoticeKind: String, Codable, Sendable, CaseIterable, Hashable {
    case lowDiskSpace
    case trashSize
}

public struct UserNotice: Sendable, Hashable, Identifiable {
    public var kind: UserNoticeKind
    public var title: String
    public var body: String

    public init(kind: UserNoticeKind, title: String, body: String) {
        self.kind = kind
        self.title = title
        self.body = body
    }

    /// One delivered notice per kind: posting again replaces the earlier one instead of stacking.
    public var id: String { kind.rawValue }
}

public enum UserNoticeAuthorization: String, Codable, Sendable, Hashable {
    case notDetermined
    case denied
    case authorized
}

public protocol UserNoticePosting: Sendable {
    func authorization() async -> UserNoticeAuthorization
    /// Shows the system prompt once; later calls return the stored answer.
    func requestAuthorization() async -> UserNoticeAuthorization
    func post(_ notice: UserNotice) async
    /// Removes the delivered notice of that kind (the condition cleared, or the user opened the screen).
    func withdraw(_ kind: UserNoticeKind) async
    /// The kinds the user tapped, as they happen; stays open until cancelled. A tap that came before any stream was
    /// open (the tap that launched Glint) is held, only the latest, and goes to the first stream, once.
    func activations() -> AsyncStream<UserNoticeKind>
    /// Starts listening for taps. The app calls it in applicationWillFinishLaunching, before anything subscribes, so a
    /// tap that launches Glint is not lost. Idempotent; never called in a test process against the real centre.
    func install()
}
