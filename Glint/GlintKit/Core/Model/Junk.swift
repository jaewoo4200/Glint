// GlintCore model · Junk: junk categories, items and scan results. The catalog is data (JunkCatalog.swift);
// the scanner (JunkScanner) applies it.
import Foundation

public enum RootSpec: Codable, Sendable, Hashable {
    /// Items are the direct children of this directory, never the directory itself.
    case children(of: String, requiresFullDiskAccess: Bool)
    /// The path itself is one item (a tool's cache folder). The allowed root is its parent directory.
    case item(String, requiresFullDiskAccess: Bool)
    /// A glob with "*" components, expanded by an fd walk (never glob(3) or FileManager: both follow a symlinked
    /// last component). Items are the matches. The allowed root is the literal prefix before the first "*".
    case glob(String, requiresFullDiskAccess: Bool)
    /// <volume>/.Trashes/<uid>/* on every local, writable, non-boot volume.
    case mountedVolumeTrashes
    /// One row per device / runtime from a tool listing; disposed with the per-row ToolCommand.
    case tool(ToolListing)
    /// `Cache`, `Code Cache` and `GPUCache` in `~/Library/Application Support/<folder>` of every installed Electron
    /// app (ElectronAppFinding). Each folder is opened as `RootKind.electronAppSupport`; the folder itself is never
    /// an item, and a folder another category owns is skipped.
    case electronCaches

    /// The literal directory the safety policy opens as the root.
    public var rootPath: String? {
        switch self {
        case .children(let p, _): return p
        case .item(let p, _):
            let parts = p.split(separator: "/", omittingEmptySubsequences: true).dropLast()
            return (p.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/")
        case .glob(let pattern, _):
            let parts = pattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
            let fixed = parts.prefix { !$0.contains("*") }
            return (pattern.hasPrefix("/") ? "/" : "") + fixed.joined(separator: "/")
        case .mountedVolumeTrashes, .tool, .electronCaches: return nil
        }
    }

    public var requiresFullDiskAccess: Bool {
        switch self {
        case .children(_, let f), .glob(_, let f), .item(_, let f): f
        case .mountedVolumeTrashes: true
        case .tool, .electronCaches: false
        }
    }
}

public enum SmartSelectRule: Codable, Sendable, Hashable {
    case always
    case never
    case notModifiedFor(days: Int)                 // newest mtime inside the item (re-checked at execute)
    case ownerNotRunning
    case brokenAndOlderThan(days: Int)             // the category's BrokenCheck says broken, and the item is that old
    case unmodifiedSinceCreation                   // mtime == birthtime (±2 s): never edited since it was written
    case recommendedOptIn                          // passes only when the request opts the category in
    case notTrashedByGlintWithin(days: Int)        // (fsid, inode) not in a recent DeletionRecord
    case largerThan(bytes: Int64)
}

/// Which verdict `SmartSelectRule.brokenAndOlderThan` asks for (BrokenItemClassifier).
public enum BrokenCheck: String, Codable, Sendable, Hashable {
    case preferencesPlist   // a .plist PropertyListSerialization cannot parse
    case launchdJob         // a job plist whose program path no longer exists
}

/// Extra per-item metadata a category reads at scan time (never content beyond the named file).
public enum ItemInfoSource: String, Codable, Sendable, Hashable {
    /// `<backup>/Info.plist` of a Finder / iTunes device backup: device name, product type, last backup date.
    case deviceBackup
}

/// What a device backup's Info.plist says about it. `deviceKey` groups the backups of one device.
public struct DeviceBackupInfo: Codable, Sendable, Hashable {
    public var deviceName: String?
    public var productType: String?          // "iPhone16,1"
    public var lastBackupDate: Date?
    /// "Unique Identifier" / "Target Identifier" (the device UDID), else "<name>|<product type>".
    public var deviceKey: String

    public init(deviceName: String?, productType: String?, lastBackupDate: Date?, deviceKey: String) {
        self.deviceName = deviceName
        self.productType = productType
        self.lastBackupDate = lastBackupDate
        self.deviceKey = deviceKey
    }
}

/// Catalog entry: data, not logic.
public struct JunkCategoryDefinition: Sendable, Identifiable, Hashable {
    public var id: String
    public var group: String
    public var roots: [RootSpec]
    public var risk: Risk
    public var disposal: DisposalMethod
    public var smartSelect: [SmartSelectRule]      // all must pass
    public var hidden: [NamePattern] = []          // never offered
    public var unchecked: [NamePattern] = []       // offered, never smart-selected
    public var skipWhileRunning: [String] = []     // bundle IDs or executable names of the owner
    public var minimumBytes: Int64 = 0             // items below are not offered
    public var enabledByDefault = true
    public var brokenCheck: BrokenCheck? = nil     // required by .brokenAndOlderThan
    /// Root-owned roots: every item is disposed through the privileged helper as this kind (DECISIONS D8-1).
    public var helperKind: HelperPathKind? = nil
    /// Per-item metadata read at scan time (device backups).
    public var itemInfo: ItemInfoSource? = nil

    public init(id: String, group: String, roots: [RootSpec], risk: Risk, disposal: DisposalMethod,
                smartSelect: [SmartSelectRule], hidden: [NamePattern] = [], unchecked: [NamePattern] = [],
                skipWhileRunning: [String] = [], minimumBytes: Int64 = 0, enabledByDefault: Bool = true,
                brokenCheck: BrokenCheck? = nil, helperKind: HelperPathKind? = nil, itemInfo: ItemInfoSource? = nil) {
        self.itemInfo = itemInfo
        self.brokenCheck = brokenCheck
        self.helperKind = helperKind
        self.id = id
        self.group = group
        self.roots = roots
        self.risk = risk
        self.disposal = disposal
        self.smartSelect = smartSelect
        self.hidden = hidden
        self.unchecked = unchecked
        self.skipWhileRunning = skipWhileRunning
        self.minimumBytes = minimumBytes
        self.enabledByDefault = enabledByDefault
    }

