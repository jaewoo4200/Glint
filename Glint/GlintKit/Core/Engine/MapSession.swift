// GlintCore engine · MapSession: browsing one finished FileTree, one level at a time, and turning selected rows
// into safety-checked candidates against the scan root.
import Darwin
import Foundation
import UniformTypeIdentifiers

public actor MapSession: MapBrowsing {
    private var tree: FileTree
    private let root: AllowedRoot
    private let policy: SafetyPolicy
    private let ignore: IgnoreMatcher

    public init(tree: FileTree, root: AllowedRoot, policy: SafetyPolicy, ignore: IgnoreMatcher) {
        self.tree = tree
        self.root = root
        self.policy = policy
        self.ignore = ignore
    }

    public var fileTree: FileTree { tree }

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
        // Synthetic buckets carry no name: Features labels them by `synthetic` (UI copy stays out of Core).
        let name: String = synthetic == nil ? tree.name(id) : ""
        return MapNode(id: id, name: name, bytes: n.allocatedBytes, itemCount: Int(n.itemCount), kind: n.kind,
                       extra: n.extra, synthetic: synthetic, protection: protection, cloud: cloud(id))
    }

    public func rootNode() async -> MapNode { mapNode(tree.root) }

    public func node(_ id: FileTree.NodeID) async -> MapNode? {
        guard Int(id) < tree.nodes.count else { return nil }
        return mapNode(id)
    }

    public func children(of id: FileTree.NodeID, limit: Int) async -> [MapNode] {
        guard Int(id) < tree.nodes.count else { return [] }
        // Largest first, aggregates ("other files") last, ties by name so the order is stable across scans.
        let ids = tree.children(id).sorted {
            let na = tree.nodes[Int($0)], nb = tree.nodes[Int($1)]
            let aggA = na.kind.contains(.aggregate), aggB = nb.kind.contains(.aggregate)
            if aggA != aggB { return !aggA }
            if na.allocatedBytes != nb.allocatedBytes { return na.allocatedBytes > nb.allocatedBytes }
            return tree.name($0).localizedStandardCompare(tree.name($1)) == .orderedAscending
        }
        var rows = ids.prefix(limit).map { mapNode($0, protection: protectionByLstat($0)) }
        let rest = ids.dropFirst(limit)
        if !rest.isEmpty {
            let bytes = rest.reduce(Int64(0)) { $0 + tree.nodes[Int($1)].allocatedBytes }
            let count = rest.reduce(0) { $0 + max(Int(tree.nodes[Int($1)].itemCount), 1) }
            rows.append(MapNode(id: FileTree.none, name: "", bytes: bytes, itemCount: count,
                                kind: .aggregate, extra: .synthetic, synthetic: .otherFiles, cloud: .local))
        }
        return rows
    }

    /// lstat the row (never follows the link) and classify it against the root's volume.
    private func protectionByLstat(_ id: FileTree.NodeID) -> ProtectionReason? {
        let n = tree.nodes[Int(id)]
        if n.kind.contains(.aggregate) { return .synthetic }
        if n.kind.contains(.mountPoint) { return .mountPoint }
        if n.kind.contains(.unreadable) { return .unreadable }
        if n.extra.contains(.insidePackage) { return .insidePackage }
        if n.extra.contains(.removed) { return nil }
        let path = tree.path(id)
        var st = stat()
        guard lstat(path, &st) == 0 else { return .unreadable }
        let fp = Fingerprint(stat: st, fsid: root.volume.fsid)
        if let reason = policy.protection(ofPath: path, fingerprint: fp, root: root) { return reason }
        if ignore.isIgnored(path: path) { return .ignoredByUser }
        if n.extra.contains(.containsProtected) { return .containsProtected }
        if ignore.ignoredDescendant(of: path) != nil { return .containsProtected }
        return nil
    }

    public func ancestors(of id: FileTree.NodeID) async -> [MapNode] {
        guard Int(id) < tree.nodes.count else { return [] }
        var chain: [FileTree.NodeID] = []
        var c = id
        while c != FileTree.none { chain.append(c); c = tree.nodes[Int(c)].parent }
        return chain.reversed().map { mapNode($0) }
    }

    public func url(of id: FileTree.NodeID) async -> URL? {
        guard Int(id) < tree.nodes.count, tree.synthetic[id] == nil else { return nil }
        return URL(filePath: tree.path(id))
    }

    public func info(of id: FileTree.NodeID) async -> ItemInfo? {
        guard Int(id) < tree.nodes.count, tree.synthetic[id] == nil else { return nil }
        let path = tree.path(id)
        let n = tree.nodes[Int(id)]
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let url = URL(filePath: path)
        let type = n.kind.contains(.directory) && !n.kind.contains(.package) ? UTType.folder
            : (UTType(filenameExtension: url.pathExtension) ?? .data)
        return ItemInfo(path: path, kindDescription: type.localizedDescription ?? type.identifier,
                        allocatedBytes: n.allocatedBytes, itemCount: Int(n.itemCount),
                        created: Date(timeIntervalSince1970: Double(st.st_birthtimespec.tv_sec)),
                        modified: Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec)),
                        cloud: cloud(id), protection: protectionByLstat(id))
    }

    public func expandPackage(_ id: FileTree.NodeID) async throws(GlintError) -> [MapNode] {
        guard Int(id) < tree.nodes.count, tree.nodes[Int(id)].kind.contains(.package) else {
            throw GlintError.notFound(path: "")
        }
        let existing = tree.children(id)
        if !existing.isEmpty { return existing.map { mapNode($0, protection: .insidePackage) } }
        let path = tree.path(id)
        guard case .opened(let dir, _) = Posix.openComponents(path) else { throw GlintError.notFound(path: path) }
        guard case .success(let entries) = DirectoryLister.list(dir) else {
            throw GlintError.permissionDenied(path: path, posixCode: errno)
        }
        var ids: [FileTree.NodeID] = []
        for entry in entries {
            var kind: NodeKind = []
            var bytes = entry.allocatedBytes
            var count: UInt32 = 1
            if entry.kind == .directory {
                kind.insert(.directory)
                if case .success(let child) = dir.openChild(entry.name, beneath: true),
                   case .success(let size) = TreeSizer.size(contentsOf: child) {
                    bytes = size.allocatedBytes
                    count = UInt32(clamping: size.fileCount)
                }
            } else if entry.kind == .symlink {
                kind.insert(.symlink)
            }
            let newID = FileTree.NodeID(tree.nodes.count)
            let utf8 = Array(entry.name.utf8)
            let offset = UInt32(tree.names.count)
            tree.names.append(contentsOf: utf8)
            tree.nodes.append(FileTree.Node(allocatedBytes: bytes, parent: id, firstChild: FileTree.none,
                                            nextSibling: tree.nodes[Int(id)].firstChild, nameOffset: offset,
                                            nameLength: UInt16(clamping: utf8.count), kind: kind, extra: .insidePackage,
                                            itemCount: count))
            tree.fileIDs.append(entry.inode)
            tree.nodes[Int(id)].firstChild = newID
            ids.append(newID)
        }
        return ids.sorted { tree.nodes[Int($0)].allocatedBytes > tree.nodes[Int($1)].allocatedBytes }
            .map { mapNode($0, protection: .insidePackage) }
    }

    public func candidates(for ids: [FileTree.NodeID]) async -> (admitted: [Candidate], refused: [RefusedItem]) {
        var admitted: [Candidate] = []
        var refused: [RefusedItem] = []
        for id in ids {
            guard Int(id) < tree.nodes.count, tree.synthetic[id] == nil else { continue }
            let path = tree.path(id)
            let n = tree.nodes[Int(id)]
            if n.kind.contains(.aggregate) || n.extra.contains(.insidePackage) {
                refused.append(RefusedItem(candidateID: path, path: path, refusal: .insidePackage))
                continue
            }
            var st = stat()
            if lstat(path, &st) != 0 {
                refused.append(RefusedItem(candidateID: path, path: path, refusal: .vanished))
                continue
            }
            if st.st_ino != tree.fileIDs[Int(id)] {
                refused.append(RefusedItem(candidateID: path, path: path, refusal: .changed("inode")))
                continue
            }
            if n.kind.contains(.protected) || n.extra.contains(.containsProtected) {
                refused.append(RefusedItem(candidateID: path, path: path, refusal: .containsProtected(path)))
                continue
            }
            switch policy.admit(URL(filePath: path), root: root, origin: .diskMap, disposal: .moveToTrash, ignore: ignore) {
            case .success(var c):
                c.allocatedBytes = n.allocatedBytes
                admitted.append(c)
            case .failure(let r):
                refused.append(RefusedItem(candidateID: path, path: path, refusal: r))
            }
        }
        return (admitted, refused)
    }

    public func markRemoved(_ ids: [FileTree.NodeID]) async {
        for id in ids where Int(id) < tree.nodes.count {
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
