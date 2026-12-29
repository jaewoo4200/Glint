// GlintCore model · DiskMap: scan requests, the FileTree arena, map nodes, browsing and sizing .
import Foundation

public struct BoundaryPolicy: Sendable, Hashable {
    // Symlinks are never followed (O_NOFOLLOW_ANY); not configurable.
    public var skipMountPoints = true             // DIR_MNTSTATUS_MNTPOINT | DIR_MNTSTATUS_TRIGGER
    /// Not descended without FDA (would raise "data from other apps" / Files & Folders prompts).
    public var consentGatedPrefixes: [String] = BoundaryPolicy.defaultConsentGatedPrefixes

    public static let defaultConsentGatedPrefixes: [String] = [
        "~/Library/Containers", "~/Library/Group Containers", "~/Library/Mail", "~/Library/Safari", "~/Library/Messages",
    ]

    public init(skipMountPoints: Bool = true,
                consentGatedPrefixes: [String] = BoundaryPolicy.defaultConsentGatedPrefixes) {
        self.skipMountPoints = skipMountPoints
        self.consentGatedPrefixes = consentGatedPrefixes
    }
}

public struct ScanRequest: Sendable, Hashable {
    public var root: ScanRoot
    public var width = 4                          // directories in flight; 1-2 on network/removable volumes
    public var topFilesPerDirectory = 32          // the rest folds into one aggregate node
    public var collapsePackages = true            // .app/.framework/.bundle... -> one sized node, re-listed on demand
    public var progressInterval: Duration = .milliseconds(100)
    public var maxEntriesPerDirectory: Int? = nil // SMB loop guard
    public var boundary = BoundaryPolicy()
    public var fullDiskAccess: FullDiskAccessStatus = .unknown
    /// Ignored and hard-denied paths are still scanned (sizes stay truthful) but marked NodeKind.protected;
    /// the reverse pass sets NodeExtra.containsProtected on every ancestor.
    public var ignore: IgnoreMatcher
    /// Extra protected paths for this scan only. The live scanner already applies the policy's deny list and
    /// ignores this field; fakes apply policy + deny. Usually empty.
    public var deny: [ProtectedPath]

    public init(root: ScanRoot, width: Int = 4, topFilesPerDirectory: Int = 32, collapsePackages: Bool = true,
                progressInterval: Duration = .milliseconds(100), maxEntriesPerDirectory: Int? = nil,
                boundary: BoundaryPolicy = BoundaryPolicy(), fullDiskAccess: FullDiskAccessStatus = .unknown,
                ignore: IgnoreMatcher, deny: [ProtectedPath]) {
        self.root = root
        self.width = width
        self.topFilesPerDirectory = topFilesPerDirectory
        self.collapsePackages = collapsePackages
        self.progressInterval = progressInterval
        self.maxEntriesPerDirectory = maxEntriesPerDirectory
        self.boundary = boundary
        self.fullDiskAccess = fullDiskAccess
        self.ignore = ignore
        self.deny = deny
    }
}

public struct ScanProgress: Sendable, Hashable {
    public var files: Int
    public var directories: Int
    public var allocatedBytes: ByteCount
    public var unreadable: Int
    public var elapsed: Duration

    public init(files: Int, directories: Int, allocatedBytes: ByteCount, unreadable: Int, elapsed: Duration) {
        self.files = files
        self.directories = directories
        self.allocatedBytes = allocatedBytes
        self.unreadable = unreadable
        self.elapsed = elapsed
    }
}

public enum ScanFailure: Error, Sendable, Hashable {
    case volumeDisappeared          // fstat st_dev mismatch, ENOENT burst, or didUnmount
    case rootUnreadable(posixCode: Int32)
    case cancelled
}

public struct NodeKind: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let directory  = NodeKind(rawValue: 1 << 0)
    public static let package    = NodeKind(rawValue: 1 << 1)
    public static let symlink    = NodeKind(rawValue: 1 << 2)
    public static let aggregate  = NodeKind(rawValue: 1 << 3)   // "other files" bucket of a directory
    public static let mountPoint = NodeKind(rawValue: 1 << 4)
    public static let unreadable = NodeKind(rawValue: 1 << 5)
    public static let dataless   = NodeKind(rawValue: 1 << 6)   // SF_DATALESS: shown as "in iCloud", never descended
    public static let protected  = NodeKind(rawValue: 1 << 7)
}

