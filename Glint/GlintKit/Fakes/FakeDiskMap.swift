// GlintFakes · disk map: scanning the fake tree into a real FileTree arena, browsing it, sizing, reclaim estimates.
//
// Public API:
//   FakeDiskScanner(world:timing:)   DiskScanning. `scan` emits ten `progress` events then `finished(FileTree)`
//                                    (buffering `.bufferingNewest(8)` like the live scanner), or `failed(...)`.
//                                    `makeSession` returns a FakeMapSession.
//   FakeMapSession                   MapBrowsing actor over one FileTree, the live MapSession's rules with world
//                                    lookups in place of lstat.
//   FakeItemSizer(world:)            ItemSizing over the tree.
//   FakeReclaimEstimator(world:)     ReclaimEstimating: 1/12 of the selection counts as shared with clones.
//
// The arena follows the live builder: children appended after their parent, files beyond topFilesPerDirectory
// (plus a folder's unmodelled content) folded into one "other files" aggregate, packages collapsed, mount points
// and dataless folders not entered, consent-gated folders skipped without Full Disk Access, deny-listed and ignored
// items scanned but marked `.protected` with `.containsProtected` on every ancestor. A whole-volume scan also gets
// the documented synthetic buckets, so the start-up disk's root equals `usage.used + usage.purgeable`.
import Foundation
import GlintCore

public struct FakeDiskScanner: DiskScanning {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    static func rootPath(_ root: ScanRoot) -> String {
        switch root {
        case .startupDisk: "/"
        case .volume(let url), .folder(let url): FakePath.normalized(url)
        }
    }

    public func scan(_ request: ScanRequest) -> AsyncStream<DiskScanEvent> {
        let scanner = self
        let world = world
        return FakeStream.make(world: world, timing: timing, buffering: .bufferingNewest(8)) { out in
            let rootPath = Self.rootPath(request.root)
            guard world.isReachable(rootPath) else {
                try await out.emit(.progress(ScanProgress(files: 0, directories: 0, allocatedBytes: 0, unreadable: 0,
                                                          elapsed: .milliseconds(100))))
                try await out.emit(.failed(.volumeDisappeared))
                return
            }
            guard world.item(at: rootPath)?.isContainer == true else {
                try await out.emit(.failed(.rootUnreadable(posixCode: ENOENT)))
                return
            }
            let tree = scanner.tree(for: request)
            var files = 0, directories = 0
            for node in tree.nodes {
                if node.kind.contains(.directory) && !node.kind.contains(.package) { directories += 1 } else {
                    files += Int(node.itemCount)
                }
            }
            let bytes = tree.nodes[Int(tree.root)].allocatedBytes
            let steps = 10
            for step in 1...steps {
                let f = Double(step) / Double(steps + 1)
                try await out.emit(.progress(ScanProgress(files: Int(Double(files) * f),
                                                          directories: Int(Double(directories) * f),
                                                          allocatedBytes: ByteCount(Double(bytes) * f),
                                                          unreadable: tree.issues.needsFullDiskAccess,
                                                          elapsed: .milliseconds(400 * step))), pause: 2)
                if step == 3, world.has(.diskScanFails) {
                    try await out.emit(.failed(.rootUnreadable(posixCode: EACCES)))
                    return
                }
            }
            world.advance(by: .seconds(8))
            try await out.emit(.finished(tree))
        }
    }

    public func makeSession(_ tree: FileTree, scanRoot: AllowedRoot, ignore: IgnoreMatcher) -> any MapBrowsing {
        FakeMapSession(tree: tree, root: scanRoot, ignore: ignore, world: world)
    }

    /// The tree the stream ends with, built at once from the world as it is now. Does not move the clock.
    func tree(for request: ScanRequest) -> FileTree {
        var builder = TreeBuilder(world: world, request: request)
        return builder.build(rootPath: Self.rootPath(request.root))
    }

