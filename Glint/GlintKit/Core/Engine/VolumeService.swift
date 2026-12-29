// GlintCore engine · VolumeService: mounted volumes, their usage and the per-volume deletion policy, from
// statfs(2) and URL resource values. Mount/unmount notifications come from the Platform layer (NSWorkspace).
import Darwin
import Foundation

public struct VolumeService: VolumeProviding {
    private let changesSource: @Sendable () -> AsyncStream<VolumeChange>

    public init(changes: @escaping @Sendable () -> AsyncStream<VolumeChange> = { AsyncStream { $0.finish() } }) {
        changesSource = changes
    }

    public static let supportedFileSystems: Set<String> = ["apfs", "hfs", "msdos", "exfat"]

    public func scanTargets() async -> [ScanTarget] {
        let keys: Set<URLResourceKey> = [.volumeNameKey, .volumeIsInternalKey, .volumeIsRemovableKey, .volumeUUIDStringKey,
                                         .volumeIsRootFileSystemKey, .volumeCreationDateKey, .volumeIsBrowsableKey]
        let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: Array(keys),
                                                         options: [.skipHiddenVolumes]) ?? []
        var targets: [ScanTarget] = []
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            var sfs = statfs()
            guard statfs(url.path(percentEncoded: false), &sfs) == 0 else { continue }
            let mountedOn = Posix.mountString(sfs.f_mntonname)
            guard mountedOn == url.path(percentEncoded: false) || mountedOn + "/" == url.path(percentEncoded: false) || url.path(percentEncoded: false) == "/" else { continue }
            let flags = sfs.f_flags
            let fsType = Posix.string(sfs.f_fstypename)
            let isRoot = values.volumeIsRootFileSystem ?? (mountedOn == "/")
            let isLocal = flags & UInt32(MNT_LOCAL) != 0
            let readOnly = flags & UInt32(MNT_RDONLY) != 0
            let dontBrowse = flags & UInt32(MNT_DONTBROWSE) != 0
            let identity = VolumeIdentity(statfs: sfs, volumeUUID: values.volumeUUIDString, creationDate: values.volumeCreationDate)
            let deletion: VolumeDeletionPolicy
            if isRoot {
                deletion = .allowed
            } else if readOnly {
                deletion = .viewOnly(.readOnly)
            } else if !isLocal {
                deletion = .viewOnly(fsType.hasPrefix("smb") || fsType.hasPrefix("nfs") || fsType.hasPrefix("afp") ? .network : .notLocal)
            } else if dontBrowse {
                deletion = .viewOnly(.dontBrowse)
            } else if !Self.supportedFileSystems.contains(fsType) {
                deletion = .viewOnly(.unsupportedFileSystem)
            } else if Self.looksLikeMacOSInstall(mountedOn) {
                deletion = .viewOnly(.macOSInstall)
            } else if Self.looksLikeTimeMachine(mountedOn) {
                deletion = .viewOnly(.timeMachine)
            } else if identity.ignoresOwnership {
                deletion = .trashOnly
            } else {
                deletion = .allowed
            }
            let usage = try? await usage(for: url)
            targets.append(ScanTarget(id: values.volumeUUIDString ?? mountedOn,
                                      root: isRoot ? .startupDisk : .volume(url),
                                      url: url,
                                      name: values.volumeName ?? url.lastPathComponent,
                                      isInternal: values.volumeIsInternal ?? false,
                                      isRemovable: values.volumeIsRemovable ?? false,
                                      isNetwork: !isLocal,
                                      isReadOnly: readOnly,
                                      isRootFileSystem: isRoot,
                                      identity: identity,
                                      deletion: deletion,
                                      usage: usage))
        }
        return targets.sorted { ($0.isRootFileSystem ? 0 : 1, $0.name) < ($1.isRootFileSystem ? 0 : 1, $1.name) }
    }

    public func usage(for url: URL) async throws(GlintError) -> VolumeUsage {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey,
                                         .volumeAvailableCapacityForImportantUsageKey,
                                         .volumeAvailableCapacityForOpportunisticUsageKey]
        guard let v = try? url.resourceValues(forKeys: keys), let total = v.volumeTotalCapacity,
              let available = v.volumeAvailableCapacity else {
            throw GlintError.volumeUnavailable(name: url.lastPathComponent)
        }
        return VolumeUsage(total: ByteCount(total), available: ByteCount(available),
                           availableImportant: v.volumeAvailableCapacityForImportantUsage ?? ByteCount(available),
                           availableOpportunistic: v.volumeAvailableCapacityForOpportunisticUsage ?? ByteCount(available))
    }

    public func changes() -> AsyncStream<VolumeChange> { changesSource() }

    static func looksLikeMacOSInstall(_ mount: String) -> Bool {
        var st = stat()
        return stat(mount + "/System/Library/CoreServices/SystemVersion.plist", &st) == 0
            || stat(mount + "/private/var/db", &st) == 0
    }

    static func looksLikeTimeMachine(_ mount: String) -> Bool {
        var st = stat()
        return stat(mount + "/Backups.backupdb", &st) == 0 || stat(mount + "/.com.apple.TimeMachine.supported", &st) == 0
    }
}
