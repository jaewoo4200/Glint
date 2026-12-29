import CryptoKit
import Foundation

/// Aggregate only the completed scan. Never re-enumerate directories to explain growth.
/// Persist counters and opaque identifiers, not file names or root paths.
public struct SpaceGrowth: Sendable {
    public struct Snapshot: Codable, Sendable, Equatable {
        public let scope: String
        public let date: Date
        public let issues: Int
        public let bytes: ByteCount
        public let folders: [String: ByteCount]
        public let groups: [String: ByteCount]
    }
    public let snapshot: Snapshot
    public let names: [String: String]

    public struct Change: Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let bytes: ByteCount
    }

    public func comparable(to old: Snapshot) -> Bool {
        snapshot.scope == old.scope && snapshot.date >= old.date && old.bytes >= 0
            && old.folders.values.allSatisfy { $0 >= 0 } && old.groups.values.allSatisfy { $0 >= 0 }
    }

    public func changes(since old: Snapshot, groups: Bool) -> [Change] {
        guard comparable(to: old) else { return [] }
        let a = groups ? old.groups : old.folders, b = groups ? snapshot.groups : snapshot.folders
        var result = [Change]()
        for key in Set(a.keys).union(b.keys) {
            // The folder shortlist is bounded. Newly visible or missing rows are
            // only attributed to the remainder, never treated as created/deleted.
            if !groups && (a[key] == nil || b[key] == nil) { continue }
            let delta = (b[key] ?? 0) - (a[key] ?? 0)
            if delta != 0 { result.append(Change(id: key, name: groups ? key : names[key] ?? "", bytes: delta)) }
        }
        return result.sorted { $0.bytes == $1.bytes ? $0.id < $1.id : $0.bytes > $1.bytes }
    }

    private static func digest(_ value: String) -> String {
        Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
    }

    private static func category(_ name: String) -> String? {
        switch name.lowercased() {
        case "xcode", "deriveddata", "coresimulator": "Xcode"
        case "com.docker.docker", ".docker", "docker": "Docker"
        case "node_modules", ".npm", ".pnpm-store", "yarn": "Node.js"
        case "pip", "pypoetry", "__pycache__", ".venv", "site-packages": "Python"
        case "huggingface", ".ollama", ".lmstudio": "AI"
        case "downloads": "Downloads"
        case ".trash", ".trashes": "Trash"
        case "caches", ".cache": "Caches"
        default: nil
        }
    }

    @concurrent public static func analyze(_ tree: FileTree, volume: String, access: FullDiskAccessStatus) async -> Self? {
        guard !tree.nodes.isEmpty, Int(tree.root) < tree.nodes.count else { return nil }
        let root = Int(tree.root)
        let rootID = tree.fileIDs.indices.contains(root) ? tree.fileIDs[root] : 0
        let scope = digest("1|\(access.rawValue)|\(volume)|\(rootID)|\(tree.rootPath)")
        var top = [(String, ByteCount)]()
        var groups: [String: ByteCount] = [:]
        var total: ByteCount = 0
        // Walk sibling links, retaining only the current ancestry. Each byte goes
        // into one category, with more specific tools taking precedence over Caches.
        var stack: [(FileTree.NodeID, String, Bool)] = [(tree.nodes[root].firstChild, category((tree.rootPath as NSString).lastPathComponent) ?? "Other", true)]
        var visited = 0
        while let (first, inherited, direct) = stack.popLast() {
            var id = first
            while id != FileTree.none {
                visited += 1
                if visited > tree.nodes.count || (visited % 256 == 0 && Task.isCancelled) { return nil }
                let node = tree.nodes[Int(id)]
                defer { id = node.nextSibling }
                if let synthetic = tree.synthetic[id], synthetic != .otherFiles { continue }
                let bytes = max(0, node.allocatedBytes)
                let directory = node.kind.contains(.directory)
                let name = directory ? tree.name(id) : ""
                if direct {
                    total += bytes
                    if directory, !node.kind.contains(.unreadable), !name.isEmpty {
                        top.append((name, bytes))
                        if top.count > 128 { top.sort(by: rank); top.removeLast(top.count - 64) }
                    }
                }
                let group = directory && ["Other", "Caches", "Downloads"].contains(inherited)
                    ? category(name) ?? inherited : inherited
                if directory, node.firstChild != FileTree.none {
                    stack.append((node.firstChild, group, false))
                } else {
                    groups[group, default: 0] += bytes
                }
            }
        }
        guard !Task.isCancelled else { return nil }
        let missing = total - groups.values.reduce(0, +)
        if missing > 0 { groups["Other", default: 0] += missing }
        var names: [String: String] = [:], folders: [String: ByteCount] = [:]
        for (name, size) in top.sorted(by: rank).prefix(64) {
            let key = digest(scope + "|" + name)
            names[key] = name
            folders[key] = size
        }
        return Self(snapshot: Snapshot(scope: scope, date: tree.scannedAt, issues: tree.issues.total,
                                       bytes: total, folders: folders, groups: groups), names: names)
    }

    private static func rank(_ a: (String, ByteCount), _ b: (String, ByteCount)) -> Bool {
        a.1 == b.1 ? a.0 < b.0 : a.1 > b.1
    }
}
