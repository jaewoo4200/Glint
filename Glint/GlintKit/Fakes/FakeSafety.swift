// GlintFakes · FakeSafetyPolicy: SafetyChecking as pure path matching over the fake world (no lstat, no open).
//
// Public API:
//   FakeSafetyPolicy(world:)   SafetyChecking + RootResolving (`resolveRoot` is `makeRoot`, as for the live policy;
//                              `updateVolumes` registers the targets `.diskMapVolume(uuid)` resolves against):
//                              makeRoot / admit / revalidate / protection / locationKey / hardDeny, with the live
//                              SafetyPolicy's refusal kinds and check order. The fake scanners, the map session and
//                              the fake disposal all go through it, so ignored, protected, replaced and vanished
//                              items are refused the same way everywhere.
import Foundation
import GlintCore

public struct FakeSafetyPolicy: SafetyChecking, RootResolving {
    let world: FakeWorld
    let deny: FakeDenyList

    public init(world: FakeWorld) {
        self.world = world
        deny = FakeDenyList(sample: world.sample)
    }

    public var hardDeny: [ProtectedPath] { deny.paths }

    public func locationKey(for url: URL) -> LocationKey? {
        let path = FakePath.normalized(url)
        return path == "/" ? nil : path
    }

    // MARK: Roots

    func rootPath(for kind: RootKind) -> String? {
        let sample = world.sample
        let home = sample.home
        switch kind {
        case .junk(let category, let index):
            guard let definition = sample.catalog.first(where: { $0.id == category }),
                  definition.roots.indices.contains(index) else { return nil }
            switch definition.roots[index] {
            case .children, .item, .glob: return definition.roots[index].rootPath.map(sample.path)
            case .mountedVolumeTrashes, .tool, .electronCaches: return nil   // resolved through .volumeTrash / .electronAppSupport
            }
        case .diskMapHome, .clutter(.home): return home
        case .clutter(.downloads): return home + "/Downloads"
        case .diskMapVolume(let uuid):
            return registered(uuid).map { FakePath.normalized($0.url) }
        case .volumeTrash(let uuid):
            return registered(uuid).map { FakePath.normalized($0.url) + "/.Trashes/\(sample.uid)" }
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
            // The first of the location's paths, "~" against the sample home; confstr dirs have no fake equivalent.
            guard let first = location.paths.first, !first.hasPrefix("$") else { return nil }
            return first.hasPrefix("~") ? home + first.dropFirst(1) : first
        case .installers(let scope):
            switch scope {
            case .downloads: return home + "/Downloads"
            case .desktop: return home + "/Desktop"
            }
        case .electronAppSupport(let folder):
            let plain = !folder.isEmpty && !folder.hasPrefix(".") && !folder.contains("/")
            return plain ? home + "/Library/Application Support/" + folder : nil
        }
    }

    /// A registered non-boot volume (`RootResolving.updateVolumes`).
    func registered(_ uuid: String) -> ScanTarget? {
        world.registeredVolumes.first { $0.identity?.volumeUUID == uuid && !$0.isRootFileSystem }
    }

    /// Registered volumes whose Trash Disk Map and Cleanup may empty (`.allowed` or `.trashOnly`), by UUID.
    var writableVolumeUUIDs: [String] {
        world.registeredVolumes.filter { target in
            if target.isRootFileSystem { return false }
            if case .viewOnly = target.deletion { return false }
            return true
        }.compactMap(\.identity?.volumeUUID).sorted()
    }

    static func rootID(for kind: RootKind) -> String {
        switch kind {
        case .junk(let c, let i): "junk.\(c).\(i)"
        case .diskMapHome: "diskMap.home"
        case .diskMapVolume(let uuid): "volume.\(uuid)"
        case .volumeTrash(let uuid): "volumeTrash.\(uuid)"
        case .appFolder(let f): "apps.\(f.rawValue)"
        case .library(let l): "library.\(l.rawValue)"
        case .installers(let s): "installers.\(s.rawValue)"
        case .clutter(let s): "clutter.\(s.rawValue)"
        case .electronAppSupport(let folder): "electron.\(folder)"
        }
    }

