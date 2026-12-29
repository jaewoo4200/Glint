// GlintCore model · Safety: allowed roots, candidates, refusals and SafetyChecking.
//
// The deletion engine only ever acts on a Candidate, and a Candidate only comes out of SafetyChecking.admit,
// beneath an AllowedRoot that SafetyChecking.makeRoot derived from a RootKind. A path typed by a user, a folder
// picked in a panel or a string from a catalog can never reach unlink on its own.
import Foundation

public enum ProtectedMatch: Codable, Sendable, Hashable {
    case exact                 // the item itself can never be a candidate (children may be)
    case subtree               // nothing at or under it, and no ancestor of it either (descendant check)
    case childPrefix(String)   // children of `path` whose name starts with the prefix (case-folded), with subtrees
    case componentSuffix       // any component ending with `path`, case-insensitive on every volume (".photoslibrary")
}

public struct ProtectedPath: Codable, Sendable, Hashable {
    public var path: String
    public var match: ProtectedMatch
    public var reason: ProtectionReason
    /// Relative paths beneath a matched item that stay eligible (container caches, Mail Downloads).
    public var allowBeneath: [String] = []
    /// Disk Map only (free selection). Cleanup and Apps are allow-listed by their own rules.
    public var diskMapOnly = false

    public init(path: String, match: ProtectedMatch, reason: ProtectionReason, allowBeneath: [String] = [],
                diskMapOnly: Bool = false) {
        self.path = path
        self.match = match
        self.reason = reason
        self.allowBeneath = allowBeneath
        self.diskMapOnly = diskMapOnly
    }
}

public enum ProtectionReason: String, Codable, Sendable, Hashable {
    case systemVolume       // statfs f_mntonname == "/" (sealed, read-only)
    case sipRestricted      // SF_RESTRICTED
    case noUnlink           // SF_NOUNLINK or UF/SF_IMMUTABLE
    case rootOwned          // owner != getuid() outside the home folder
    case denylisted         // hard deny list
    case cloudSynced        // ~/Library/Mobile Documents, CloudStorage (File Provider roots)
    case userContainerRoot  // ~, ~/Documents, ~/Library ... the folder itself
    case ownData            // Glint's own support directory and bundle
    case mountPoint
    case unreadable
    case synthetic          // computed bucket, not a file
    case containsProtected  // a protected or ignored path lies beneath it
    case ignoredByUser
    case insidePackage      // removing part of a bundle breaks its signature / document
    case notDownloaded      // dataless: frees 0 bytes here and deletes the item on every device
    case viewOnlyVolume     // Time Machine, another macOS install, backup role, unsupported file system
}

/// Where an allowed root comes from. The path is derived inside SafetyChecking.makeRoot, never passed in,
/// so a folder picked in a panel can never become a deletion root by itself.
public enum RootKind: Codable, Sendable, Hashable {
    case junk(category: String, specIndex: Int)    // the catalog entry's roots[specIndex]
    case diskMapHome                               // ~ (also the root for folder scans under ~)
    case diskMapVolume(volumeUUID: String)         // mount point of an eligible non-boot volume
    case appFolder(AppFolder)
    case library(LibraryLocation)                  // a LibraryLocation root (first of its paths), for app resources
    case installers(InstallerScope)                // descendants only; the folders themselves are exact-protected
    case clutter(ClutterScope)                     // large & old, duplicates: ~ (and eligible volumes later)
    case volumeTrash(volumeUUID: String)           // <mount>/.Trashes/<uid> of a registered, writable volume
    /// ~/Library/Application Support/<folder> of an installed Electron app (RootSpec.electronCaches). The folder
    /// must be one plain path component; its Cache / Code Cache / GPUCache children are the candidates.
    case electronAppSupport(folder: String)
}

public enum AppFolder: String, Codable, Sendable, CaseIterable, Hashable {
    case applications, userApplications, setapp, userSetapp, steam, jetbrainsToolbox
}

public enum InstallerScope: String, Codable, Sendable, CaseIterable, Hashable {
    case downloads, desktop     // ~/Downloads, ~/Desktop
}

public enum ClutterScope: String, Codable, Sendable, CaseIterable, Hashable {
    case home
    case downloads      // ~/Downloads, top-level items only (ClutterKind.download)
}

