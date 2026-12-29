import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// 점검 with the 2026-11-14 Cleanup categories switched on: the snapshot tool rows stay out of its Cleanup areas (the
/// performance area handles snapshots), the tiles keep their numbers (nothing new is preselected), and a plan that
/// empties the iCloud trash says so.
@Suite struct CheckupNewCategoryTests {
    typealias Area = CheckupStore.Area
    private let snapshots = GlintJunkCatalog.localSnapshotsID
    private let icloud = GlintJunkCatalog.icloudTrashID

    private func harness(allCategories: Bool) async -> CheckupStoreTests.Harness {
        let h = CheckupStoreTests.Harness()
        if allCategories { h.cleanup.disabledCategories = [] }
        return await h.scanned()
    }

    @Test func snapshotRowsAreNoPartOfAnyCleanupArea() async {
        let h = await harness(allCategories: true)

        #expect(!h.cleanup.items(in: snapshots).isEmpty)
        for area in Area.allCases {
            #expect(!h.store.categoryRows(area).contains { $0.id == snapshots })
        }
    }

    @Test func aSnapshotPickedInCleanupIsNeverRunByCheckup() async {
        let h = await harness(allCategories: true)
        h.cleanup.setCategory(snapshots, selected: true)

        let plan = await h.store.plan()

        let planned = plan.cleanup?.items.map(\.candidate.origin) ?? []
        #expect(!planned.contains(.junk(category: snapshots)))
        #expect(!plan.isDestructive || plan.permanentCount > 0 || plan.emptiesTrash)
    }

    @Test func theNewCategoriesLeaveTheTileNumbersAsTheyWere() async {
        // Both harnesses share one defaults domain (named after the test): read the plain numbers first.
        let plain = await harness(allCategories: false)
        let areas = [Area.systemJunk, .devCaches, .trash]
        let before = areas.map { (plain.store.bytes($0), plain.store.count($0)) }
        let runnable = plain.store.runnableBytes

        let everything = await harness(allCategories: true)

        #expect(!everything.cleanup.items(in: icloud).isEmpty)
        for (index, area) in areas.enumerated() {
            #expect(everything.store.bytes(area) == before[index].0, "\(area)")
            #expect(everything.store.count(area) == before[index].1, "\(area)")
        }
        #expect(everything.store.runnableBytes == runnable)
    }

    @Test func aPlanThatEmptiesTheICloudTrashSaysEveryDeviceLosesIt() async {
        let h = await harness(allCategories: true)
        h.cleanup.setCategory(icloud, selected: true)

        let plan = await h.store.plan()

        #expect(plan.emptiesICloudTrash)
        #expect(plan.isDestructive)
        #expect(CheckupConfirmSheet.message(plan).contains(CleanupCopy.icloudTrashWarning))
    }

    @Test func aPlanWithoutTheICloudTrashNeverMentionsIt() async {
        let h = await harness(allCategories: true)

        let plan = await h.store.plan()

        #expect(!plan.emptiesICloudTrash)
        #expect(!CheckupConfirmSheet.message(plan).contains(CleanupCopy.icloudTrashWarning))
    }
}