    private struct TreeBuilder {
        let world: FakeWorld
        let request: ScanRequest
        let fs: FakeFileSystem
        let deny: FakeDenyList
        let gated: Bool
        let gates: [String]
        var nodes = ContiguousArray<FileTree.Node>()
        var names = ContiguousArray<UInt8>()
        var fileIDs = ContiguousArray<UInt64>()
        var synthetic: [FileTree.NodeID: FileTree.Synthetic] = [:]
        var cloudRoots = Set<FileTree.NodeID>()
        var issues = ScanIssues()
        var gatedBytes: ByteCount = 0

        init(world: FakeWorld, request: ScanRequest) {
            self.world = world
            self.request = request
            fs = world.fileSystem
            let safety = FakeSafetyPolicy(world: world)
            deny = FakeDenyList(paths: safety.hardDeny + request.deny)
            gated = request.fullDiskAccess != .granted || world.has(.fullDiskAccessDenied)
            gates = request.boundary.consentGatedPrefixes.map(world.sample.path)
        }

        mutating func append(name: String, parent: FileTree.NodeID, kind: NodeKind, fileID: UInt64, bytes: Int64 = 0,
                             extra: NodeExtra = [], itemCount: Int = 0) -> FileTree.NodeID {
            let id = FileTree.NodeID(nodes.count)
            let utf8 = Array(name.utf8)
            let offset = UInt32(names.count)
            names.append(contentsOf: utf8)
            nodes.append(FileTree.Node(allocatedBytes: bytes, parent: parent, firstChild: FileTree.none,
                                       nextSibling: FileTree.none, nameOffset: offset,
                                       nameLength: UInt16(clamping: utf8.count), kind: kind, extra: extra,
                                       itemCount: UInt32(clamping: itemCount)))
            fileIDs.append(fileID)
            if parent != FileTree.none {
                nodes[Int(id)].nextSibling = nodes[Int(parent)].firstChild
                nodes[Int(parent)].firstChild = id
            }
            return id
        }

        mutating func build(rootPath: String) -> FileTree {
            let volume = world.volume(containing: rootPath)
            let rootItem = fs.item(rootPath)
            let rootID = append(name: rootPath == "/" ? "/" : FakePath.name(rootPath), parent: FileTree.none,
                                kind: .directory, fileID: rootItem?.inode ?? 2)
            walk(rootPath, nodeID: rootID, volume: volume.mount, synced: world.cloudState(of: rootPath) == .synced)
            if rootPath == volume.mount {
                if volume.otherVolumes > 0 {
                    let id = append(name: "", parent: rootID, kind: [], fileID: 0, bytes: volume.otherVolumes,
                                    extra: .synthetic)
                    synthetic[id] = .otherVolumes
                }
                if volume.unscanned + gatedBytes > 0 {
                    let id = append(name: "", parent: rootID, kind: [], fileID: 0, bytes: volume.unscanned + gatedBytes,
                                    extra: .synthetic)
                    synthetic[id] = .unscanned
                }
            }
            // Reverse pass: sizes, item counts and containsProtected up the tree.
            for i in stride(from: nodes.count - 1, through: 1, by: -1) {
                let p = nodes[i].parent
                guard p != FileTree.none else { continue }
                nodes[Int(p)].allocatedBytes += nodes[i].allocatedBytes
                nodes[Int(p)].itemCount &+= nodes[i].itemCount
                if nodes[i].kind.contains(.protected) || nodes[i].extra.contains(.containsProtected) {
                    nodes[Int(p)].extra.insert(.containsProtected)
                }
            }
            return FileTree(root: rootID, rootPath: rootPath, nodes: nodes, names: names, fileIDs: fileIDs,
                            cloudSyncedRoots: cloudRoots, synthetic: synthetic, issues: issues, hardLinkDuplicates: 0,
                            scannedAt: world.now)
        }

