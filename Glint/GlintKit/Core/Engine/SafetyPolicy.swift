// GlintCore engine · SafetyPolicy: the one implementation of SafetyChecking. Every deletion root is derived here
// from a RootKind, every candidate is admitted beneath such a root with lstat-level checks, and every disposal
// reopens the parent beneath the root (no symlink anywhere in the path) and compares fingerprints first.
import Darwin
import Foundation
import Synchronization

/// Paths the policy may turn into roots. Data injected by the modules (the junk catalog, the volume list), so the
/// policy itself never trusts a string it did not derive.
public struct RootCatalog: Sendable, Hashable {
    /// junk category id -> its root specs ("~"-relative allowed), indexed by RootKind.junk.specIndex
    public var junkRoots: [String: [String]]
    /// volume UUID -> mount point of an eligible non-boot volume
    public var volumeMounts: [String: String]

    public init(junkRoots: [String: [String]] = [:], volumeMounts: [String: String] = [:]) {
        self.junkRoots = junkRoots
        self.volumeMounts = volumeMounts
    }
}

/// The parent of a candidate, opened beneath its root right before a disposal, with the leaf's fingerprint read
/// through that same descriptor. Kept open until the disposal finished: the path is never resolved again.
public struct DisposalTarget: ~Copyable, @unchecked Sendable {
    public let parent: DirHandle
    public let leaf: String
    public let fingerprint: Fingerprint
    public let parentPath: String        // F_GETPATH of parent (for trashItem and reporting)

    init(parent: consuming DirHandle, leaf: String, fingerprint: Fingerprint, parentPath: String) {
        self.parent = parent
        self.leaf = leaf
        self.fingerprint = fingerprint
        self.parentPath = parentPath
    }
}

extension RootKind {
    public var isDiskMap: Bool {
        switch self {
        case .diskMapHome, .diskMapVolume: true
        default: false
        }
    }
}

public struct SafetyPolicy: SafetyChecking {
    public let environment: EngineEnvironment
    public let catalog: RootCatalog
    public let hardDeny: [ProtectedPath]
    let denyEntries: [DenyEntry]
    private let volumes = VolumeRegistry()

    /// Non-boot volumes registered after launch (`registerVolumes`): their mount points and relative deny lists.
    final class VolumeRegistry: Sendable {
        struct Entry: Sendable { let mount: String; let deletion: VolumeDeletionPolicy }
        struct State { var mounts: [String: Entry] = [:]; var entries: [DenyEntry] = [] }
        let state = Mutex(State())
    }

    /// Registered non-boot volumes that may hold deletable items (Disk Map and volume Trash roots).
    public var writableVolumes: [(uuid: String, mount: String)] {
        volumes.state.withLock { st in
            st.mounts.compactMap { uuid, e in
                switch e.deletion {
                case .allowed, .trashOnly: (uuid, e.mount)
                case .viewOnly: nil
                }
            }.sorted { $0.0 < $1.0 }
        }
    }

    /// `extraProtected`: ProtectedPath.runtime(...) from the app; `volumeMounts`: mount points of every non-boot
    /// volume known at construction (tests); the app registers them later with `registerVolumes`.
    public init(environment: EngineEnvironment, catalog: RootCatalog = RootCatalog(),
                extraProtected: [ProtectedPath] = [], volumeMounts: [String] = []) {
        self.environment = environment
        self.catalog = catalog
        var all = ProtectedPath.defaults(home: environment.homePath) + extraProtected
        for mount in volumeMounts { all += ProtectedPath.relativeToVolume(mount) }
        hardDeny = all
        denyEntries = all.map(DenyEntry.init)
    }

