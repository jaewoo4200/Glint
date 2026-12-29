// GlintFakes · the fakes behind the privileged helper and purgeable space recovery (DECISIONS D8-1, D8-3).
//
// Public API:
//   FakePrivileged(world:)          PrivilegedRunning. The registration state is the world's `helperStatus`
//                                   (`.notRegistered` at first); `register()` moves it to `.requiresApproval`, and
//                                   `world.approveHelper()` stands in for the user's switch in Login Items
//                                   (`.helperApprovalRefused` keeps it at requiresApproval). `perform` runs the real
//                                   HelperRules and then acts on the fake tree: trash moves into ~/.Trash, remove
//                                   deletes the subtree, list reads the children; commands are recorded in
//                                   `world.calls` (`.helper(request)`) and succeed, or fail under `.helperFails`.
//   FakePurgeableRecovery(world:)   PurgeableRecovering over the start-up volume's `purgeable`; `recover` shrinks it
//                                   to zero in three progress events and the usage reflects the gain. Unavailable
//                                   under `.purgeableRecoveryUnavailable`.
import Foundation
import GlintCore

public struct FakePrivileged: PrivilegedRunning {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func status() async -> HelperStatus { world.helperStatus }

    public func register() async -> HelperStatus {
        if world.helperStatus == .notRegistered { world.setHelperStatus(.requiresApproval) }
        return world.helperStatus
    }

    public func unregister() async -> HelperStatus {
        world.setHelperStatus(.notRegistered)
        return world.helperStatus
    }

    public func openApprovalSettings() async {
        world.record(.openLoginItemsSettings)
    }

    public func perform(_ request: HelperRequest) async -> HelperReply.Outcome {
        guard world.helperStatus.isEnabled else { return .failed(reason: "no reply from the helper", exitStatus: nil) }
        world.record(.helper(request))
        if world.has(.helperFails), request != .ping { return .failed(reason: "fake helper failure", exitStatus: 1) }
        switch request {
        case .ping, .flushDNSCache:
            return .ok
        case .reindexSpotlight(let volume):
            return HelperRules.checkReindex(volumePath: volume).map { .refused(reason: $0.reason) } ?? .ok
        case .launchd(let action, let label, let plist):
            if let refusal = HelperRules.checkLaunchd(action: action, label: label, plistPath: plist) { return .refused(reason: refusal.reason) }
            guard world.item(at: plist) != nil else { return .refused(reason: "plist missing or not a file") }
            switch action {
            case .bootout, .disable: world.setLaunchdLoaded(label: label, loaded: false)
            case .bootstrap, .enable: world.setLaunchdLoaded(label: label, loaded: true)
            }
            return .ok
        case .trash(let items, let uid, let trashPath):
            if let refusal = HelperRules.checkTrashDestination(trashPath, ownerUID: uid) { return .refused(reason: refusal.reason) }
            if let refusal = trashRefusal(trashPath, uid: uid) { return refusal }
            return .items(items.map { item in
                if let refusal = HelperRules.checkTrash(item) ?? HelperRules.check(item, probe: probe(item.path)) {
                    return HelperItemResult(path: item.path, outcome: refusal.reason == HelperReason.vanished ? .vanished : .refused, reason: refusal.reason)
                }
                let trashed = world.moveToTrash(item.path)
                return HelperItemResult(path: item.path, outcome: .done, trashedPath: trashed)
            })
        case .remove(let items):
            return .items(items.map { item in
                if let refusal = HelperRules.checkRemove(item) ?? HelperRules.check(item, probe: probe(item.path)) {
                    return HelperItemResult(path: item.path, outcome: refusal.reason == HelperReason.vanished ? .vanished : .refused, reason: refusal.reason)
                }
                let freed = world.remove(item.path)
                return HelperItemResult(path: item.path, outcome: .done, freedBytes: freed)
            })
        case .list(let directory):
            if let refusal = HelperRules.checkList(directory: directory) { return .refused(reason: refusal.reason) }
            let entries = world.children(of: directory).filter { !$0.name.hasPrefix(".") && $0.kind != .symlink }.map { child in
                HelperEntry(name: child.name, isDirectory: child.isContainer, allocatedBytes: world.size(of: child.path)?.bytes ?? child.bytes,
                            modifiedAt: child.modified, ownerUID: child.ownerUID, inode: child.inode, isRestricted: false)
            }
            return .entries(entries)
        case .restore(let item, let trashedPath, let uid, let trashPath):
            if let refusal = HelperRules.checkRestore(item, trashedPath: trashedPath, ownerUID: uid, trashPath: trashPath) {
                return .refused(reason: refusal.reason)
            }
            if let refusal = trashRefusal(trashPath, uid: uid) { return refusal }
            let parent = (item.path as NSString).deletingLastPathComponent
            if let refusal = HelperRules.checkRestore(item, trashed: probe(trashedPath), original: probe(item.path), parent: probe(parent)) {
                return .items([HelperItemResult(path: item.path, outcome: refusal.reason == HelperReason.vanished ? .vanished : .refused, reason: refusal.reason)])
            }
            // Like the daemon in the one way the fake tree can show: a single file of root's folders goes back only
            // while root still owns it. The fake world has no modes, link counts or job programs, so the daemon's
            // other refusals (writable by others, a second name, the job's program) are covered by HelperRestoreTests.
            if HelperRules.singleFileKinds.contains(item.kind), world.item(at: trashedPath)?.ownerUID != 0 {
                return .items([HelperItemResult(path: item.path, outcome: .refused, reason: HelperReason.notRoots)])
            }
            world.move(trashedPath, to: item.path)
            return .items([HelperItemResult(path: item.path, outcome: .done)])
        }
    }

    /// The daemon wants a real folder that the requesting user owns. A Trash that does not exist yet is made by the
    /// fake world on the first move, as before.
    func trashRefusal(_ trashPath: String, uid: UInt32) -> HelperReply.Outcome? {
        guard let trash = world.item(at: trashPath) else { return nil }
        return trash.isContainer && trash.kind != .symlink && trash.ownerUID == uid ? nil : .refused(reason: HelperReason.notTheUsersTrash)
    }

    func probe(_ path: String) -> HelperRules.Probe {
        guard let item = world.item(at: path) else { return HelperRules.Probe(exists: false) }
        return HelperRules.Probe(exists: true, isSymlink: item.kind == .symlink, isDirectory: item.isContainer, inode: item.inode,
                                 ownerUID: item.ownerUID, isRestricted: false)
    }
}

public struct FakePurgeableRecovery: PurgeableRecovering {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    public var isAvailable: Bool { !world.has(.purgeableRecoveryUnavailable) }

    public func estimate(volumePath: String) async -> ByteCount? {
        guard isAvailable else { return nil }
        return world.purgeableBytes(onVolumeAt: volumePath)
    }

    public func recover(volumePath: String, requestedBytes: ByteCount) -> AsyncStream<PurgeableRecoveryProgress> {
        let world = world
        return FakeStream.make(world: world, timing: timing) { out in
            let total = min(requestedBytes, world.purgeableBytes(onVolumeAt: volumePath))
            var recovered: ByteCount = 0
            for fraction in [0.3, 0.7, 1.0] {
                let target = ByteCount(Double(total) * fraction)
                world.shrinkPurgeable(onVolumeAt: volumePath, by: target - recovered)
                recovered = target
                try await out.emit(PurgeableRecoveryProgress(recoveredBytes: recovered, finished: fraction == 1.0), pause: 1)
            }
        }
    }
}
