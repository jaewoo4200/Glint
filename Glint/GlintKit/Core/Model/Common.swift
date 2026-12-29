// GlintCore model · Common: shared aliases, identity (Fingerprint, VolumeIdentity), scan issues, GlintError.
import Foundation

/// canonicalPathKey (or F_GETPATH) of the parent + "/" + the literal leaf name as stored on disk.
/// Never built with standardizedFileURL (strips /private, so keys stop matching canonicalPathKey) or
/// resolvingSymlinksInPath (also follows a leaf symlink, so the check would judge a different file).
public typealias LocationKey = String

/// Normalized CFBundleIdentifier: lowercased, trimmed of "/" and whitespace.
public typealias BundleID = String

public enum Risk: Int, Codable, Sendable, Hashable, Comparable {
    case low = 0, medium, high
    public static func < (a: Risk, b: Risk) -> Bool { a.rawValue < b.rawValue }
}

/// Identity + change detector, taken at scan time and compared again right before disposal.
public struct Fingerprint: Codable, Sendable, Hashable {
    public var fsid: UInt64            // statfs f_fsid. NOT st_dev: System and Data volumes share st_dev.
    public var inode: UInt64
    public var fileType: UInt16        // st_mode & S_IFMT
    public var allocatedBytes: Int64   // st_blocks * 512 (== ATTR_FILE_ALLOCSIZE == du)
    public var mtimeNanoseconds: Int64
    public var linkCount: UInt16
    public var ownerUID: UInt32
    /// st_flags: SF_RESTRICTED, SF_NOUNLINK, UF/SF_IMMUTABLE, SF_DATALESS, SF_FIRMLINK.
    public var flags: UInt32
    public var birthtimeNanoseconds: Int64   // st_birthtime. Directories compare inode + type + birthtime
                                             // (inodes repeat across freshly formatted removable volumes)

    public init(fsid: UInt64, inode: UInt64, fileType: UInt16, allocatedBytes: Int64, mtimeNanoseconds: Int64,
                linkCount: UInt16, ownerUID: UInt32, flags: UInt32, birthtimeNanoseconds: Int64) {
        self.fsid = fsid
        self.inode = inode
        self.fileType = fileType
        self.allocatedBytes = allocatedBytes
        self.mtimeNanoseconds = mtimeNanoseconds
        self.linkCount = linkCount
        self.ownerUID = ownerUID
        self.flags = flags
        self.birthtimeNanoseconds = birthtimeNanoseconds
    }

    public var isDirectory: Bool { fileType == UInt16(S_IFDIR) }
    public var isSymlink: Bool { fileType == UInt16(S_IFLNK) }
    public var isRegularFile: Bool { fileType == UInt16(S_IFREG) }
    public var isDataless: Bool { flags & UInt32(SF_DATALESS) != 0 }
    public var isSIPRestricted: Bool { flags & UInt32(SF_RESTRICTED) != 0 }
    public var isNoUnlink: Bool { flags & UInt32(SF_NOUNLINK) != 0 }
    public var isImmutable: Bool { flags & (UInt32(SF_IMMUTABLE) | UInt32(UF_IMMUTABLE)) != 0 }

    /// Which field moved since `other` was taken; nil when the item is unchanged. Directories ignore mtime and
    /// allocated size (listing a folder changes neither identity nor content) but compare birthtime.
    public func changedField(since other: Fingerprint) -> String? {
        if fsid != other.fsid { return "fsid" }
        if inode != other.inode { return "inode" }
        if fileType != other.fileType { return "fileType" }
        if birthtimeNanoseconds != other.birthtimeNanoseconds { return "birthtime" }
        if ownerUID != other.ownerUID { return "owner" }
        if flags != other.flags { return "flags" }
        if !isDirectory {
            if mtimeNanoseconds != other.mtimeNanoseconds { return "mtime" }
            if allocatedBytes != other.allocatedBytes { return "allocatedBytes" }
            if linkCount != other.linkCount { return "linkCount" }
        }
        return nil
    }
}

/// Which copy of a volume a root belongs to. A same-named card or drive mounted at the same path
/// reports the same f_fsid and the same root inode (2), so fsid alone cannot tell them apart.
public struct VolumeIdentity: Codable, Sendable, Hashable {
    public var fsid: UInt64              // statfs f_fsid
    public var volumeUUID: String?       // ATTR_VOL_UUID / URLResourceKey.volumeUUIDStringKey (nil on some FAT media)
    public var mountedFrom: String       // statfs f_mntfromname, e.g. "/dev/disk5s1"
    public var fsTypeName: String        // statfs f_fstypename: apfs, hfs, msdos, exfat, smbfs ...
    public var creationDate: Date?       // URLResourceKey.volumeCreationDateKey (APFS)
    public var ignoresOwnership: Bool    // MNT_IGNORE_OWNERSHIP: every object reports the current uid