        mutating func walk(_ path: String, nodeID: FileTree.NodeID, volume: String, synced: Bool) {
            var fileRows: [SampleItem] = []
            for child in fs.children(path) {
                var kind: NodeKind = []
                var extra: NodeExtra = []
                if deny.reason(forPath: child.path, diskMap: true) != nil || request.ignore.isIgnored(path: child.path) {
                    kind.insert(.protected)
                }
                guard child.isContainer else {
                    if child.kind == .symlink { kind.insert(.symlink) }
                    if child.cloud == .dataless { kind.insert(.dataless) }
                    if kind.contains(.protected) || kind.contains(.dataless) {
                        _ = append(name: child.name, parent: nodeID, kind: kind, fileID: child.inode,
                                   bytes: child.kind == .symlink ? 0 : child.bytes, itemCount: 1)
                    } else {
                        fileRows.append(child)
                    }
                    continue
                }
                kind.insert(.directory)
                if world.volume(containing: child.path).mount != volume {
                    kind.insert(.mountPoint)
                    _ = append(name: child.name, parent: nodeID, kind: kind, fileID: child.inode)
                    continue
                }
                if child.cloud == .dataless {
                    kind.insert(.dataless)
                    _ = append(name: child.name, parent: nodeID, kind: kind, fileID: child.inode)
                    issues.record(.notDownloaded, path: child.path)
                    continue
                }
                if child.kind == .package && request.collapsePackages {
                    kind.insert(.package)
                    let totals = fs.totals(child.path) ?? FakeFileSystem.Totals()
                    _ = append(name: child.name, parent: nodeID, kind: kind, fileID: child.inode, bytes: totals.bytes,
                               itemCount: totals.files)
                    continue
                }
                if gated, gates.contains(where: { FakePath.isWithin(child.path, $0) }) {
                    extra.insert(.needsFullDiskAccess)
                    _ = append(name: child.name, parent: nodeID, kind: kind, fileID: child.inode, extra: extra)
                    gatedBytes += fs.totals(child.path)?.bytes ?? 0
                    issues.record(.needsFullDiskAccess, path: child.path)
                    continue
                }
                let childID = append(name: child.name, parent: nodeID, kind: kind, fileID: child.inode, extra: extra)
                let childSynced = synced || child.cloud == .synced
                if childSynced && !synced { cloudRoots.insert(childID) }
                walk(child.path, nodeID: childID, volume: volume, synced: childSynced)
            }
            // Top files stay as nodes; the rest and the folder's own unmodelled content fold into one aggregate.
            fileRows.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
            for file in fileRows.prefix(request.topFilesPerDirectory) {
                _ = append(name: file.name, parent: nodeID, kind: file.kind == .symlink ? .symlink : [],
                           fileID: file.inode, bytes: file.kind == .symlink ? 0 : file.bytes, itemCount: 1)
            }
            let rest = fileRows.dropFirst(request.topFilesPerDirectory)
            let own = fs.item(path)
            let otherBytes = rest.reduce(0) { $0 + $1.bytes } + (own?.bytes ?? 0)
            let otherCount = rest.count + (own?.files ?? 0)
            if otherBytes > 0 || otherCount > 0 {
                let id = append(name: "", parent: nodeID, kind: .aggregate, fileID: 0, bytes: otherBytes,
                                extra: .synthetic, itemCount: otherCount)
                synthetic[id] = .otherFiles
            }
        }
    }
}