    /// Replaces the registered non-boot volumes: `.diskMapVolume(uuid)` roots resolve to their mount points and
    /// each mount gets the relative deny list (System, Library, Users, backups…).
    public func registerVolumes(_ targets: [ScanTarget]) {
        var mounts: [String: VolumeRegistry.Entry] = [:]
        var entries: [DenyEntry] = []
        for t in targets where !t.isRootFileSystem {
            let mount = EngineEnvironment.normalized(t.url.path(percentEncoded: false))
            if let uuid = t.identity?.volumeUUID { mounts[uuid] = VolumeRegistry.Entry(mount: mount, deletion: t.deletion) }
            entries += ProtectedPath.relativeToVolume(mount).map(DenyEntry.init)
        }
        volumes.state.withLock { $0 = VolumeRegistry.State(mounts: mounts, entries: entries) }
    }

    /// Registered volume entries, only consulted for paths at or under a registered mount point.
    private func volumeEntries(forPath path: String) -> [DenyEntry] {
        let folded = EngineEnvironment.normalized(path).lowercased()
        return volumes.state.withLock { st in
            guard !st.entries.isEmpty else { return [] }
            let under = st.mounts.values.contains { e in
                let m = e.mount.lowercased()
                return folded == m || folded.hasPrefix(m + "/")
            }
            return under ? st.entries : []
        }
    }

    // MARK: Deny list

    struct DenyEntry: Sendable {
        let path: ProtectedPath
        let components: [String]          // folded, normalized
        let folded: String

        init(_ path: ProtectedPath) {
            self.path = path
            let normalized = EngineEnvironment.normalized(path.path)
            folded = normalized.lowercased()
            components = EngineEnvironment.components(folded)
        }
    }

    static func fold(_ path: String) -> [String] {
        EngineEnvironment.components(EngineEnvironment.normalized(path).lowercased())
    }

    private static func isPrefix(_ a: [String], of b: [String]) -> Bool {
        a.count <= b.count && Array(b.prefix(a.count)) == a
    }

    /// Why `path` itself may not be a candidate (deny list only; flags and owner are checked elsewhere).
    public func denyReason(forPath path: String, diskMap: Bool) -> ProtectionReason? {
        denyMatch(forPath: path, diskMap: diskMap)?.reason
    }

    /// The deny-list entry that matches `path`, with how it matched. An `.exact` match protects only the folder
    /// itself (scanners may still enter it); every other match covers the whole subtree.
    /// - Parameter skipping: entries with this reason are ignored (the iCloud trash exception skips `.cloudSynced`
    ///   and nothing else).
    public func denyMatch(forPath path: String, diskMap: Bool,
                          skipping: ProtectionReason? = nil) -> (reason: ProtectionReason, match: ProtectedMatch)? {
        let c = Self.fold(path)
        let extra = volumeEntries(forPath: path)
        // A subtree/prefix/suffix match covers the item and everything beneath it, so it wins over an exact match
        // on the same path (e.g. ~/Library/Cookies is both an exact user folder and a Disk Map subtree).
        var exact: (reason: ProtectionReason, match: ProtectedMatch)? = nil
        for entry in (extra.isEmpty ? denyEntries : denyEntries + extra)
        where (diskMap || !entry.path.diskMapOnly) && entry.path.reason != skipping {
            switch entry.path.match {
            case .exact:
                if exact == nil, c == entry.components { exact = (entry.path.reason, .exact) }
            case .subtree:
                if Self.isPrefix(entry.components, of: c) { return (entry.path.reason, .subtree) }
            case .childPrefix(let prefix):
                // children of entry.path whose name starts with prefix, with their subtrees, except allowBeneath
                guard c.count > entry.components.count, Self.isPrefix(entry.components, of: c),
                      c[entry.components.count].hasPrefix(prefix.lowercased()) else { continue }
                let beneath = Array(c.dropFirst(entry.components.count + 1))
                var allowed = false
                for allow in entry.path.allowBeneath {
                    let a = Self.fold(allow)
                    if beneath == a { return (entry.path.reason, .exact) }   // the allowed folder itself: a valid root
                    if Self.isPrefix(a, of: beneath) { allowed = true; break }   // strictly inside: ordinary item
                }
                if !allowed { return (entry.path.reason, entry.path.match) }
            case .componentSuffix:
                if c.contains(where: { $0.hasSuffix(entry.folded) }) { return (entry.path.reason, .componentSuffix) }
            }
        }
        return exact
    }

