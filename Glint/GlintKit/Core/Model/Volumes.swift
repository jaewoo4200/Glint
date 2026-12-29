// GlintCore model · Volumes: volumes, usage and the per-volume deletion policy.
import Foundation

public struct VolumeUsage: Codable, Sendable, Hashable {
    public var total: ByteCount                    // volumeTotalCapacityKey
    public var available: ByteCount                // volumeAvailableCapacityKey
    public var availableImportant: ByteCount       // ...ForImportantUsageKey (7-23 ms, off main)
    public var availableOpportunistic: ByteCount   // ...ForOpportunisticUsageKey

    public init(total: ByteCount, available: ByteCount, availableImportant: ByteCount,
                availableOpportunistic: ByteCount) {
        self.total = total
        self.available = available
        self.availableImportant = availableImportant
        self.availableOpportunistic = availableOpportunistic
    }

    public var purgeable: ByteCount { max(0, availableImportant - available) }
    public var used: ByteCount { total - availableImportant }
    public var free: ByteCount { available }
}

/// Storage bar: used + purgeable + free == total; `selected` is drawn inside `used`.
public struct StorageBreakdown: Sendable, Hashable {
    public var used: ByteCount
    public var purgeable: ByteCount
    public var free: ByteCount
    public var selected: ByteCount
    public init(usage: VolumeUsage, selected: ByteCount) {
        used = usage.used; purgeable = usage.purgeable; free = usage.free; self.selected = selected
    }
}

public enum ScanRoot: Codable, Sendable, Hashable {
    case startupDisk          // "/" with firmlinks traversed, mount points skipped
    case volume(URL)
    case folder(URL)
}

public enum ViewOnlyReason: String, Codable, Sendable, Hashable {
    case readOnly, network, notLocal, dontBrowse, unsupportedFileSystem
    case macOSInstall      // has System/Library/CoreServices/SystemVersion.plist or private/var/db
    case apfsRole          // System / Data / Backup role
    case timeMachine       // Backups.backupdb, or listed by `tmutil destinationinfo`
}

/// Whether Disk Map may delete on this volume. Eligible: MNT_LOCAL, not MNT_RDONLY, not MNT_DONTBROWSE,
/// f_fstypename in {apfs, hfs, msdos, exfat}, and none of the ViewOnlyReason markers.
public enum VolumeDeletionPolicy: Sendable, Hashable {
    case allowed
    case trashOnly          // MNT_IGNORE_OWNERSHIP: uid is no safety signal -> moveToTrash only, extra confirmation
    case viewOnly(ViewOnlyReason)
}

public struct ScanTarget: Sendable, Identifiable, Hashable {
    public var id: String            // volumeUUID or path
    public var root: ScanRoot
    public var url: URL
    public var name: String
    public var isInternal: Bool
    public var isRemovable: Bool
    public var isNetwork: Bool
    public var isReadOnly: Bool      // from statfs MNT_RDONLY, not volumeIsReadOnlyKey
    public var isRootFileSystem: Bool
    public var identity: VolumeIdentity?
    public var deletion: VolumeDeletionPolicy
    public var usage: VolumeUsage?

    public init(id: String, root: ScanRoot, url: URL, name: String, isInternal: Bool, isRemovable: Bool,
                isNetwork: Bool, isReadOnly: Bool, isRootFileSystem: Bool, identity: VolumeIdentity? = nil,
                deletion: VolumeDeletionPolicy, usage: VolumeUsage? = nil) {
        self.id = id
        self.root = root
        self.url = url
        self.name = name
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isNetwork = isNetwork
        self.isReadOnly = isReadOnly
        self.isRootFileSystem = isRootFileSystem
        self.identity = identity
        self.deletion = deletion
        self.usage = usage
    }
}

public enum VolumeChange: Sendable, Hashable { case mounted(URL), unmounted(URL) }

public protocol VolumeProviding: Sendable {
    /// mountedVolumeURLs(includingResourceValuesForKeys:options: .skipHiddenVolumes), browsable only.
    func scanTargets() async -> [ScanTarget]
    func usage(for url: URL) async throws(GlintError) -> VolumeUsage
    /// NSWorkspace didMount / didUnmount. On unmount, stores drop every plan and selection on that volume.
    func changes() -> AsyncStream<VolumeChange>
}