    /// Places that answer EPERM without Full Disk Access: the probe candidates, the disk map's consent-gated
    /// prefixes and every junk root that requires it.
    var fullDiskAccessPaths: [String] {
        let sample = world.sample
        var paths = (FullDiskAccessProbe.candidates + BoundaryPolicy.defaultConsentGatedPrefixes).map(sample.path)
        for definition in sample.catalog {
            for spec in definition.roots where spec.requiresFullDiskAccess {
                switch spec {
                case .mountedVolumeTrashes: paths += sample.volumes.filter(\.hasEligibleTrash).map { $0.mount + "/.Trashes" }
                case .item(let path, _): paths.append(sample.path(path))
                default: if let root = spec.rootPath { paths.append(sample.path(root)) }
                }
            }
        }
        return paths
    }

    func requiresFullDiskAccess(_ path: String) -> Bool {
        fullDiskAccessPaths.contains { FakePath.isWithin(path, $0) }
    }

    public func makeRoot(_ kind: RootKind) -> Result<AllowedRoot, Refusal> {
        switch kind {
        case .diskMapVolume(let uuid), .volumeTrash(let uuid):
            // A registered view-only volume is never a deletion root, whatever path it resolves to.
            if let target = registered(uuid), case .viewOnly = target.deletion { return .failure(.viewOnlyVolume) }
        default: break
        }
        guard let path = rootPath(for: kind) else { return .failure(.vanished) }
        let volume = world.volume(containing: path)
        guard world.isMounted(volume), let item = world.item(at: path), item.isContainer else {
            return .failure(.vanished)
        }
        let needsAccess: Bool
        if case .junk(let category, let index) = kind,
           let definition = world.sample.catalog.first(where: { $0.id == category }) {
            needsAccess = definition.roots[index].requiresFullDiskAccess
        } else {
            needsAccess = requiresFullDiskAccess(path)
        }
        if needsAccess, world.has(.fullDiskAccessDenied) { return .failure(.needsFullDiskAccess) }
        switch kind {
        case .junk, .volumeTrash: if world.has(.junkRootsUnreadable) { return .failure(.posix(EACCES)) }
        default: break
        }
        if let match = deny.match(forPath: path, diskMap: false), match.match != .exact {
            // A root may be an exact-protected folder (its children are the candidates), never a subtree of a
            // system area or a data store. The one exception: the iCloud trash category's own folders.
            let trashException = Self.isICloudTrashKind(kind) && match.reason == .cloudSynced
                && ICloudTrashRule.isAllowedRoot(path, home: world.sample.home)
                && deny.match(forPath: path, diskMap: false, skipping: .cloudSynced).map { $0.match == .exact } ?? true
            if !trashException { return .failure(.denylisted(path)) }
        }
        if volume.isReadOnly { return .failure(.readOnlyVolume) }
        return .success(AllowedRoot(id: Self.rootID(for: kind), kind: kind, canonicalPath: path,
                                    fingerprint: item.fingerprint(fsid: volume.identity.fsid), volume: volume.identity,
                                    isCaseSensitive: false))
    }

    public func resolveRoot(_ kind: RootKind) async -> Result<AllowedRoot, Refusal> { makeRoot(kind) }

    /// Records the targets in the world; `.diskMapVolume(uuid)` then resolves to that target's mount point.
    public func updateVolumes(_ targets: [ScanTarget]) async { world.registerVolumes(targets) }

    // MARK: Admit and revalidate