    // MARK: Scoped deny matching (the scanners' hot path)

    /// The deny list narrowed to one directory: only entries that lie beneath it (by components) plus the
    /// component-suffix entries. Walking down narrows it further, so a deep tree costs nothing per entry.
    public struct DenyScope: Sendable {
        fileprivate var below: [DenyEntry]    // entries whose components extend past `depth` here
        fileprivate var depth: Int
        fileprivate var inside: (reason: ProtectionReason, match: ProtectedMatch)?   // inside a protected subtree
        fileprivate var exactHere: Bool               // the directory itself is exact-protected (children are fine)
        fileprivate var fullCheck: Bool               // inside a childPrefix match: use the slow path (allowBeneath)

        /// Inside a protected subtree: every child is protected.
        public var isInsideProtectedSubtree: Bool { inside != nil }
    }

    /// Scope for the directory at `components` (absolute, as F_GETPATH gives it).
    public func denyScope(forDirectory path: String, diskMap: Bool) -> DenyScope {
        let c = Self.fold(path)
        var scope = DenyScope(below: [], depth: c.count, inside: nil, exactHere: false, fullCheck: false)
        if let m = denyMatch(forPath: path, diskMap: diskMap) {
            if m.match == .exact { scope.exactHere = true } else { scope.inside = (m.reason, m.match); return scope }
        }
        let extra = volumeEntries(forPath: path)
        for e in (extra.isEmpty ? denyEntries : denyEntries + extra) where diskMap || !e.path.diskMapOnly {
            switch e.path.match {
            case .componentSuffix: continue
            case .childPrefix:
                if e.components == c { scope.fullCheck = true }
                if e.components.count > c.count, Self.isPrefix(c, of: e.components) { scope.below.append(e) }
            case .exact, .subtree:
                if e.components.count > c.count, Self.isPrefix(c, of: e.components) { scope.below.append(e) }
            }
        }
        return scope
    }

    private var suffixEntries: [DenyEntry] { denyEntries.filter { $0.path.match == .componentSuffix } }

    /// Deny verdict for a child of the scoped directory, and the child's own scope (for directories).
    public func denyMatch(child name: String, in scope: DenyScope, parentPath: String, diskMap: Bool)
        -> (match: (reason: ProtectionReason, match: ProtectedMatch)?, childScope: DenyScope) {
        if let inside = scope.inside {
            return (inside, DenyScope(below: [], depth: scope.depth + 1, inside: inside, exactHere: false, fullCheck: false))
        }
        if scope.fullCheck {
            // Rare: directly inside a childPrefix root (e.g. ~/Library/Containers). The slow path handles allowBeneath.
            let childPath = parentPath + "/" + name
            let m = denyMatch(forPath: childPath, diskMap: diskMap)
            return (m, denyScope(forDirectory: childPath, diskMap: diskMap))
        }
        let folded = name.lowercased()
        var child = DenyScope(below: [], depth: scope.depth + 1, inside: nil, exactHere: false, fullCheck: false)
        var verdict: (reason: ProtectionReason, match: ProtectedMatch)? = nil
        for e in scope.below {
            guard e.components[scope.depth] == folded else { continue }
            if e.components.count == scope.depth + 1 {
                switch e.path.match {
                case .exact: child.exactHere = true; if verdict == nil { verdict = (e.path.reason, .exact) }   // never downgrades a subtree verdict
                case .subtree: child.inside = (e.path.reason, .subtree); verdict = (e.path.reason, .subtree)
                case .childPrefix: child.fullCheck = true
                case .componentSuffix: break
                }
            } else {
                child.below.append(e)
            }
        }
        if verdict == nil || verdict?.match == .exact {
            for e in suffixEntries where diskMap || !e.path.diskMapOnly {
                if folded.hasSuffix(e.folded) {
                    verdict = (e.path.reason, .componentSuffix)
                    child.inside = (e.path.reason, .componentSuffix)
                    break
                }
            }
        }
        return (verdict, child)
    }