public struct NodeExtra: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8

    public init(rawValue: UInt8) {
        self.rawValue = rawValue
    }

    public static let synthetic           = NodeExtra(rawValue: 1 << 0)
    public static let hardLinked          = NodeExtra(rawValue: 1 << 1)   // linkCount > 1 (counted once per inode)
    public static let compressed          = NodeExtra(rawValue: 1 << 2)   // UF_COMPRESSED
    public static let needsFullDiskAccess = NodeExtra(rawValue: 1 << 3)
    public static let removed             = NodeExtra(rawValue: 1 << 4)
    public static let firmlink            = NodeExtra(rawValue: 1 << 5)
    public static let containsProtected   = NodeExtra(rawValue: 1 << 6)   // reverse pass: a protected node lies beneath
    public static let insidePackage       = NodeExtra(rawValue: 1 << 7)   // listed by expandPackage: view-only
}

/// Compact immutable arena (~65 B/node incl. names and fileIDs). Children are appended after their parent,
/// so one reverse pass sums directory sizes and propagates containsProtected. Paths are rebuilt from the
/// parent chain, never stored.
public struct FileTree: Sendable {
    public typealias NodeID = UInt32
    public static let none: NodeID = .max

    public struct Node: Sendable {             // 32 bytes
        public var allocatedBytes: Int64
        public var parent: NodeID
        public var firstChild: NodeID
        public var nextSibling: NodeID
        public var nameOffset: UInt32
        public var nameLength: UInt16
        public var kind: NodeKind
        public var extra: NodeExtra
        public var itemCount: UInt32

        public init(allocatedBytes: Int64, parent: NodeID, firstChild: NodeID, nextSibling: NodeID,
                    nameOffset: UInt32, nameLength: UInt16, kind: NodeKind, extra: NodeExtra, itemCount: UInt32) {
            self.allocatedBytes = allocatedBytes
            self.parent = parent
            self.firstChild = firstChild
            self.nextSibling = nextSibling
            self.nameOffset = nameOffset
            self.nameLength = nameLength
            self.kind = kind
            self.extra = extra
            self.itemCount = itemCount
        }
    }

    public enum Synthetic: UInt8, Codable, Sendable, Hashable {
        case otherFiles       // per-directory aggregate beyond topFilesPerDirectory
        case otherVolumes     // containerUsed("/") - SPACEUSED(System) - SPACEUSED(Data): VM, Preboot,
                              // Recovery (not mounted), Update and any other volume in the container
        case unscanned        // SPACEUSED(System)+SPACEUSED(Data) - scanned bytes (unreadable, hidden, snapshots)
    }

    public var root: NodeID
    public var rootPath: String
    public var nodes: ContiguousArray<Node>
    public var names: ContiguousArray<UInt8>   // UTF-8 exactly as returned (NFD preserved)
    /// ATTR_CMN_FILEID per NodeID (side array keeps Node at 32 B). candidates(for:) refuses .changed("inode")
    /// when the lstat inode at click time differs.
    public var fileIDs: ContiguousArray<UInt64>
    /// Top-level folders under ~ whose isUbiquitousItemKey was true (Desktop, Documents with iCloud on).
    public var cloudSyncedRoots: Set<NodeID>
    public var synthetic: [NodeID: Synthetic]
    public var issues: ScanIssues
    public var hardLinkDuplicates: Int
    public var scannedAt: Date

    public init(root: NodeID, rootPath: String, nodes: ContiguousArray<Node>, names: ContiguousArray<UInt8>,
                fileIDs: ContiguousArray<UInt64>, cloudSyncedRoots: Set<NodeID>, synthetic: [NodeID: Synthetic],
                issues: ScanIssues, hardLinkDuplicates: Int, scannedAt: Date) {
        self.root = root
        self.rootPath = rootPath
        self.nodes = nodes
        self.names = names
        self.fileIDs = fileIDs
        self.cloudSyncedRoots = cloudSyncedRoots
        self.synthetic = synthetic
        self.issues = issues
        self.hardLinkDuplicates = hardLinkDuplicates
        self.scannedAt = scannedAt
    }

