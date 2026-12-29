import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite struct FakePrivilegedTests {
    @Test func registrationNeedsTheUsersApproval() async {
        let world = FakeWorld()
        let helper = FakePrivileged(world: world)
        #expect(await helper.status() == .notRegistered)
        #expect(await helper.register() == .requiresApproval)
        #expect(await helper.perform(.ping) == .failed(reason: "no reply from the helper", exitStatus: nil))
        world.approveHelper()
        #expect(await helper.status() == .enabled)
        #expect(await helper.perform(.ping) == .ok)
        #expect(await helper.unregister() == .notRegistered)
    }

    @Test func refusedApprovalKeepsItWaiting() async {
        let world = FakeWorld(failures: [.helperApprovalRefused])
        let helper = FakePrivileged(world: world)
        _ = await helper.register()
        world.approveHelper()
        #expect(await helper.status() == .requiresApproval)
    }

    @Test func commandsAreRecordedAndFailUnderTheSwitch() async {
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let helper = FakePrivileged(world: world)
        #expect(await helper.perform(.flushDNSCache) == .ok)
        #expect(await helper.perform(.reindexSpotlight(volumePath: "/")) == .ok)
        #expect(await helper.perform(.reindexSpotlight(volumePath: "/Volumes/X")) == .refused(reason: "only the start-up volume"))
        #expect(world.calls.contains(.helper(.flushDNSCache)))
        world.setFailures([.helperFails])
        #expect(await helper.perform(.flushDNSCache) == .failed(reason: "fake helper failure", exitStatus: 1))
        #expect(await helper.perform(.ping) == .ok)
    }

    @Test func trashAndRemoveFollowTheRulesOverTheFakeTree() async throws {
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let helper = FakePrivileged(world: world)
        let trash = world.sample.home + "/.Trash"
        let cache = "/Library/Caches/com.glint.fake-cache"
        world.insert(SampleItem(path: cache + "/a.bin", kind: .file, bytes: 50_000, modified: world.now, ownerUID: 0))
        let cacheInode = try #require(world.item(at: cache)?.inode)
        let removed = await helper.perform(.remove(items: [HelperPath(path: cache, kind: .systemCacheEntry, inode: cacheInode),
                                                           HelperPath(path: cache, kind: .systemCacheEntry, inode: cacheInode + 1)]))
        guard case .items(let results) = removed else { Issue.record("expected items"); return }
        #expect(results.map(\.outcome) == [.done, .vanished])
        #expect(results[0].freedBytes >= 50_000)
        #expect(world.item(at: cache) == nil)

        let app = "/Applications/FakeVendor.app"
        world.insert(SampleItem(path: app + "/Contents/Info.plist", kind: .file, bytes: 100, modified: world.now, ownerUID: 0))
        let appInode = try #require(world.item(at: app)?.inode)
        let trashed = await helper.perform(.trash(items: [HelperPath(path: app, kind: .appBundle, inode: appInode)],
                                                  ownerUID: world.sample.uid, trashPath: trash))
        guard case .items(let tr) = trashed else { Issue.record("expected items"); return }
        #expect(tr.first?.outcome == .done)
        #expect(tr.first?.trashedPath == trash + "/FakeVendor.app")
        #expect(world.item(at: trash + "/FakeVendor.app/Contents/Info.plist") != nil)
        #expect(await helper.perform(.trash(items: [], ownerUID: 0, trashPath: trash)) == .refused(reason: "not a user's Trash"))
    }

    @Test func restorePutsATrashedBundleBackAndNeverOverAnything() async throws {
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        let helper = FakePrivileged(world: world)
        let trash = world.sample.home + "/.Trash"
        let app = "/Applications/FakeVendor.app"
        world.insert(SampleItem(path: app + "/Contents/Info.plist", kind: .file, bytes: 100, modified: world.now, ownerUID: 0))
        let item = HelperPath(path: app, kind: .appBundle, inode: try #require(world.item(at: app)?.inode))
        _ = await helper.perform(.trash(items: [item], ownerUID: world.sample.uid, trashPath: trash))
        let restore = HelperRequest.restore(item: item, trashedPath: trash + "/FakeVendor.app", ownerUID: world.sample.uid, trashPath: trash)

        let first = await helper.perform(restore)
        let second = await helper.perform(restore)

        #expect(first == .items([HelperItemResult(path: app, outcome: .done)]))
        #expect(world.item(at: app + "/Contents/Info.plist") != nil)
        #expect(world.item(at: trash + "/FakeVendor.app") == nil)
        #expect(second == .items([HelperItemResult(path: app, outcome: .vanished, reason: "vanished")]))
        let outside = HelperRequest.restore(item: item, trashedPath: "/tmp/FakeVendor.app", ownerUID: world.sample.uid, trashPath: trash)
        #expect(await helper.perform(outside) == .refused(reason: "not in the user's Trash"))
    }

    @Test func listReadsTheRootsChildren() async {
        let world = FakeWorld()
        world.setHelperStatus(.enabled)
        world.insert(SampleItem(path: "/Library/Logs/FakeVendor/x.log", kind: .file, bytes: 2_000, modified: world.now, ownerUID: 0))
        let helper = FakePrivileged(world: world)
        guard case .entries(let entries) = await helper.perform(.list(directory: "/Library/Logs")) else { Issue.record("expected entries"); return }
        #expect(entries.contains { $0.name == "FakeVendor" && $0.isDirectory && $0.allocatedBytes >= 2_000 })
        #expect(await helper.perform(.list(directory: "/Users")) == .refused(reason: "not a listable root"))
    }
}

@Suite struct FakePurgeableRecoveryTests {
    @Test func recoveryShrinksThePurgeableSpaceAndTheUsageFollows() async throws {
        let world = FakeWorld()
        let recovery = FakePurgeableRecovery(world: world)
        let volume = try #require(world.sample.volumes.first { $0.isStartup })
        let before = world.usage(of: volume)
        #expect(recovery.isAvailable)
        #expect(await recovery.estimate(volumePath: volume.mount) == before.purgeable)
        #expect(before.purgeable > 0)
        var last: PurgeableRecoveryProgress?
        for await progress in recovery.recover(volumePath: volume.mount, requestedBytes: before.purgeable) { last = progress }
        #expect(last?.finished == true && last?.recoveredBytes == before.purgeable)
        let after = world.usage(of: volume)
        #expect(after.purgeable == 0)
        #expect(after.available == before.available + before.purgeable)
    }

    @Test func unavailableUnderTheSwitch() async {
        let world = FakeWorld(failures: [.purgeableRecoveryUnavailable])
        let recovery = FakePurgeableRecovery(world: world)
        #expect(!recovery.isAvailable)
        #expect(await recovery.estimate(volumePath: "/") == nil)
    }
}