    /// False when `path` lies in a protected subtree (scanners must not enter it); an exact-protected folder may
    /// still be entered because its children are ordinary items.
    public func mayDescend(intoPath path: String) -> Bool {
        guard let m = denyMatch(forPath: path, diskMap: false) else { return true }
        return m.match == .exact
    }

    /// A deny-listed path that lies strictly beneath `path` (so deleting `path` would delete it).
    public func protectedDescendant(ofPath path: String, diskMap: Bool) -> String? {
        let c = Self.fold(path)
        let extra = volumeEntries(forPath: path)
        for entry in (extra.isEmpty ? denyEntries : denyEntries + extra) where diskMap || !entry.path.diskMapOnly {
            switch entry.path.match {
            case .exact, .subtree:
                if entry.components.count > c.count, Self.isPrefix(c, of: entry.components) { return entry.path.path }
            case .childPrefix:
                // the parent folder of the prefixed children lies beneath path, or is path itself
                if entry.components.count >= c.count, Self.isPrefix(c, of: entry.components) { return entry.path.path }
            case .componentSuffix:
                continue   // cannot be enumerated without listing; the descendant walk (TreeSizer) reports them
            }
        }
        return nil
    }

    // MARK: Roots

    func rootPath(for kind: RootKind) -> String? {
        let home = environment.homePath
        switch kind {
        case .junk(let category, let index):
            guard let roots = catalog.junkRoots[category], roots.indices.contains(index) else { return nil }
            return environment.expand(roots[index])
        case .diskMapHome, .clutter(.home): return home
        case .clutter(.downloads): return home + "/Downloads"
        case .diskMapVolume(let uuid): return catalog.volumeMounts[uuid] ?? volumes.state.withLock { $0.mounts[uuid]?.mount }
        case .volumeTrash(let uuid):
            guard let mount = catalog.volumeMounts[uuid] ?? volumes.state.withLock({ $0.mounts[uuid]?.mount }) else { return nil }
            return mount + "/.Trashes/\(getuid())"
        case .appFolder(let folder):
            switch folder {
            case .applications: return "/Applications"
            case .userApplications: return home + "/Applications"
            case .setapp: return "/Applications/Setapp"
            case .userSetapp: return home + "/Applications/Setapp"
            case .steam: return home + "/Library/Application Support/Steam/steamapps/common"
            case .jetbrainsToolbox: return home + "/Applications/JetBrains Toolbox"
            }
        case .library(let location):
            guard let first = location.paths.first else { return nil }
            return Self.expandLocation(first, environment: environment)
        case .installers(let scope):
            switch scope {
            case .downloads: return home + "/Downloads"
            case .desktop: return home + "/Desktop"
            }
        case .electronAppSupport(let folder):
            guard Self.isPlainFolderName(folder) else { return nil }
            return home + "/Library/Application Support/" + folder
        }
    }