public struct AllowedRoot: Codable, Sendable, Hashable {
    public var id: String                 // "junk.userCaches.0", "diskMap.home", "volume.<uuid>", "apps.applications"
    public var kind: RootKind
    public var canonicalPath: String
    public var fingerprint: Fingerprint   // root identity at scan time
    public var volume: VolumeIdentity     // re-read from rootFD at execute; any mismatch -> Refusal.volumeChanged
    public var isCaseSensitive: Bool      // volume capability; otherwise components compare case-insensitively
    /// A literal component was a symlink: the category shows "redirected", no smart-select.
    public var redirectedTo: String?

    public init(id: String, kind: RootKind, canonicalPath: String, fingerprint: Fingerprint, volume: VolumeIdentity,
                isCaseSensitive: Bool, redirectedTo: String? = nil) {
        self.id = id
        self.kind = kind
        self.canonicalPath = canonicalPath
        self.fingerprint = fingerprint
        self.volume = volume
        self.isCaseSensitive = isCaseSensitive
        self.redirectedTo = redirectedTo
    }
}

public enum InstallerKind: String, Codable, Sendable, CaseIterable, Hashable { case dmg, pkg, zip }

public enum CandidateOrigin: Codable, Sendable, Hashable {
    case junk(category: String)
    case diskMap
    case application(bundleID: BundleID?, kind: ResourceKind)
    case leftover(ownerID: String, kind: ResourceKind)
    case installer(InstallerKind)
    case clutter(kind: String)      // "large", "old", "duplicate"
}

/// URLResourceKey.isUbiquitousItemKey / SF_DATALESS, read at admit (every module).
public enum CloudState: String, Codable, Sendable, Hashable {
    case local
    /// Removing it removes it from iCloud on every device: view-only in every module.
    case synced
    case dataless    // not downloaded: refused (Refusal.notDownloaded)
}

/// Who might be using an item: matched against running apps by bundle ID, vendor component,
/// localizedName and executable name (exact bundle ID alone misses Chrome's "Google" cache folder).
public struct OwnerHint: Codable, Sendable, Hashable {
    public var bundleIDs: [BundleID] = []
    public var vendorComponent: String? = nil
    public var appNames: [String] = []
    public var executableNames: [String] = []

    public init(bundleIDs: [BundleID] = [], vendorComponent: String? = nil, appNames: [String] = [],
                executableNames: [String] = []) {
        self.bundleIDs = bundleIDs
        self.vendorComponent = vendorComponent
        self.appNames = appNames
        self.executableNames = executableNames
    }
}

/// Something that passed SafetyChecking.admit at scan time. Always a CHILD of `root`, never the root.
public struct Candidate: Codable, Sendable, Identifiable, Hashable {
    public var id: LocationKey
    public var origin: CandidateOrigin
    public var root: AllowedRoot
    public var relativeComponents: [String]   // beneath root, as stored on disk (NFD preserved)
    public var fingerprint: Fingerprint       // at scan time
    public var allocatedBytes: ByteCount      // subtree, hard links counted once
    /// Newest mtime inside, at scan; time-rule categories re-check it at execute.
    public var newestModification: Date?
    public var cloud: CloudState
    public var preferredDisposal: DisposalMethod
    public var ownerHint: OwnerHint?
    public var needsAdmin: Bool               // access(W_OK) failed on the item or its parent
    /// Already inside a Trash: moving it to the Trash would free nothing, so the "always Trash" safety net does
    /// not apply and the item is unlinked for good.
    public var mustRemovePermanently = false
    /// Set by the scanner for a helper-backed category: the disposal goes through the privileged helper as this kind.
    public var helperKind: HelperPathKind? = nil

    public init(id: LocationKey, origin: CandidateOrigin, root: AllowedRoot, relativeComponents: [String],
                fingerprint: Fingerprint, allocatedBytes: ByteCount, newestModification: Date? = nil,
                cloud: CloudState, preferredDisposal: DisposalMethod, ownerHint: OwnerHint? = nil, needsAdmin: Bool,
                mustRemovePermanently: Bool = false) {
        self.id = id
        self.origin = origin
        self.root = root
        self.relativeComponents = relativeComponents
        self.fingerprint = fingerprint
        self.allocatedBytes = allocatedBytes
        self.newestModification = newestModification
        self.cloud = cloud
        self.preferredDisposal = preferredDisposal
        self.ownerHint = ownerHint
        self.needsAdmin = needsAdmin
        self.mustRemovePermanently = mustRemovePermanently
    }

