import Foundation
import GlintCore
@testable import GlintFakes
import Testing

/// Track B sources in the sample world: Electron caches, iCloud trash, device backup metadata and snapshot rows.
@Suite("Cleanup sources in the fake world")
struct CleanupSourcesFakeTests {
    static let home = Fixture.sample.home

    @Test("Electron caches: Slack's three folders, only VS Code's GPUCache, nothing for Figma, none preselected")
    func electronCachesFollowTheLiveRules() throws {
        let world = FakeWorld()
        let result = Fixture.junk(world, categories: [GlintJunkCatalog.electronCachesID])
        let category = try Fixture.category(result, GlintJunkCatalog.electronCachesID)

        let support = Self.home + "/Library/Application Support/"
        #expect(Set(category.items.map(\.candidate.path)) == [support + "Slack/Cache", support + "Slack/Code Cache",
                                                              support + "Slack/GPUCache", support + "Code/GPUCache"])
        #expect(category.items.allSatisfy { !$0.isSmartSelected })
        let slack = try #require(category.items.first { $0.candidate.path == support + "Slack/Cache" })
        #expect(slack.uncheckedReason == .ownerRunning)   // Slack runs in the sample
        #expect(slack.allocatedBytes == 310_000_000)
    }

    @Test("iCloud trash: both items offered, the dataless one at 0 bytes with the iCloud-only line, and both plannable")
    func icloudTrashIsOfferedThroughTheNarrowException() async throws {
        let world = FakeWorld()
        let result = Fixture.junk(world, categories: [GlintJunkCatalog.icloudTrashID], includeTrash: true)
        let category = try Fixture.category(result, GlintJunkCatalog.icloudTrashID)

        #expect(category.items.count == 2)
        #expect(category.items.allSatisfy { !$0.isSmartSelected && $0.candidate.mustRemovePermanently })
        let cloudOnly = try #require(category.items.first { $0.isCloudOnly })
        #expect(cloudOnly.displayName == "오래된 사진" && cloudOnly.allocatedBytes == 0)
        #expect(cloudOnly.detail == GlintJunkCatalog.cloudOnlyDetail)
        #expect(category.totalBytes == 24_000_000)
        let plan = await FakeDisposal(world: world).plan(category.items.map(\.candidate), module: .cleanup,
                                                         settings: DisposalSettings(alwaysTrash: true))
        #expect(plan.items.count == 2 && plan.refused.isEmpty)
        #expect(plan.items.allSatisfy { $0.method == .removePermanently })
    }

    @Test("iCloud Drive itself stays view-only for 잡동사니 and 공간 지도")
    func iCloudDriveStaysViewOnlyElsewhere() throws {
        let world = FakeWorld()
        let policy = FakeSafetyPolicy(world: world)
        let home = try policy.makeRoot(.diskMapHome).get()
        let trashed = URL(filePath: Self.home + "/Library/Mobile Documents/com~apple~CloudDocs/.Trash/여행 계획.pages")

        for origin: CandidateOrigin in [.diskMap, .clutter(kind: "large"), .junk(category: GlintJunkCatalog.icloudTrashID)] {
            let admitted = policy.admit(trashed, root: home, origin: origin, disposal: .removePermanently, ignore: .empty())
            #expect(throws: Refusal.cloudSynced) { try admitted.get() }
        }
    }

    @Test("device backups carry the sample's Info.plist facts and a device key")
    func backupsCarryDeviceFacts() throws {
        let world = FakeWorld()
        let item = try #require(Fixture.junk(world, categories: ["iosBackups"]).categories.first?.items.first)

        #expect(item.detail == "재우의 iPhone")
        #expect(item.groupKey == "00008110-001A2B3C4D5E6F7A")
        #expect(item.deviceBackup?.productType == "iPhone16,1")
        #expect(item.allocatedBytes == 38_400_000_000)
    }

    @Test("local snapshots: one unselected dated row per listed snapshot, each disposed by its tmutil command")
    func snapshotsAreToolRows() async throws {
        let world = FakeWorld()
        let category = try Fixture.category(Fixture.junk(world, categories: [GlintJunkCatalog.localSnapshotsID]),
                                            GlintJunkCatalog.localSnapshotsID)

        #expect(category.items.map(\.candidate.preferredDisposal) == [
            .tool(.tmutilDeleteLocalSnapshot(date: "2026-10-22-071500")),
            .tool(.tmutilDeleteLocalSnapshot(date: "2026-10-21-093012")),
        ])
        #expect(category.items.allSatisfy { !$0.isSmartSelected && $0.allocatedBytes == 0 && $0.modifiedAt != nil })
        let plan = await FakeDisposal(world: world).plan(category.items.map(\.candidate), module: .cleanup,
                                                         settings: DisposalSettings())
        #expect(plan.items.count == 2)
    }

    @Test("a failing tool listing leaves the snapshot category empty with an issue")
    func failingSnapshotListingIsAnIssue() throws {
        let world = FakeWorld(failures: [.toolFails])
        let category = try Fixture.category(Fixture.junk(world, categories: [GlintJunkCatalog.localSnapshotsID]),
                                            GlintJunkCatalog.localSnapshotsID)

        #expect(category.items.isEmpty && category.issues.total > 0)
    }

    @Test("the new categories select nothing and the off-by-default ones stay off")
    func newCategoriesNeverPreselect() {
        let result = Fixture.junk(FakeWorld(), includeTrash: true)
        let ids: Set<String> = [GlintJunkCatalog.electronCachesID, GlintJunkCatalog.icloudTrashID, GlintJunkCatalog.localSnapshotsID]

        #expect(result.categories.filter { ids.contains($0.id) }.allSatisfy { $0.smartSelectedBytes == 0 })
        let offByDefault = Set(GlintJunkCatalog.catalog.filter { !$0.enabledByDefault }.map(\.id))
        #expect(offByDefault.isSuperset(of: [GlintJunkCatalog.icloudTrashID, GlintJunkCatalog.localSnapshotsID]))
    }
}