    /// Root still the same directory, every component between root and leaf present and no symlink, leaf present.
    private func locate(_ relative: [String], root: AllowedRoot) -> Result<(path: String, item: SampleItem), Refusal> {
        guard !relative.isEmpty else { return .failure(.isRoot) }
        guard !relative.contains(where: { $0 == "." || $0 == ".." || $0.isEmpty || $0.contains("/") }) else {
            return .failure(.notBeneathRoot)
        }
        guard world.isReachable(root.canonicalPath), let rootItem = world.item(at: root.canonicalPath) else {
            return .failure(.vanished)
        }
        let rootPrint = rootItem.fingerprint(fsid: root.volume.fsid)
        if rootPrint.inode != root.fingerprint.inode
            || rootPrint.birthtimeNanoseconds != root.fingerprint.birthtimeNanoseconds {
            return .failure(.changed("root"))
        }
        var path = root.canonicalPath
        for (index, name) in relative.enumerated() {
            path = FakePath.join(path, name)
            guard let item = world.item(at: path) else { return .failure(.vanished) }
            if index < relative.count - 1, item.kind == .symlink { return .failure(.symlinkInPath) }
        }
        guard let item = world.item(at: path) else { return .failure(.vanished) }
        if world.volume(containing: path).identity.fsid != root.volume.fsid { return .failure(.crossesVolume) }
        return .success((path, item))
    }

    static func isICloudTrashKind(_ kind: RootKind) -> Bool {
        if case .junk(let category, _) = kind { return category == GlintJunkCatalog.icloudTrashID }
        return false
    }

    /// The live policy's iCloud trash exception (ICloudTrashRule): this origin, this category's root, a direct child.
    func isICloudTrashItem(_ path: String, origin: CandidateOrigin, root: AllowedRoot) -> Bool {
        ICloudTrashRule.isICloudTrashOrigin(origin) && Self.isICloudTrashKind(root.kind)
            && ICloudTrashRule.isTrashChild(path, home: world.sample.home)
    }

    /// Flag, owner, deny-list, descendant and ignore checks, in the live order.
    private func check(path: String, fingerprint: Fingerprint, root: AllowedRoot, ignore: IgnoreMatcher,
                       allowOtherOwner: Bool = false, icloudTrashItem: Bool = false) -> Refusal? {
        if fingerprint.isSIPRestricted { return .sipRestricted }
        if fingerprint.isNoUnlink { return .noUnlinkFlag }
        if fingerprint.isImmutable { return .immutable }
        if fingerprint.isDataless && !icloudTrashItem { return .notDownloaded }
        if icloudTrashItem && fingerprint.isSymlink { return .symlinkInPath }
        if !allowOtherOwner, fingerprint.ownerUID != world.sample.uid && !root.volume.ignoresOwnership { return .otherOwner }
        if fingerprint.isRegularFile && fingerprint.linkCount > 1 { return .hardLinked }
        if let reason = deny.match(forPath: path, diskMap: root.kind.isDiskMap,
                                   skipping: icloudTrashItem ? .cloudSynced : nil)?.reason {
            switch reason {
            case .cloudSynced: return .cloudSynced
            case .ownData: return .ownData
            case .userContainerRoot: return .protectedUserData(path)
            default: return .denylisted(path)
            }
        }
        if let beneath = deny.protectedDescendant(ofPath: path, diskMap: true) { return .containsProtected(beneath) }
        if ignore.isIgnored(path: path) { return .ignoredByUser }
        if let beneath = ignore.ignoredDescendant(of: path) { return .containsIgnored(beneath) }
        return nil
    }

    func relativeComponents(of url: URL, beneath root: AllowedRoot) -> [String]? {
        let rootComponents = FakePath.components(root.canonicalPath)
        let components = FakePath.components(FakePath.normalized(url))
        guard components.count > rootComponents.count,
              components.prefix(rootComponents.count).map({ $0.lowercased() }) == rootComponents.map({ $0.lowercased() })
        else { return nil }
        return Array(components.dropFirst(rootComponents.count))
    }