    public init(fsid: UInt64, volumeUUID: String? = nil, mountedFrom: String, fsTypeName: String,
                creationDate: Date? = nil, ignoresOwnership: Bool) {
        self.fsid = fsid
        self.volumeUUID = volumeUUID
        self.mountedFrom = mountedFrom
        self.fsTypeName = fsTypeName
        self.creationDate = creationDate
        self.ignoresOwnership = ignoresOwnership
    }

    /// Same physical volume: UUID when both sides have one, else mounted-from + fsid + creation date.
    public func isSameVolume(as other: VolumeIdentity) -> Bool {
        if let a = volumeUUID, let b = other.volumeUUID { return a == b && fsTypeName == other.fsTypeName }
        return fsid == other.fsid && mountedFrom == other.mountedFrom && fsTypeName == other.fsTypeName
            && creationDate == other.creationDate
    }
}

/// Per-scan error tally. Scans never stop on a directory error.
public struct ScanIssues: Codable, Sendable, Hashable {
    public var needsFullDiskAccess = 0   // EPERM and owner == getuid()  (TCC)
    public var systemProtected = 0       // EPERM and owner != getuid()  (SIP / asset dirs; FDA does not help)
    public var permissionDenied = 0      // EACCES (BSD permissions / ACL)
    public var notDownloaded = 0         // SF_DATALESS directory or EDEADLK under the materialize-OFF policy
    public var vanished = 0              // ENOENT
    public var other = 0
    public var samplePaths: [String] = []   // first 50

    public init() {}

    public var total: Int { needsFullDiskAccess + systemProtected + permissionDenied + notDownloaded + vanished + other }

    public mutating func record(_ issue: ScanIssueKind, path: String) {
        switch issue {
        case .needsFullDiskAccess: needsFullDiskAccess += 1
        case .systemProtected: systemProtected += 1
        case .permissionDenied: permissionDenied += 1
        case .notDownloaded: notDownloaded += 1
        case .vanished: vanished += 1
        case .other: other += 1
        }
        if samplePaths.count < 50 { samplePaths.append(path) }
    }

    public mutating func merge(_ other: ScanIssues) {
        needsFullDiskAccess += other.needsFullDiskAccess
        systemProtected += other.systemProtected
        permissionDenied += other.permissionDenied
        notDownloaded += other.notDownloaded
        vanished += other.vanished
        self.other += other.other
        for p in other.samplePaths where samplePaths.count < 50 { samplePaths.append(p) }
    }
}

public enum ScanIssueKind: Sendable, Hashable {
    case needsFullDiskAccess, systemProtected, permissionDenied, notDownloaded, vanished, other

    /// Classify a failed open/stat: EPERM is TCC when we own the item (Full Disk Access would fix it) and SIP or
    /// an asset directory otherwise; EACCES is plain BSD permissions; EDEADLK is a dataless item under the
    /// materialize-OFF policy.
    public init(errno code: Int32, ownerIsCurrentUser: Bool?) {
        switch code {
        case EPERM: self = ownerIsCurrentUser == false ? .systemProtected : .needsFullDiskAccess
        case EACCES: self = .permissionDenied
        case EDEADLK: self = .notDownloaded
        case ENOENT, ENOTDIR: self = .vanished
        default: self = .other
        }
    }
}

public enum FullDiskAccessStatus: String, Codable, Sendable, Hashable { case granted, denied, unknown }

/// Result of probing one root with open(2): EPERM -> tccDenied, EACCES -> posixDenied, ENOENT -> absent.
/// `unreadable`: a listing that could not be taken (a tool that failed), never "nothing there".
public enum RootAccess: String, Codable, Sendable, Hashable { case readable, tccDenied, posixDenied, absent, unreadable }

/// One error type crosses every service boundary. Per-item failures go into reports, not alerts.
public enum GlintError: Error, Codable, Sendable, Hashable {
    case fullDiskAccessRequired(path: String)
    case permissionDenied(path: String, posixCode: Int32)
    case notFound(path: String)
    case volumeUnavailable(name: String)
    case volumeDisappeared(path: String)
    case blockedBySafetyPolicy(path: String, refusal: Refusal)
    case trashUnsupported(path: String)          // NSCocoaErrorDomain 3328 / OSStatus -120
    case needsAdministrator(path: String)        // EACCES / Cocoa 513 on a root-owned item
    case toolFailed(command: String, status: Int32, stderr: String)
    case corruptStore(path: String)              // JSON store kept as *.corrupt-<ts>, default loaded
    case ignoreListUnavailable(path: String)     // fail closed: every dispose button off until fixed
    case nothingSelected                         // run/execute with an empty plan is rejected
    case staleFindings(scannedAt: Date)          // older than DisposalPlan.maxAge: re-scan first
    case posix(code: Int32, operation: String, path: String)
    case cancelled
}