    /// One literal path component: not empty, not hidden, no separator, no NUL (an Electron app's folder name).
    static func isPlainFolderName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix(".") && !name.contains("/") && !name.contains("\0") && name.count <= Int(NAME_MAX)
    }

    /// "~" against the environment's home, "$DARWIN_USER_CACHE_DIR" / "$DARWIN_USER_TEMP_DIR" via confstr(3).
    static func expandLocation(_ path: String, environment: EngineEnvironment) -> String? {
        if path.hasPrefix("$DARWIN_USER_CACHE_DIR") || path.hasPrefix("$DARWIN_USER_TEMP_DIR") {
            let name = path.hasPrefix("$DARWIN_USER_CACHE_DIR") ? _CS_DARWIN_USER_CACHE_DIR : _CS_DARWIN_USER_TEMP_DIR
            var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
            guard confstr(name, &buffer, buffer.count) > 0 else { return nil }
            let dir = buffer.withUnsafeBufferPointer { String(cString: $0.baseAddress!) }
            let trimmed = dir.hasSuffix("/") ? String(dir.dropLast()) : dir
            return EngineEnvironment.normalized(trimmed)
        }
        return environment.expand(path)
    }

    static func rootID(for kind: RootKind) -> String {
        switch kind {
        case .junk(let c, let i): "junk.\(c).\(i)"
        case .diskMapHome: "diskMap.home"
        case .diskMapVolume(let uuid): "volume.\(uuid)"
        case .appFolder(let f): "apps.\(f.rawValue)"
        case .library(let l): "library.\(l.rawValue)"
        case .installers(let s): "installers.\(s.rawValue)"
        case .clutter(let s): "clutter.\(s.rawValue)"
        case .volumeTrash(let uuid): "volumeTrash.\(uuid)"
        case .electronAppSupport(let folder): "electron.\(folder)"
        }
    }

    /// Opens `path` component by component. A symlinked component is followed at most 8 times, each hop
    /// re-checked against the deny list, and the final canonical path is reported as `redirectedTo`.
    private struct OpenedRoot: ~Copyable {
        let handle: DirHandle
        let canonical: String
        let redirectedTo: String?
    }

    private func openRoot(path: String) -> Result<OpenedRoot, Refusal> {
        var current = path
        var redirected: String? = nil
        for _ in 0..<8 {
            switch Posix.openComponents(current) {
            case .opened(let handle, let canonical):
                // After any hop the canonical (F_GETPATH) path is what the root really is.
                return .success(OpenedRoot(handle: handle, canonical: canonical,
                                           redirectedTo: redirected == nil ? nil : canonical))
            case .redirected(let component, let prefix, let target):
                let rest = current.dropFirst((prefix + "/" + component).count)
                let base = target.hasPrefix("/") ? target : prefix + "/" + target
                let next = EngineEnvironment.normalized(base + rest)
                if let m = denyMatch(forPath: next, diskMap: false), m.match != .exact {
                    return .failure(.redirectedRoot(next))
                }
                redirected = next
                current = next
            case .failed(let error, _):
                switch error.code {
                case ENOENT, ENOTDIR: return .failure(.vanished)
                case EPERM: return .failure(.needsFullDiskAccess)
                case EACCES: return .failure(.posix(EACCES))
                default: return .failure(.posix(error.code))
                }
            }
        }
        return .failure(.redirectedRoot(current))
    }

    private func volumeIdentity(of dir: borrowing DirHandle) -> VolumeIdentity? {
        guard case .success(let sfs) = dir.statfs() else { return nil }
        let attrs = VolumeAttributes.read(dir)
        let mount = Posix.mountString(sfs.f_mntonname)
        let creation = try? URL(filePath: mount).resourceValues(forKeys: [.volumeCreationDateKey]).volumeCreationDate
        return VolumeIdentity(statfs: sfs, volumeUUID: attrs?.uuid, creationDate: creation)
    }

    public func makeRoot(_ kind: RootKind) -> Result<AllowedRoot, Refusal> {
        // A registered volume that is view-only (Time Machine, another macOS install, read-only, network) is never
        // a deletion root, whatever path it resolves to.
        switch kind {
        case .diskMapVolume(let uuid), .volumeTrash(let uuid):
            if let entry = volumes.state.withLock({ $0.mounts[uuid] }), case .viewOnly = entry.deletion {
                return .failure(.viewOnlyVolume)
            }
        default: break
        }
        guard let path = rootPath(for: kind) else { return .failure(.vanished) }
        if let refusal = environment.refusal(forRoot: path) { return .failure(refusal) }
        switch openRoot(path: path) {
        case .failure(let r): return .failure(r)
        case .success(let opened):
            let handle = opened.handle
            let canonical = opened.canonical
            let redirectedTo = opened.redirectedTo
            if let refusal = environment.refusal(forRoot: canonical) { return .failure(refusal) }
            let icloudTrash = Self.isICloudTrashKind(kind)
            if icloudTrash, redirectedTo != nil { return .failure(.redirectedRoot(canonical)) }
            if let m = denyMatch(forPath: canonical, diskMap: false), m.match != .exact {
                // A root may be an exact-protected folder (its children are the candidates), never a subtree of a
                // system area or a data store. The one exception: the iCloud trash category's own folders.
                let trashException = icloudTrash && m.reason == .cloudSynced
                    && ICloudTrashRule.isAllowedRoot(canonical, home: environment.homePath)
                    && denyMatch(forPath: canonical, diskMap: false, skipping: .cloudSynced).map { $0.match == .exact } ?? true
                if !trashException { return .failure(.denylisted(canonical)) }
            }
            guard case .success(let st) = handle.stat(), case .success(let sfs) = handle.statfs() else {
                return .failure(.posix(errno))
            }
            let fsid = Posix.fsid(sfs)
            guard let volume = volumeIdentity(of: handle) else { return .failure(.posix(errno)) }
            let attrs = VolumeAttributes.read(handle)
            if sfs.f_flags & UInt32(MNT_RDONLY) != 0 { return .failure(.readOnlyVolume) }
            return .success(AllowedRoot(id: Self.rootID(for: kind), kind: kind, canonicalPath: canonical,
                                        fingerprint: Fingerprint(stat: st, fsid: fsid), volume: volume,
                                        isCaseSensitive: attrs?.isCaseSensitive ?? false, redirectedTo: redirectedTo))
        }
    }

    // MARK: Location keys

    public func locationKey(for url: URL) -> LocationKey? {
        let path = url.path(percentEncoded: false)
        let leaf = url.lastPathComponent
        let parent = url.deletingLastPathComponent().path(percentEncoded: false)
        guard !leaf.isEmpty, leaf != "/" else { return nil }
        switch Posix.openComponents(parent) {
        case .opened(_, let canonical): return (canonical == "/" ? "" : canonical) + "/" + leaf
        default: return EngineEnvironment.normalized(path)
        }
    }

    // MARK: Opening beneath a root

    /// Reopens the root, checks it is the same directory as at scan time, then opens the candidate's parent
    /// beneath it (O_RESOLVE_BENEATH | O_NOFOLLOW_ANY) and lstat's the leaf through that descriptor.
    private func open(relativeComponents: [String], root: AllowedRoot) -> Result<DisposalTarget, Refusal> {
        guard !relativeComponents.isEmpty else { return .failure(.isRoot) }
        guard !relativeComponents.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty || $0.contains("/") }) else {
            return .failure(.notBeneathRoot)
        }
        if let refusal = environment.refusal(forRoot: root.canonicalPath) { return .failure(refusal) }
        let rootHandle: DirHandle
        switch Posix.openComponents(root.canonicalPath) {
        case .opened(let h, _): rootHandle = h
        case .redirected: return .failure(.redirectedRoot(root.canonicalPath))
        case .failed(let e, _): return .failure(e.isNotFound ? .vanished : .posix(e.code))
        }
        guard case .success(let rst) = rootHandle.stat() else { return .failure(.posix(errno)) }
        if rst.st_ino != root.fingerprint.inode
            || Int64(rst.st_birthtimespec.tv_sec) * 1_000_000_000 + Int64(rst.st_birthtimespec.tv_nsec) != root.fingerprint.birthtimeNanoseconds {
            return .failure(.changed("root"))
        }
        guard let volume = volumeIdentity(of: rootHandle) else { return .failure(.posix(errno)) }
        if !volume.isSameVolume(as: root.volume) { return .failure(.volumeChanged) }

        let leaf = relativeComponents.last!
        let parentComponents = relativeComponents.dropLast()
        let parentHandle: DirHandle
        if parentComponents.isEmpty {
            parentHandle = rootHandle
        } else {
            switch rootHandle.openChild(parentComponents.joined(separator: "/"), beneath: true) {
            case .success(let h): parentHandle = h
            case .failure(let e):
                if e.isSymlink { return .failure(.symlinkInPath) }
                if e.isNotFound { return .failure(.vanished) }
                return .failure(.posix(e.code))
            }
        }
        guard case .success(let psfs) = parentHandle.statfs() else { return .failure(.posix(errno)) }
        if Posix.fsid(psfs) != root.volume.fsid && Posix.fsid(psfs) != volume.fsid { return .failure(.crossesVolume) }
        switch parentHandle.lstat(leaf) {
        case .failure(let e): return .failure(e.isNotFound ? .vanished : .posix(e.code))
        case .success(let st):
            guard case .success(let parentPath) = parentHandle.currentPath() else { return .failure(.posix(errno)) }
            let fingerprint = Fingerprint(stat: st, fsid: Posix.fsid(psfs))
            return .success(DisposalTarget(parent: parentHandle, leaf: leaf, fingerprint: fingerprint,
                                           parentPath: parentPath))
        }
    }

    static func isICloudTrashKind(_ kind: RootKind) -> Bool {
        if case .junk(let category, _) = kind { return category == GlintJunkCatalog.icloudTrashID }
        return false
    }

    /// The iCloud trash exception applies to this path for this origin (ICloudTrashRule).
    func isICloudTrashItem(_ path: String, origin: CandidateOrigin, root: AllowedRoot) -> Bool {
        ICloudTrashRule.isICloudTrashOrigin(origin) && Self.isICloudTrashKind(root.kind)
            && ICloudTrashRule.isTrashChild(path, home: environment.homePath)
    }

    /// Flag, owner, deny-list, descendant and ignore checks shared by admit and revalidate. `icloudTrashItem`: the
    /// cloud-synced deny entry is skipped and a dataless item is allowed, but a symlink is refused.
    private func check(path: String, fingerprint: Fingerprint, root: AllowedRoot, ignore: IgnoreMatcher,
                       allowOtherOwner: Bool = false, icloudTrashItem: Bool = false) -> Refusal? {
        if fingerprint.isSIPRestricted { return .sipRestricted }
        if fingerprint.isNoUnlink { return .noUnlinkFlag }
        if fingerprint.isImmutable { return .immutable }
        if fingerprint.isDataless && !icloudTrashItem { return .notDownloaded }
        if icloudTrashItem && fingerprint.isSymlink { return .symlinkInPath }
        if !allowOtherOwner, fingerprint.ownerUID != getuid() && !root.volume.ignoresOwnership { return .otherOwner }
        if fingerprint.isRegularFile && fingerprint.linkCount > 1 { return .hardLinked }
        if let reason = denyMatch(forPath: path, diskMap: root.kind.isDiskMap,
                                  skipping: icloudTrashItem ? .cloudSynced : nil)?.reason {
            switch reason {
            case .cloudSynced: return .cloudSynced
            case .ownData: return .ownData
            case .userContainerRoot: return .protectedUserData(path)
            default: return .denylisted(path)
            }
        }
        if let beneath = protectedDescendant(ofPath: path, diskMap: true) { return .containsProtected(beneath) }
        if ignore.isIgnored(path: path) { return .ignoredByUser }
        if let beneath = ignore.ignoredDescendant(of: path) { return .containsIgnored(beneath) }
        return nil
    }

    private func relativeComponents(of url: URL, beneath root: AllowedRoot) -> [String]? {
        let path = EngineEnvironment.normalized(url.path(percentEncoded: false))
        let rootComponents = EngineEnvironment.components(root.canonicalPath)
        let components = EngineEnvironment.components(path)
        guard components.count > rootComponents.count else { return nil }
        let head = Array(components.prefix(rootComponents.count))
        let same = root.isCaseSensitive ? head == rootComponents
            : head.map { $0.lowercased() } == rootComponents.map { $0.lowercased() }
        guard same else { return nil }
        return Array(components.dropFirst(rootComponents.count))
    }

    /// - Parameter allowOtherOwner: a tool-backed row the tool removes itself (a root-owned runtime image): every
    ///   check but ownership still applies (flags, deny list, protected and ignored descendants, the ignore list).
    public func admit(_ url: URL, root: AllowedRoot, origin: CandidateOrigin, disposal: DisposalMethod,
                      ignore: IgnoreMatcher, allowOtherOwner: Bool) -> Result<Candidate, Refusal> {
        guard let relative = relativeComponents(of: url, beneath: root) else { return .failure(.notBeneathRoot) }
        switch open(relativeComponents: relative, root: root) {
        case .failure(let r): return .failure(r)
        case .success(let target):
            let path = target.parentPath + "/" + target.leaf
            let icloudTrashItem = isICloudTrashItem(path, origin: origin, root: root)
            if let refusal = check(path: path, fingerprint: target.fingerprint, root: root, ignore: ignore,
                                   allowOtherOwner: allowOtherOwner, icloudTrashItem: icloudTrashItem) {
                return .failure(refusal)
            }
            // An iCloud trash item is ubiquitous by nature; anywhere else that means synced, view-only.
            if !icloudTrashItem, let refusal = Self.ubiquityRefusal(path: path, read: {
                try URL(filePath: path).resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem
            }) {
                return .failure(refusal)
            }
            let cloudOnly = icloudTrashItem && target.fingerprint.isDataless
            let needsAdmin = faccessat(target.parent.fd, ".", W_OK, 0) != 0
            return .success(Candidate(id: path, origin: origin, root: root, relativeComponents: relative,
                                      fingerprint: target.fingerprint,
                                      allocatedBytes: cloudOnly ? 0 : target.fingerprint.allocatedBytes,
                                      newestModification: nil, cloud: cloudOnly ? .dataless : .local,
                                      preferredDisposal: disposal, ownerHint: nil, needsAdmin: needsAdmin))
        }
    }

    /// Synced items are view-only. A status that cannot be read (a file-provider error) is refused the same way:
    /// "could not check" is never "local, safe to delete".
    static func ubiquityRefusal(path: String, read: () throws -> Bool?) -> Refusal? {
        do {
            return try read() == true ? .cloudSynced : nil
        } catch {
            Log.safety.error("iCloud status of \(path, privacy: .private) unreadable: \(String(describing: error), privacy: .private)")
            return .cloudSynced
        }
    }

    public func revalidate(_ candidate: Candidate, ignore: IgnoreMatcher) -> Result<Fingerprint, Refusal> {
        switch openForDisposal(candidate, ignore: ignore) {
        case .failure(let r): return .failure(r)
        case .success(let target): return .success(target.fingerprint)
        }
    }

    /// The disposer's entry point: everything `revalidate` checks, plus the open parent to act through.
    public func openForDisposal(_ candidate: Candidate, ignore: IgnoreMatcher) -> Result<DisposalTarget, Refusal> {
        switch open(relativeComponents: candidate.relativeComponents, root: candidate.root) {
        case .failure(let r): return .failure(r)
        case .success(let target):
            if let field = target.fingerprint.changedField(since: candidate.fingerprint) { return .failure(.changed(field)) }
            let path = target.parentPath + "/" + target.leaf
            if let refusal = check(path: path, fingerprint: target.fingerprint, root: candidate.root, ignore: ignore,
                                   icloudTrashItem: isICloudTrashItem(path, origin: candidate.origin, root: candidate.root)) {
                return .failure(refusal)
            }
            return .success(target)
        }
    }

    public func protection(ofPath path: String, fingerprint: Fingerprint, root: AllowedRoot) -> ProtectionReason? {
        if fingerprint.isSIPRestricted { return .sipRestricted }
        if fingerprint.isNoUnlink || fingerprint.isImmutable { return .noUnlink }
        if fingerprint.isDataless { return .notDownloaded }
        if fingerprint.ownerUID != getuid() && !root.volume.ignoresOwnership { return .rootOwned }
        if let reason = denyReason(forPath: path, diskMap: true) { return reason }
        if protectedDescendant(ofPath: path, diskMap: true) != nil { return .containsProtected }
        return nil
    }
}
