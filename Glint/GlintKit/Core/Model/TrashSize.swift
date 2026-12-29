// GlintCore model · TrashSize: how big the user's Trash is right now, for the menu bar well and the Trash-size
// alert (research/DECISIONS.md D7-1, D7-2). Read-only: emptying the Trash stays in the Cleanup module's confirm
// sheet.
import Foundation

public struct TrashReading: Sendable, Hashable {
    public enum Outcome: Sendable, Hashable {
        /// `bytes` allocated by everything inside, hard links counted once; `truncated` when the walk hit its limits
        /// (the number is then a lower bound).
        case measured(bytes: ByteCount, itemCount: Int, truncated: Bool)
        /// ~/.Trash cannot be opened without Full Disk Access.
        case needsFullDiskAccess
        case unreadable(posixCode: Int32)
    }

    public var outcome: Outcome
    public var measuredAt: Date

    public init(outcome: Outcome, measuredAt: Date) {
        self.outcome = outcome
        self.measuredAt = measuredAt
    }

    public var bytes: ByteCount? {
        if case .measured(let bytes, _, _) = outcome { bytes } else { nil }
    }

    public var itemCount: Int? {
        if case .measured(_, let count, _) = outcome { count } else { nil }
    }
}

public protocol TrashSizing: Sendable {
    /// Sizes ~/.Trash now. Bounded (`WalkLimits`), never follows symlinks, never crosses volumes; a large Trash
    /// takes seconds, so callers sample on a schedule and keep the last reading.
    func userTrash() async -> TrashReading
}
