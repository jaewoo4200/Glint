// GlintCore engine · TreeSizer: allocated size, newest mtime and counts of a subtree, with hard links counted
// once, mount points skipped and firmlinks optionally crossed. Depth-first over open fds; never follows symlinks.
import Darwin
import Foundation

public struct TreeSize: Sendable, Hashable {
    public var allocatedBytes: Int64 = 0
    public var fileCount: Int = 0
    public var directoryCount: Int = 0
    public var newestMtimeNanoseconds: Int64 = 0
    public var issues = ScanIssues()
    /// Set when the walk was cut short by `limits`.
    public var truncated = false
    /// The sample paths of `issues` that were permission denials (so they can leave with the denials).
    public var deniedSamplePaths: [String] = []

    public init() {}

    /// Records one issue, remembering its sample path as a denial when it is one.
    public mutating func record(_ kind: ScanIssueKind, path: String) {
        let sampled = issues.samplePaths.count
        issues.record(kind, path: path)
        if kind == .permissionDenied && issues.samplePaths.count > sampled { deniedSamplePaths.append(path) }
    }

    public var newestModification: Date? {
        newestMtimeNanoseconds == 0 ? nil : Date(timeIntervalSince1970: Double(newestMtimeNanoseconds) / 1e9)
    }
}

public struct WalkLimits: Sendable, Hashable {
    public var maxEntries: Int
    public var maxDepth: Int
    public var crossFirmlinks: Bool

    public init(maxEntries: Int = 5_000_000, maxDepth: Int = 128, crossFirmlinks: Bool = false) {
        self.maxEntries = maxEntries
        self.maxDepth = maxDepth
        self.crossFirmlinks = crossFirmlinks
    }
}

public enum TreeSizer {
    /// Sizes the child `name` of `parent` (a file, symlink or directory). Returns the size of the item itself for
    /// non-directories. Cancellation is checked per directory.
    public static func size(child name: String, of parent: borrowing DirHandle, limits: WalkLimits = WalkLimits(),
                            isCancelled: () -> Bool = { false }) -> Result<TreeSize, PosixError> {
        switch parent.lstat(name) {
        case .failure(let e): return .failure(e)
        case .success(let st):
            var total = TreeSize()
            if st.st_mode & S_IFMT == S_IFDIR {
                switch parent.openChild(name) {
                case .failure(let e): return .failure(e)
                case .success(let dir):
                    var seen = Set<HardLinkKey>()
                    var budget = limits.maxEntries
                    guard case .success(let sfs) = dir.statfs() else {
                        return .failure(PosixError(operation: "fstatfs", path: name))
                    }
                    walk(dir, fsid: Posix.fsid(sfs), depth: 0, limits: limits, seen: &seen, budget: &budget,
                         into: &total, path: name, isCancelled: isCancelled)
                    total.directoryCount += 1
                }
            } else {
                total.fileCount = 1
                total.allocatedBytes = Int64(st.st_blocks) * 512
                total.newestMtimeNanoseconds = Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec)
            }
            return .success(total)
        }
    }

    /// Sizes the contents of an already open directory (the directory's own entry is not counted).
    public static func size(contentsOf dir: borrowing DirHandle, limits: WalkLimits = WalkLimits(),
                            isCancelled: () -> Bool = { false }) -> Result<TreeSize, PosixError> {
        guard case .success(let sfs) = dir.statfs() else {
            return .failure(PosixError(operation: "fstatfs", path: "<fd>"))
        }
        var total = TreeSize()
        var seen = Set<HardLinkKey>()
        var budget = limits.maxEntries
        walk(dir, fsid: Posix.fsid(sfs), depth: 0, limits: limits, seen: &seen, budget: &budget, into: &total,
             path: "", isCancelled: isCancelled)
        return .success(total)
    }

    private struct HardLinkKey: Hashable { let fsid: UInt64; let inode: UInt64 }

    private static func walk(_ dir: borrowing DirHandle, fsid: UInt64, depth: Int, limits: WalkLimits,
                             seen: inout Set<HardLinkKey>, budget: inout Int, into total: inout TreeSize,
                             path: String, isCancelled: () -> Bool) {
        if isCancelled() { total.truncated = true; return }
        let entries: [DirectoryEntry]
        switch DirectoryLister.list(dir) {
        case .success(let e): entries = e
        case .failure(let error):
            total.record(ScanIssueKind(errno: error.code, ownerIsCurrentUser: nil), path: path)
            return
        }
        for entry in entries {
            if budget <= 0 { total.truncated = true; return }
            budget -= 1
            let entryPath = path.isEmpty ? entry.name : path + "/" + entry.name
            if entry.error != 0 {
                total.record(ScanIssueKind(errno: entry.error, ownerIsCurrentUser: entry.ownerUID == getuid()),
                                    path: entryPath)
                continue
            }
            total.newestMtimeNanoseconds = max(total.newestMtimeNanoseconds, entry.mtimeNanoseconds)
            switch entry.kind {
            case .file, .symlink, .other:
                total.fileCount += 1
                if entry.linkCount > 1 {
                    // A hard link counts once per walk, under the first name met.
                    if !seen.insert(HardLinkKey(fsid: fsid, inode: entry.inode)).inserted { continue }
                }
                total.allocatedBytes += entry.allocatedBytes
            case .directory:
                total.directoryCount += 1
                if entry.isDataless {
                    // An iCloud folder that is not downloaded: listing it would download it (materialize policy
                    // OFF turns that into EDEADLK). Counted as not downloaded, never entered.
                    total.record(.notDownloaded, path: entryPath)
                    continue
                }
                if depth >= limits.maxDepth { total.truncated = true; continue }
                if entry.isMountPoint { continue }   // another volume: never entered
                switch dir.openChild(entry.name) {
                case .failure(let error):
                    total.record(ScanIssueKind(errno: error.code, ownerIsCurrentUser: entry.ownerUID == getuid()),
                                        path: entryPath)
                case .success(let child):
                    var childFsid = fsid
                    if entry.isFirmlink, case .success(let csfs) = child.statfs() { childFsid = Posix.fsid(csfs) }
                    if childFsid != fsid {
                        // Another volume: a mount point (skip) or a firmlink (cross only when asked).
                        if entry.isFirmlink && limits.crossFirmlinks {
                            walk(child, fsid: childFsid, depth: depth + 1, limits: limits, seen: &seen, budget: &budget,
                                 into: &total, path: entryPath, isCancelled: isCancelled)
                        }
                        continue
                    }
                    walk(child, fsid: fsid, depth: depth + 1, limits: limits, seen: &seen, budget: &budget,
                         into: &total, path: entryPath, isCancelled: isCancelled)
                }
            }
        }
    }
}