    public var requiresFullDiskAccess: Bool { roots.contains { $0.requiresFullDiskAccess } }
    public var requiresHelper: Bool { helperKind != nil }
}

extension Array where Element == JunkCategoryDefinition {
    /// The root paths the safety policy may open for each category, indexed as RootKind.junk(specIndex:).
    public var rootCatalog: [String: [String]] {
        var map: [String: [String]] = [:]
        for def in self { map[def.id] = def.roots.map { $0.rootPath ?? "" } }
        return map
    }
}

public enum UncheckedReason: String, Codable, Sendable, Hashable {
    case appleItem, ownerRunning, expensiveToRebuild, tooRecent, highRisk, userData, needsReview
    case restoredRecently
    case trashedByGlintRecently
    case optInRequired
    case redirectedRoot
    case notBroken
}

public struct JunkItem: Sendable, Identifiable, Hashable {
    public var id: LocationKey { candidate.id }
    public var candidate: Candidate
    public var category: String
    public var displayName: String
    public var detail: String?
    public var allocatedBytes: ByteCount
    public var fileCount: Int
    public var modifiedAt: Date?
    public var isSmartSelected: Bool
    public var uncheckedReason: UncheckedReason?
    public var sizeTruncated: Bool
    /// Rows that belong together on the review table (one device's backups). nil: a plain row.
    public var groupKey: String?
    /// Device backups only: what the backup's Info.plist says (nil when it is missing or unreadable).
    public var deviceBackup: DeviceBackupInfo?

    public init(candidate: Candidate, category: String, displayName: String, detail: String? = nil,
                allocatedBytes: ByteCount, fileCount: Int, modifiedAt: Date? = nil, isSmartSelected: Bool,
                uncheckedReason: UncheckedReason? = nil, sizeTruncated: Bool = false, groupKey: String? = nil,
                deviceBackup: DeviceBackupInfo? = nil) {
        self.groupKey = groupKey
        self.deviceBackup = deviceBackup
        self.candidate = candidate
        self.category = category
        self.displayName = displayName
        self.detail = detail
        self.allocatedBytes = allocatedBytes
        self.fileCount = fileCount
        self.modifiedAt = modifiedAt
        self.isSmartSelected = isSmartSelected
        self.uncheckedReason = uncheckedReason
        self.sizeTruncated = sizeTruncated
    }

    /// Not downloaded to this Mac (an iCloud trash item): it frees nothing here, its size is 0.
    public var isCloudOnly: Bool { candidate.cloud == .dataless }
}

public struct JunkCategoryResult: Sendable, Identifiable, Hashable {
    public var id: String
    public var items: [JunkItem]
    public var totalBytes: ByteCount
    public var smartSelectedBytes: ByteCount
    public var access: RootAccess
    public var issues: ScanIssues
    public var refused: [RefusedItem]        // first 200
    public var refusedCount: Int
    public var redirectedTo: String?

    public init(id: String, items: [JunkItem], totalBytes: ByteCount, smartSelectedBytes: ByteCount,
                access: RootAccess, issues: ScanIssues, refused: [RefusedItem], refusedCount: Int,
                redirectedTo: String? = nil) {
        self.id = id
        self.items = items
        self.totalBytes = totalBytes
        self.smartSelectedBytes = smartSelectedBytes
        self.access = access
        self.issues = issues
        self.refused = refused
        self.refusedCount = refusedCount
        self.redirectedTo = redirectedTo
    }
}

public struct JunkScanRequest: Sendable {
    public var categories: [String]              // in catalog order
    public var ignore: IgnoreMatcher
    public var fullDiskAccess: FullDiskAccessStatus
    public var includeTrashInRecommended: Bool

    public init(categories: [String], ignore: IgnoreMatcher, fullDiskAccess: FullDiskAccessStatus,
                includeTrashInRecommended: Bool = false) {
        self.categories = categories
        self.ignore = ignore
        self.fullDiskAccess = fullDiskAccess
        self.includeTrashInRecommended = includeTrashInRecommended
    }
}

public struct JunkScanProgress: Sendable, Hashable {
    public var category: String
    public var itemsFound: Int
    public var bytesFound: ByteCount
    public var currentPath: String?

    public init(category: String, itemsFound: Int, bytesFound: ByteCount, currentPath: String? = nil) {
        self.category = category
        self.itemsFound = itemsFound
        self.bytesFound = bytesFound
        self.currentPath = currentPath
    }
}

public struct JunkScanResult: Sendable, Hashable {
    public var categories: [JunkCategoryResult]
    public var startedAt: Date
    public var finishedAt: Date
    public var cancelled: Bool

    public init(categories: [JunkCategoryResult], startedAt: Date, finishedAt: Date, cancelled: Bool = false) {
        self.categories = categories
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.cancelled = cancelled
    }

    public var totalBytes: ByteCount { categories.reduce(0) { $0 + $1.totalBytes } }
    public var smartSelectedBytes: ByteCount { categories.reduce(0) { $0 + $1.smartSelectedBytes } }
}

/// .unbounded: categoryFinished must arrive (review while scanning).
public enum JunkScanEvent: Sendable {
    case categoryStarted(String)
    case progress(JunkScanProgress)
    case categoryFinished(JunkCategoryResult)
    case finished(JunkScanResult)
}

public protocol JunkScanning: Sendable {
    var catalog: [JunkCategoryDefinition] { get }
    func scan(_ request: JunkScanRequest) -> AsyncStream<JunkScanEvent>
}
