// GlintCore engine · TrashSizer: the live TrashSizing. Opens ~/.Trash component by component (no symlink is
// followed), then sizes its contents with TreeSizer: allocated bytes, hard links once, mount points skipped,
// bounded by `limits`. EPERM on the open is "needs Full Disk Access" (the Trash is TCC-protected).
import Darwin
import Foundation

public struct TrashSizer: TrashSizing {
    public let environment: EngineEnvironment
    public let limits: WalkLimits
    private let now: @Sendable () -> Date

    public init(environment: EngineEnvironment, limits: WalkLimits = WalkLimits(maxEntries: 500_000, maxDepth: 32),
                now: @escaping @Sendable () -> Date = { Date() }) {
        self.environment = environment
        self.limits = limits
        self.now = now
    }

    public func userTrash() async -> TrashReading {
        let path = environment.expand("~/.Trash")
        let outcome = await Task.detached(priority: .utility) { Self.measure(path, limits: limits) }.value
        return TrashReading(outcome: outcome, measuredAt: now())
    }

    static func measure(_ path: String, limits: WalkLimits) -> TrashReading.Outcome {
        switch Posix.openComponents(path) {
        case .redirected:
            return .unreadable(posixCode: ELOOP)
        case .failed(let error, _):
            return error.code == EPERM ? .needsFullDiskAccess : .unreadable(posixCode: error.code)
        case .opened(let dir, _):
            let itemCount: Int
            switch DirectoryLister.list(dir) {
            case .success(let entries): itemCount = entries.filter { $0.error == 0 && !$0.name.hasPrefix(".") }.count
            case .failure(let error): return .unreadable(posixCode: error.code)
            }
            // getattrlistbulk enumerates from the fd's offset: the listing above consumed it, so rewind before the walk.
            guard lseek(dir.fd, 0, SEEK_SET) == 0 else { return .unreadable(posixCode: errno) }
            switch TreeSizer.size(contentsOf: dir, limits: limits, isCancelled: { Task.isCancelled }) {
            case .success(let size):
                return .measured(bytes: size.allocatedBytes, itemCount: itemCount, truncated: size.truncated)
            case .failure(let error):
                return .unreadable(posixCode: error.code)
            }
        }
    }
}