    public func name(_ id: NodeID) -> String {
        let n = nodes[Int(id)]
        let start = Int(n.nameOffset)
        return String(decoding: names[start ..< start + Int(n.nameLength)], as: UTF8.self)
    }

    public func children(_ id: NodeID) -> [NodeID] {
        var out: [NodeID] = []
        var c = nodes[Int(id)].firstChild
        while c != FileTree.none { out.append(c); c = nodes[Int(c)].nextSibling }
        return out
    }

    public func path(_ id: NodeID) -> String {
        var parts: [String] = []
        var c = id
        while c != root && c != FileTree.none { parts.append(name(c)); c = nodes[Int(c)].parent }
        return parts.reversed().reduce(rootPath) { ($0 as NSString).appendingPathComponent($1) }
    }
}

/// bufferingNewest(8) is safe here only because every non-terminal event is progress and the result is last.
public enum DiskScanEvent: Sendable {
    case progress(ScanProgress)        // ~10 Hz
    case finished(FileTree)
    case failed(ScanFailure)
}

/// What the UI sees: one level at a time, never the whole tree.
public struct MapNode: Sendable, Identifiable, Hashable {
    public var id: FileTree.NodeID
    public var name: String
    public var bytes: ByteCount
    public var itemCount: Int
    public var kind: NodeKind
    public var extra: NodeExtra
    public var synthetic: FileTree.Synthetic?
    public var protection: ProtectionReason?  // from SafetyChecking.protection with an lstat Fingerprint of this row
    public var cloud: CloudState

    public init(id: FileTree.NodeID, name: String, bytes: ByteCount, itemCount: Int, kind: NodeKind, extra: NodeExtra,
                synthetic: FileTree.Synthetic? = nil, protection: ProtectionReason? = nil, cloud: CloudState) {
        self.id = id
        self.name = name
        self.bytes = bytes
        self.itemCount = itemCount
        self.kind = kind
        self.extra = extra
        self.synthetic = synthetic
        self.protection = protection
        self.cloud = cloud
    }

    public var isSelectable: Bool {
        protection == nil && synthetic == nil && cloud == .local      // synced and dataless are view-only
            && !kind.contains(.aggregate) && !kind.contains(.dataless) && !kind.contains(.protected)
            && !extra.contains(.containsProtected) && !extra.contains(.insidePackage)
    }
    /// Same as isSelectable while Q11 is view-only; kept separate for a later synced opt-in.
    public var isInSelectAll: Bool { isSelectable && cloud == .local }
}

/// S15 Info quick action: an in-app popover (no Finder Get Info Apple Event).
public struct ItemInfo: Sendable, Hashable {
    public var path: String
    public var kindDescription: String        // localizedTypeDescription
    public var allocatedBytes: ByteCount
    public var itemCount: Int
    public var created: Date?
    public var modified: Date?
    public var cloud: CloudState
    public var protection: ProtectionReason?

    public init(path: String, kindDescription: String, allocatedBytes: ByteCount, itemCount: Int,
                created: Date? = nil, modified: Date? = nil, cloud: CloudState, protection: ProtectionReason? = nil) {
        self.path = path
        self.kindDescription = kindDescription
        self.allocatedBytes = allocatedBytes
        self.itemCount = itemCount
        self.created = created
        self.modified = modified
        self.cloud = cloud
        self.protection = protection
    }
}

public protocol DiskScanning: Sendable {
    /// getattrlistbulk frontier on a dedicated TaskExecutor. Terminating the stream cancels the scan.
    func scan(_ request: ScanRequest) -> AsyncStream<DiskScanEvent>
    /// Wrap a finished tree in a browsing session (live: an actor holding the arena).
    func makeSession(_ tree: FileTree, scanRoot: AllowedRoot, ignore: IgnoreMatcher) -> any MapBrowsing
}