    /// root.canonicalPath + "/" + the components.
    public var path: String { root.canonicalPath + "/" + relativeComponents.joined(separator: "/") }
    public var name: String { relativeComponents.last ?? "" }
}

public enum Refusal: Error, Codable, Sendable, Hashable {
    case notBeneathRoot, isRoot, symlinkInPath, crossesVolume, sealedSystemVolume
    case sipRestricted, noUnlinkFlag, immutable
    case denylisted(String), protectedUserData(String)
    case containsProtected(String), containsIgnored(String)   // descendant check: the protected path beneath it
    case otherOwner, hardLinked
    case changed(String)               // which fingerprint field moved
    case volumeChanged                 // volume UUID / mntfromname / creation date differ from the scan
    case vanished, busy                // busy = AT_NODELETEBUSY returned EBUSY
    case ownerRunning(String)          // re-checked at execute, not only at scan
    case planExpired                   // DisposalPlan older than DisposalPlan.maxAge
    case notDownloaded, cloudConfirmationMissing
    case cloudSynced                   // iCloud-synced items are view-only in every module
    case insidePackage, viewOnlyVolume, redirectedRoot(String)
    case privilegedTargetNotAllowed    // outside the privileged allow-list
    case outsideTestFixture            // test process: root outside EngineEnvironment.allowedPrefixes
    case needsFullDiskAccess, readOnlyVolume, ownData, ignoredByUser, systemApp
    case posix(Int32)                  // an unexpected errno while checking
}

public protocol SafetyChecking: Sendable {
    /// ProtectedPath.defaults + .runtime(...) + .relativeToVolume(...) for every non-boot volume in use.
    var hardDeny: [ProtectedPath] { get }
    func locationKey(for url: URL) -> LocationKey?
    /// Derive the path from `kind`, then open the LITERAL path one component at a time (openat with
    /// O_DIRECTORY | O_NOFOLLOW from a home or volume fd). A symlinked component sets `redirectedTo`; the target
    /// must pass the deny list and the descendant check, and the category loses smart-select.
    func makeRoot(_ kind: RootKind) -> Result<AllowedRoot, Refusal>
    /// Scan time, lstat only: beneath root, not the root, no symlink in path, same volume, not hard-denied,
    /// NOTHING protected or ignored beneath it (component-wise, case-folded), no SF_RESTRICTED / SF_NOUNLINK /
    /// immutable, owner == getuid() unless the volume ignores ownership, not ignored (any module), cloud state read.
    /// `allowOtherOwner` (tool-backed rows a tool removes itself, such as a root-owned runtime image) skips only the
    /// owner test; every other check still applies.
    func admit(_ url: URL, root: AllowedRoot, origin: CandidateOrigin,
               disposal: DisposalMethod, ignore: IgnoreMatcher, allowOtherOwner: Bool) -> Result<Candidate, Refusal>
    /// Delete time, with the ignore rules loaded for THIS batch: volume identity re-read from rootFD, parent opened
    /// beneath the root (O_RESOLVE_BENEATH | O_NOFOLLOW_ANY), leaf fstatat with AT_SYMLINK_NOFOLLOW, fingerprint
    /// compared, flags / owner / descendant / ignore re-checked.
    func revalidate(_ candidate: Candidate, ignore: IgnoreMatcher) -> Result<Fingerprint, Refusal>
    /// Disk Map rows and bubbles: nil means selectable.
    func protection(ofPath path: String, fingerprint: Fingerprint, root: AllowedRoot) -> ProtectionReason?
}

extension SafetyChecking {
    /// `admit` for the common case: the item must belong to the current user.
    public func admit(_ url: URL, root: AllowedRoot, origin: CandidateOrigin, disposal: DisposalMethod,
                      ignore: IgnoreMatcher) -> Result<Candidate, Refusal> {
        admit(url, root: root, origin: origin, disposal: disposal, ignore: ignore, allowOtherOwner: false)
    }
}