/// One finished tree's browsing session (an actor, like the live MapSession).
public actor FakeMapSession: MapBrowsing {
    private var tree: FileTree
    private let root: AllowedRoot
    private let ignore: IgnoreMatcher
    private let world: FakeWorld
    private let safety: FakeSafetyPolicy

    public init(tree: FileTree, root: AllowedRoot, ignore: IgnoreMatcher, world: FakeWorld) {
        self.tree = tree
        self.root = root
        self.ignore = ignore
        self.world = world
        safety = FakeSafetyPolicy(world: world)
    }

    public var fileTree: FileTree { tree }

    private func isNode(_ id: FileTree.NodeID) -> Bool { Int(id) < tree.nodes.count }

    private func cloud(_ id: FileTree.NodeID) -> CloudState {
        if tree.nodes[Int(id)].kind.contains(.dataless) { return .dataless }
        var c = id
        while c != FileTree.none {
            if tree.cloudSyncedRoots.contains(c) { return .synced }
            c = tree.nodes[Int(c)].parent
        }
        return .local
    }

    private func mapNode(_ id: FileTree.NodeID, protection: ProtectionReason? = nil) -> MapNode {
        let n = tree.nodes[Int(id)]
        let synthetic = tree.synthetic[id]
        let name = synthetic == nil ? tree.name(id) : ""   // Features labels synthetic rows by `synthetic`
        return MapNode(id: id, name: name, bytes: n.allocatedBytes, itemCount: Int(n.itemCount), kind: n.kind,
                       extra: n.extra, synthetic: synthetic, protection: protection, cloud: cloud(id))
    }

    public func rootNode() async -> MapNode { mapNode(tree.root) }

    public func node(_ id: FileTree.NodeID) async -> MapNode? { isNode(id) ? mapNode(id) : nil }

    public func children(of id: FileTree.NodeID, limit: Int) async -> [MapNode] {
        guard isNode(id) else { return [] }
        let ids = tree.children(id).sorted {
            let a = tree.nodes[Int($0)], b = tree.nodes[Int($1)]
            let aggA = a.kind.contains(.aggregate), aggB = b.kind.contains(.aggregate)
            if aggA != aggB { return !aggA }
            if a.allocatedBytes != b.allocatedBytes { return a.allocatedBytes > b.allocatedBytes }
            return tree.name($0).localizedStandardCompare(tree.name($1)) == .orderedAscending
        }
        var rows = ids.prefix(limit).map { mapNode($0, protection: protection($0)) }
        let rest = ids.dropFirst(limit)
        if !rest.isEmpty {
            let bytes = rest.reduce(Int64(0)) { $0 + tree.nodes[Int($1)].allocatedBytes }
            let count = rest.reduce(0) { $0 + max(Int(tree.nodes[Int($1)].itemCount), 1) }
            rows.append(MapNode(id: FileTree.none, name: "", bytes: bytes, itemCount: count,
                                kind: .aggregate, extra: .synthetic, synthetic: .otherFiles, cloud: .local))
        }
        return rows
    }

    /// The live lstat classification, with the world as the file system.
    private func protection(_ id: FileTree.NodeID) -> ProtectionReason? {
        let n = tree.nodes[Int(id)]
        if n.kind.contains(.aggregate) || tree.synthetic[id] != nil { return .synthetic }
        if n.kind.contains(.mountPoint) { return .mountPoint }
        if n.kind.contains(.unreadable) { return .unreadable }
        if n.extra.contains(.insidePackage) { return .insidePackage }
        if n.extra.contains(.removed) { return nil }
        let path = tree.path(id)
        guard let item = world.item(at: path) else { return .unreadable }
        if let reason = safety.protection(ofPath: path, fingerprint: item.fingerprint(fsid: root.volume.fsid),
                                          root: root) {
            return reason
        }
        if ignore.isIgnored(path: path) { return .ignoredByUser }
        if n.extra.contains(.containsProtected) { return .containsProtected }
        if ignore.ignoredDescendant(of: path) != nil { return .containsProtected }
        return nil
    }

    public func ancestors(of id: FileTree.NodeID) async -> [MapNode] {
        guard isNode(id) else { return [] }
        var chain: [FileTree.NodeID] = []
        var c = id
        while c != FileTree.none {
            chain.append(c)
            c = tree.nodes[Int(c)].parent
        }
        return chain.reversed().map { mapNode($0) }
    }

    public func url(of id: FileTree.NodeID) async -> URL? {
        guard isNode(id), tree.synthetic[id] == nil else { return nil }
        return URL(filePath: tree.path(id))
    }

    public func info(of id: FileTree.NodeID) async -> ItemInfo? {
        guard isNode(id), tree.synthetic[id] == nil else { return nil }
        let path = tree.path(id)
        let n = tree.nodes[Int(id)]
        guard let item = world.item(at: path) else { return nil }
        return ItemInfo(path: path, kindDescription: Self.kindDescription(item), allocatedBytes: n.allocatedBytes,
                        itemCount: Int(n.itemCount), created: item.created, modified: item.modified, cloud: cloud(id),
                        protection: protection(id))
    }

    /// A short type description without asking Launch Services (no lookup leaves the process).
    static func kindDescription(_ item: SampleItem) -> String {
        if item.kind == .directory { return "Folder" }
        if item.kind == .symlink { return "Alias" }
        switch (item.name as NSString).pathExtension.lowercased() {
        case "app": return "Application"
        case "mov": return "QuickTime movie"
        case "mp4", "m4v": return "MPEG-4 movie"
        case "png": return "PNG image"
        case "heic": return "HEIF image"
        case "pdf": return "PDF document"
        case "zip": return "ZIP archive"
        case "dmg": return "Disk Image"
        case "iso": return "ISO Disk Image"
        case "pkg": return "Installer package"
        case "txt": return "Plain Text"
        case "docx": return "Microsoft Word document"
        case "key": return "Keynote Presentation"
        case "pages": return "Pages Document"
        case "json", "jsonl": return "JSON"
        case "plist": return "Property List"
        default: return item.kind == .package ? "Package" : "Document"
        }
    }

    public func expandPackage(_ id: FileTree.NodeID) async throws(GlintError) -> [MapNode] {
        guard isNode(id), tree.nodes[Int(id)].kind.contains(.package) else { throw GlintError.notFound(path: "") }
        let existing = tree.children(id)
        if !existing.isEmpty { return existing.map { mapNode($0, protection: .insidePackage) } }
        let path = tree.path(id)
        guard let package = world.item(at: path) else { throw GlintError.notFound(path: path) }
        var rows: [(name: String, bytes: ByteCount, count: Int, kind: NodeKind, inode: UInt64, other: Bool)] = []
        let children = world.children(of: path)
        if children.isEmpty {
            rows.append(("Contents", package.bytes, package.files, .directory, 0, false))
        } else {
            for child in children {
                let totals = world.size(of: child.path) ?? (0, 0)
                rows.append((child.name, totals.bytes, child.isContainer ? totals.files : 1,
                             child.isContainer ? .directory : [], child.inode, false))
            }
            if package.bytes > 0 { rows.append(("", package.bytes, package.files, .aggregate, 0, true)) }
        }
        var ids: [FileTree.NodeID] = []
        for row in rows {
            let newID = FileTree.NodeID(tree.nodes.count)
            let utf8 = Array(row.name.utf8)
            let offset = UInt32(tree.names.count)
            tree.names.append(contentsOf: utf8)
            tree.nodes.append(FileTree.Node(allocatedBytes: row.bytes, parent: id, firstChild: FileTree.none,
                                            nextSibling: tree.nodes[Int(id)].firstChild, nameOffset: offset,
                                            nameLength: UInt16(clamping: utf8.count), kind: row.kind,
                                            extra: row.other ? [.insidePackage, .synthetic] : .insidePackage,
                                            itemCount: UInt32(clamping: row.count)))
            tree.fileIDs.append(row.inode)
            tree.nodes[Int(id)].firstChild = newID
            if row.other { tree.synthetic[newID] = .otherFiles }
            ids.append(newID)
        }
        return ids.sorted { tree.nodes[Int($0)].allocatedBytes > tree.nodes[Int($1)].allocatedBytes }
            .map { mapNode($0, protection: .insidePackage) }
    }

    public func candidates(for ids: [FileTree.NodeID]) async -> (admitted: [Candidate], refused: [RefusedItem]) {
        var admitted: [Candidate] = []
        var refused: [RefusedItem] = []
        for id in ids {
            guard isNode(id), tree.synthetic[id] == nil else { continue }
            let path = tree.path(id)
            let n = tree.nodes[Int(id)]
            if n.kind.contains(.aggregate) || n.extra.contains(.insidePackage) {
                refused.append(RefusedItem(candidateID: path, path: path, refusal: .insidePackage))
                continue
            }
            guard let item = world.item(at: path) else {
                refused.append(RefusedItem(candidateID: path, path: path, refusal: .vanished))
                continue
            }
            if item.inode != tree.fileIDs[Int(id)] {
                refused.append(RefusedItem(candidateID: path, path: path, refusal: .changed("inode")))
                continue
            }
            if n.kind.contains(.protected) || n.extra.contains(.containsProtected) {
                refused.append(RefusedItem(candidateID: path, path: path, refusal: .containsProtected(path)))
                continue
            }
            switch safety.admit(URL(filePath: path), root: root, origin: .diskMap, disposal: .moveToTrash,
                                ignore: ignore) {
            case .success(var candidate):
                candidate.allocatedBytes = n.allocatedBytes
                admitted.append(candidate)
            case .failure(let refusal):
                refused.append(RefusedItem(candidateID: path, path: path, refusal: refusal))
            }
        }
        return (admitted, refused)
    }

    public func markRemoved(_ ids: [FileTree.NodeID]) async {
        for id in ids where isNode(id) && !tree.nodes[Int(id)].extra.contains(.removed) {
            let bytes = tree.nodes[Int(id)].allocatedBytes
            let count = tree.nodes[Int(id)].itemCount
            tree.nodes[Int(id)].extra.insert(.removed)
            tree.nodes[Int(id)].allocatedBytes = 0
            tree.nodes[Int(id)].itemCount = 0
            var p = tree.nodes[Int(id)].parent
            while p != FileTree.none {
                tree.nodes[Int(p)].allocatedBytes -= bytes
                tree.nodes[Int(p)].itemCount &-= count
                p = tree.nodes[Int(p)].parent
            }
        }
    }
}