public protocol MapBrowsing: Sendable {
    func rootNode() async -> MapNode
    func node(_ id: FileTree.NodeID) async -> MapNode?
    /// Sorted by bytes desc; `limit` largest + one aggregate. Feeds both the list and the bubbles.
    /// lstats the returned rows (≤ limit + 1) and fills `protection` through SafetyChecking.protection.
    func children(of id: FileTree.NodeID, limit: Int) async -> [MapNode]
    /// Breadcrumbs, root first.
    func ancestors(of id: FileTree.NodeID) async -> [MapNode]
    func url(of id: FileTree.NodeID) async -> URL?
    func info(of id: FileTree.NodeID) async -> ItemInfo?
    /// Re-list a collapsed package with the same lister. Every row it returns carries .insidePackage.
    func expandPackage(_ id: FileTree.NodeID) async throws(GlintError) -> [MapNode]
    /// Selected nodes -> SafetyChecking.admit against the Disk Map root (home or volume mount), after
    /// checking the lstat inode against FileTree.fileIDs (.changed("inode") when the folder was replaced).
    func candidates(for ids: [FileTree.NodeID]) async -> (admitted: [Candidate], refused: [RefusedItem])
    /// After disposal: subtract size and itemCount up the parent chain.
    func markRemoved(_ ids: [FileTree.NodeID]) async
}

/// Back/forward history; breadcrumbs come from MapBrowsing.ancestors(of: current).
public struct MapNavigation: Sendable, Hashable {
    public var current: FileTree.NodeID
    public var back: [FileTree.NodeID] = []
    public var forward: [FileTree.NodeID] = []

    public init(current: FileTree.NodeID, back: [FileTree.NodeID] = [], forward: [FileTree.NodeID] = []) {
        self.current = current
        self.back = back
        self.forward = forward
    }

    public var canGoBack: Bool { !back.isEmpty }
    public var canGoForward: Bool { !forward.isEmpty }
    public mutating func open(_ id: FileTree.NodeID) { back.append(current); forward.removeAll(); current = id }
    public mutating func goBack() { if let p = back.popLast() { forward.append(current); current = p } }
    public mutating func goForward() { if let n = forward.popLast() { back.append(current); current = n } }
}

public struct ReclaimEstimate: Sendable, Hashable {
    public var allocated: ByteCount           // what the list shows (du semantics)
    /// Σ (mayShare ? PRIVATESIZE : ALLOCSIZE) + whole clone groups fully selected.
    public var lowerBound: ByteCount
    public var sharedWithOutside: ByteCount

    public init(allocated: ByteCount, lowerBound: ByteCount, sharedWithOutside: ByteCount) {
        self.allocated = allocated
        self.lowerBound = lowerBound
        self.sharedWithOutside = sharedWithOutside
    }
}

public protocol ReclaimEstimating: Sendable {
    /// Clone-aware walk of the selection only (CMNEXT_PRIVATESIZE|CLONEID|EXT_FLAGS|CLONE_REFCNT; 3.5-6x slower).
    func estimateReclaim(for urls: [URL]) async -> ReclaimEstimate
}

public struct ItemSize: Sendable, Hashable {
    public var url: URL
    public var allocated: ByteCount
    public var fileCount: Int
    public var unreadable: Int
    public var newestModification: Date?
    public var isBusyHint: Bool               // not authoritative; AT_NODELETEBUSY decides at delete time

    public init(url: URL, allocated: ByteCount, fileCount: Int, unreadable: Int, newestModification: Date? = nil,
                isBusyHint: Bool) {
        self.url = url
        self.allocated = allocated
        self.fileCount = fileCount
        self.unreadable = unreadable
        self.newestModification = newestModification
        self.isBusyHint = isBusyHint
    }
}

/// Same lister as Disk Map in a no-tree mode (one total per direct child of a bounded root).
public protocol ItemSizing: Sendable {
    func sizeChildren(of root: URL, excluding ignore: IgnoreMatcher) async -> [ItemSize]
    func size(of urls: [URL]) async -> [ItemSize]
}
