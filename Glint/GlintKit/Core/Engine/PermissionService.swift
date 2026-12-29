// GlintCore engine · PermissionService: Full Disk Access probing with open(2). lstat and fileExists succeed on
// TCC-protected paths without FDA, so only an actual open tells the truth.
import Darwin
import Foundation

public struct PermissionService: PermissionChecking {
    public let environment: EngineEnvironment

    public init(environment: EngineEnvironment) { self.environment = environment }

    /// An estimate, never authorization to skip a per-root access check.
    /// A readable system preference or Trash alone is insufficient evidence.
    public func fullDiskAccess() async -> FullDiskAccessStatus {
        var protectedHomeReadable = false
        var inconclusive = false
        for candidate in FullDiskAccessProbe.candidates {
            switch Self.probe(environment.expand(candidate), flags: O_NOFOLLOW_ANY) {
            case .readable:
                if candidate.hasPrefix("~/Library/") { protectedHomeReadable = true }
            case .tccDenied: return .denied
            case .posixDenied, .unreadable: inconclusive = true
            case .absent: continue
            }
        }
        return protectedHomeReadable && !inconclusive ? .granted : .unknown
    }

    public func access(to root: URL) async -> RootAccess {
        Self.probe(root.path(percentEncoded: false))
    }

    public static func probe(_ path: String) -> RootAccess {
        probe(path, flags: 0)
    }

    private static func probe(_ path: String, flags: Int32) -> RootAccess {
        let fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC | flags)
        if fd >= 0 { close(fd); return .readable }
        switch errno {
        case EPERM: return .tccDenied
        case EACCES: return .posixDenied
        case ENOENT, ENOTDIR: return .absent
        default: return .unreadable
        }
    }
}
