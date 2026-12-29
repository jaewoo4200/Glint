// GlintHelperKit · the contract between Glint and its privileged helper (research/DECISIONS.md D8-1). Foundation only:
// the daemon links this module and nothing else of GlintKit. Requests cross XPC as Codable JSON inside one ObjC
// method, so the ObjC surface is a single selector and every request is a typed case checked by HelperRules on
// both sides (the daemon never trusts the app's check).
import Foundation

public enum GlintHelper {
    public static let label = "com.jaewoolee.Glint.helper"
    public static let machService = label
    public static let plistName = label + ".plist"
    public static let appBundleID = "com.jaewoolee.Glint"
    public static let teamID = "VJVTG9T37N"
    /// The requirement the daemon puts on every connection: Glint's bundle identifier, signed by the team.
    public static let clientRequirement =
        "anchor apple generic and identifier \"\(appBundleID)\" and certificate leaf[subject.OU] = \"\(teamID)\""
    /// Bumped whenever a request's wire shape or meaning changes. The daemon stamps every reply with its version
    /// and the app (HelperClient) refuses the answer of a daemon of another one.
    /// 3: `restore`; `trash` no longer changes the owner of what it moves.
    public static let protocolVersion = 3
    /// The daemon's own state, root's alone (mode 0700): `staging/` holds an item while a restore checks it.
    public static let stateDirectory = "/Library/Application Support/" + label
}

@objc public protocol GlintHelperXPC {
    /// `request` and the reply are JSON of `HelperRequest` / `HelperReply`.
    func perform(_ request: Data, reply: @escaping @Sendable (Data) -> Void)
}

/// launchd's system domain only: `/Library/LaunchAgents` jobs live in user sessions and the app boots them out itself.
public enum HelperLaunchdAction: String, Codable, Sendable, Hashable {
    case bootout, bootstrap, disable, enable
}

/// What a privileged path may be: each kind has its own allow-list in HelperRules.
public enum HelperPathKind: String, Codable, Sendable, Hashable {
    case appBundle            // /Applications/<name>.app (root-owned)
    case launchdPlist         // /Library/LaunchAgents/*.plist, /Library/LaunchDaemons/*.plist
    case privilegedHelper     // /Library/PrivilegedHelperTools/<tool>
    case systemCacheEntry     // /Library/Caches/<child>
    case systemLogEntry       // /Library/Logs/<child>, /private/var/log/asl/<file>, /private/var/log/<file>
}

public struct HelperPath: Codable, Sendable, Hashable {
    public var path: String
    public var kind: HelperPathKind
    /// The inode the app saw at scan time; the daemon refuses a path whose inode changed since.
    public var inode: UInt64

    public init(path: String, kind: HelperPathKind, inode: UInt64) {
        self.path = path
        self.kind = kind
        self.inode = inode
    }
}

public enum HelperRequest: Codable, Sendable, Hashable {
    case ping
    case flushDNSCache
    case reindexSpotlight(volumePath: String)
    case launchd(action: HelperLaunchdAction, label: String, plistPath: String)
    /// Moves root-owned items into the Trash of the user `ownerUID`. Nothing else about them changes: they keep
    /// their owner, so what is in the Trash is what was removed, and `restore` can put it back.
    case trash(items: [HelperPath], ownerUID: UInt32, trashPath: String)
    /// Unlinks regenerable system items for good (caches, logs); never an app bundle or a plist.
    case remove(items: [HelperPath])
    /// The direct children of one of the system cache / log roots, sized.
    case list(directory: String)
    /// Puts back what `trash` moved into the user's Trash, never over anything. `item` is the original path, its
    /// kind and the inode the scan saw (a rename keeps the inode, so it names the trashed item too). The daemon
    /// stages the item where only root can reach it and checks it there: an app bundle goes back as it is (the
    /// user's, like an app dragged into /Applications); a launchd plist or a helper tool goes back only while it is
    /// still root's alone, because root runs what those folders hold; a LaunchDaemons plist also needs the program it
    /// starts to be there and root's alone.
    case restore(item: HelperPath, trashedPath: String, ownerUID: UInt32, trashPath: String)
}

/// The words the daemon refuses with. One set for both sides: the daemon answers with them, the app maps them.
public enum HelperReason {
    public static let vanished = "vanished"
    public static let symbolicLink = "symbolic link"
    public static let sipProtected = "SIP-protected"
    public static let changedSinceScan = "changed since scan"
    public static let protectedLabel = "protected label"
    public static let notABundle = "not a bundle"
    public static let notAFile = "not a file"
    public static let destinationExists = "destination exists"
    public static let destinationFolderMissing = "destination folder missing"
    /// A single file that root does not own alone any more (another owner, writable by others, or a second name).
    public static let notRoots = "not root's alone"
    /// A LaunchDaemons plist whose program is missing or is not root's alone: root would start whatever is there.
    public static let programNotRoots = "the job's program is not root's alone"
    /// A LaunchDaemons plist that does not parse or names no absolute program: nothing to check, so nothing goes back.
    public static let unreadableJob = "the job's plist cannot be read"
    /// The entry is a mounted volume: the helper never empties another file system.
    public static let mountPoint = "mount point"
    /// What arrived in the Trash was not the scanned item: the path was swapped while it moved.
    public static let changedDuringTheMove = "changed during the move"
    public static let notTheUsersTrash = "the Trash is not the user's folder"
    /// A refused item that could not be returned to the Trash stays staged; the next restore picks it up.
    public static let heldByTheHelper = "held by the helper until the next restore"
}

public struct HelperEntry: Codable, Sendable, Hashable {
    public var name: String
    public var isDirectory: Bool
    public var allocatedBytes: Int64
    public var modifiedAt: Date
    public var ownerUID: UInt32
    public var inode: UInt64
    public var isRestricted: Bool

    public init(name: String, isDirectory: Bool, allocatedBytes: Int64, modifiedAt: Date, ownerUID: UInt32, inode: UInt64,
                isRestricted: Bool) {
        self.name = name
        self.isDirectory = isDirectory
        self.allocatedBytes = allocatedBytes
        self.modifiedAt = modifiedAt
        self.ownerUID = ownerUID
        self.inode = inode
        self.isRestricted = isRestricted
    }
}

public struct HelperItemResult: Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable, Hashable { case done, refused, failed, vanished }

    public var path: String
    public var outcome: Outcome
    public var trashedPath: String?
    public var freedBytes: Int64
    public var reason: String?

    public init(path: String, outcome: Outcome, trashedPath: String? = nil, freedBytes: Int64 = 0, reason: String? = nil) {
        self.path = path
        self.outcome = outcome
        self.trashedPath = trashedPath
        self.freedBytes = freedBytes
        self.reason = reason
    }
}

public struct HelperReply: Codable, Sendable, Hashable {
    public enum Outcome: Codable, Sendable, Hashable {
        case ok
        case refused(reason: String)
        case failed(reason: String, exitStatus: Int32?)
        case items([HelperItemResult])
        case entries([HelperEntry])
    }

    public var protocolVersion: Int
    public var helperVersion: String
    public var uid: UInt32
    public var outcome: Outcome

    public init(protocolVersion: Int = GlintHelper.protocolVersion, helperVersion: String, uid: UInt32, outcome: Outcome) {
        self.protocolVersion = protocolVersion
        self.helperVersion = helperVersion
        self.uid = uid
        self.outcome = outcome
    }
}

public enum HelperWire {
    public static func encode<T: Encodable>(_ value: T) throws -> Data { try JSONEncoder().encode(value) }
    public static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T { try JSONDecoder().decode(type, from: data) }
}