    /// Like the live admit; the candidate's size and newest modification are the subtree's (the live scanners fill
    /// them in after admit).
    public func admit(_ url: URL, root: AllowedRoot, origin: CandidateOrigin, disposal: DisposalMethod,
                      ignore: IgnoreMatcher, allowOtherOwner: Bool) -> Result<Candidate, Refusal> {
        guard let relative = relativeComponents(of: url, beneath: root) else { return .failure(.notBeneathRoot) }
        switch locate(relative, root: root) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let (path, item)):
            let fp = item.fingerprint(fsid: root.volume.fsid)
            let icloudTrashItem = isICloudTrashItem(path, origin: origin, root: root)
            if let refusal = check(path: path, fingerprint: fp, root: root, ignore: ignore, allowOtherOwner: allowOtherOwner,
                                   icloudTrashItem: icloudTrashItem) {
                return .failure(refusal)
            }
            if !icloudTrashItem, world.cloudState(of: path) == .synced { return .failure(.cloudSynced) }
            let cloudOnly = icloudTrashItem && fp.isDataless
            let totals = world.totals(path)
            return .success(Candidate(id: path, origin: origin, root: root, relativeComponents: relative,
                                      fingerprint: fp, allocatedBytes: cloudOnly ? 0 : totals?.bytes ?? 0,
                                      newestModification: totals?.newest, cloud: cloudOnly ? .dataless : .local,
                                      preferredDisposal: disposal, ownerHint: nil, needsAdmin: false))
        }
    }

    public func revalidate(_ candidate: Candidate, ignore: IgnoreMatcher) -> Result<Fingerprint, Refusal> {
        switch locate(candidate.relativeComponents, root: candidate.root) {
        case .failure(let refusal): return .failure(refusal)
        case .success(let (path, item)):
            let fp = item.fingerprint(fsid: candidate.root.volume.fsid)
            if let field = fp.changedField(since: candidate.fingerprint) { return .failure(.changed(field)) }
            if let refusal = check(path: path, fingerprint: fp, root: candidate.root, ignore: ignore,
                                   icloudTrashItem: isICloudTrashItem(path, origin: candidate.origin, root: candidate.root)) {
                return .failure(refusal)
            }
            return .success(fp)
        }
    }

    public func protection(ofPath path: String, fingerprint: Fingerprint, root: AllowedRoot) -> ProtectionReason? {
        if fingerprint.isSIPRestricted { return .sipRestricted }
        if fingerprint.isNoUnlink || fingerprint.isImmutable { return .noUnlink }
        if fingerprint.isDataless { return .notDownloaded }
        if fingerprint.ownerUID != world.sample.uid && !root.volume.ignoresOwnership { return .rootOwned }
        if let reason = deny.reason(forPath: path, diskMap: true) { return reason }
        if deny.protectedDescendant(ofPath: path, diskMap: true) != nil { return .containsProtected }
        return nil
    }
}

/// The hard deny list of the sample machine and the live policy's matching rules over it.
struct FakeDenyList: Sendable {
    let paths: [ProtectedPath]
    private let entries: [(path: ProtectedPath, components: [String], folded: String)]

    /// Defaults for the sample home, the running Glint.app, and the per-volume rules for every non-boot volume of
    /// the sample (registered or not: the fake never lets a volume go unprotected).
    init(sample: SampleData) {
        var all = ProtectedPath.defaults(home: sample.home)
        all += ProtectedPath.runtime(bundleURL: URL(filePath: sample.bundlePath, directoryHint: .isDirectory),
                                     attachedImagePaths: [])
        for volume in sample.volumes where !volume.isStartup { all += ProtectedPath.relativeToVolume(volume.mount) }
        self.init(paths: all)
    }

    init(paths all: [ProtectedPath]) {
        paths = all
        entries = all.map { p in
            // Component suffixes (".photoslibrary") are not paths: only absolute entries are normalized.
            let folded = (p.path.hasPrefix("/") ? FakePath.normalized(p.path) : p.path).lowercased()
            return (p, FakePath.components(folded), folded)
        }
    }