/// Totals per direct child (or per URL) from the tree.
public struct FakeItemSizer: ItemSizing {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func sizeChildren(of root: URL, excluding ignore: IgnoreMatcher) async -> [ItemSize] {
        world.children(of: FakePath.normalized(root)).filter { !ignore.isIgnored(path: $0.path) }.map(size)
    }

    public func size(of urls: [URL]) async -> [ItemSize] {
        urls.map { url in
            guard let item = world.item(at: FakePath.normalized(url)) else {
                return ItemSize(url: url, allocated: 0, fileCount: 0, unreadable: 1, isBusyHint: false)
            }
            return size(item)
        }
    }

    private func size(_ item: SampleItem) -> ItemSize {
        let totals = world.totals(item.path) ?? FakeFileSystem.Totals()
        return ItemSize(url: URL(filePath: item.path, directoryHint: item.isContainer ? .isDirectory : .notDirectory),
                        allocated: totals.bytes, fileCount: totals.files, unreadable: 0,
                        newestModification: totals.newest, isBusyHint: false)
    }
}

/// Clone-aware estimate: 1/12 of the selection is shared with clones outside it, so the "at least" line differs
/// from the total.
public struct FakeReclaimEstimator: ReclaimEstimating {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func estimateReclaim(for urls: [URL]) async -> ReclaimEstimate {
        let allocated = await FakeItemSizer(world: world).size(of: urls).reduce(0) { $0 + $1.allocated }
        let shared = allocated / 12
        return ReclaimEstimate(allocated: allocated, lowerBound: allocated - shared, sharedWithOutside: shared)
    }
}