    private static func fold(_ path: String) -> [String] { FakePath.components(path.lowercased()) }

    private static func isPrefix(_ a: [String], of b: [String]) -> Bool {
        a.count <= b.count && Array(b.prefix(a.count)) == a
    }

    /// Why `path` itself may not be a candidate.
    func reason(forPath path: String, diskMap: Bool) -> ProtectionReason? { match(forPath: path, diskMap: diskMap)?.reason }

    /// The entry that matches `path`, with how it matched. An `.exact` match protects only the folder itself (its
    /// children are ordinary items, so it may be a root or be entered); every other match covers the subtree.
    /// A folder that is exactly an `allowBeneath` folder (Mail Downloads in Mail's container) matches `.exact`.
    func match(forPath path: String, diskMap: Bool,
               skipping: ProtectionReason? = nil) -> (reason: ProtectionReason, match: ProtectedMatch)? {
        let c = Self.fold(path)
        for entry in entries where (diskMap || !entry.path.diskMapOnly) && entry.path.reason != skipping {
            switch entry.path.match {
            case .exact:
                if c == entry.components { return (entry.path.reason, .exact) }
            case .subtree:
                if Self.isPrefix(entry.components, of: c) { return (entry.path.reason, .subtree) }
            case .childPrefix(let prefix):
                guard c.count > entry.components.count, Self.isPrefix(entry.components, of: c),
                      c[entry.components.count].hasPrefix(prefix.lowercased()) else { continue }
                let beneath = Array(c.dropFirst(entry.components.count + 1))
                var allowed = false
                for allow in entry.path.allowBeneath {
                    let a = Self.fold(allow)
                    if beneath == a { return (entry.path.reason, .exact) }
                    if Self.isPrefix(a, of: beneath) {
                        allowed = true
                        break
                    }
                }
                if !allowed { return (entry.path.reason, entry.path.match) }
            case .componentSuffix:
                if c.contains(where: { $0.hasSuffix(entry.folded) }) { return (entry.path.reason, .componentSuffix) }
            }
        }
        return nil
    }

    /// False inside a protected subtree (scanners must not enter it); an exact-protected folder may be entered.
    func mayDescend(intoPath path: String) -> Bool {
        guard let m = match(forPath: path, diskMap: false) else { return true }
        return m.match == .exact
    }

    /// A deny-listed path strictly beneath `path`.
    func protectedDescendant(ofPath path: String, diskMap: Bool) -> String? {
        let c = Self.fold(path)
        for entry in entries where diskMap || !entry.path.diskMapOnly {
            switch entry.path.match {
            case .exact, .subtree:
                if entry.components.count > c.count, Self.isPrefix(c, of: entry.components) { return entry.path.path }
            case .childPrefix:
                if entry.components.count >= c.count, Self.isPrefix(c, of: entry.components) { return entry.path.path }
            case .componentSuffix:
                continue
            }
        }
        return nil
    }
}

extension SampleItem {
    /// What lstat would report for this item on the volume `fsid`.
    func fingerprint(fsid: UInt64) -> Fingerprint {
        let type: UInt16 = switch kind {
        case .file: UInt16(S_IFREG)
        case .directory, .package: UInt16(S_IFDIR)
        case .symlink: UInt16(S_IFLNK)
        }
        var flags = flags
        if cloud == .dataless { flags |= UInt32(SF_DATALESS) }
        return Fingerprint(fsid: fsid, inode: inode, fileType: type, allocatedBytes: kind == .file ? bytes : 0,
                           mtimeNanoseconds: Int64((modified.timeIntervalSince1970 * 1e9).rounded()),
                           linkCount: kind == .file ? 1 : 2, ownerUID: ownerUID, flags: flags,
                           birthtimeNanoseconds: Int64((created.timeIntervalSince1970 * 1e9).rounded()))
    }
}
