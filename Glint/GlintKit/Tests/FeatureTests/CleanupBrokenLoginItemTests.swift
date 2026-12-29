import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// 정리's broken classic login items over the sample Mac: the entry whose target is gone ("Old Launcher", no URL) is
/// one tool row (a name and where it pointed, no size), never preselected, confirmed as "등록만 해제", unregistered by
/// the run, recorded like the other tool rows, and gone from 성능's next scan of the same world.
@Suite struct CleanupBrokenLoginItemTests {
    private let category = GlintJunkCatalog.brokenLoginItemsID
    private static let oldLauncherID: UInt32 = 1_003

    private func scanned(world: FakeWorld) async -> CleanupStore {
        let store = CleanupStore(services: .fake(timing: .instant, world: world), defaults: TestDefaults.advanced("brokenlogin"))
        store.disabledCategories = []
        store.startScan()
        await store.awaitTask()
        return store
    }

    @Test func onlyTheEntryWhoseTargetIsGoneIsListedAndNothingIsPreselected() async throws {
        // Arrange
        let world = FakeWorld(sample: .standard)
        // Act
        let store = await scanned(world: world)
        // Assert
        let items = store.items(in: category)
        #expect(items.map(\.displayName) == ["Old Launcher"])
        let row = try #require(items.first)
        #expect(!row.isSmartSelected && !store.isSelected(row))
        #expect(row.allocatedBytes == 0 && !store.canReveal(row))
        #expect(CleanupCopy.isToolRow(row))
        #expect(CleanupCopy.loginItemTarget(row) == "가리키는 앱이 없어요")
        #expect(store.title(forCategory: category) != category)
        #expect(store.definition(category)?.group == store.definition(GlintJunkCatalog.brokenLaunchAgentsID)?.group)
    }

    @Test func theConfirmSaysOnlyTheRegistrationGoesAndNeverSpeaksOfBytes() async throws {
        let store = await scanned(world: FakeWorld(sample: .standard))
        let trash = Set(store.categories(inGroup: GlintJunkCatalog.Group.trash).map(\.id))
        store.selectAll(false)
        store.setCategory(category, selected: true)

        let summary = store.summary(of: await store.plan())
        let message = CleanupConfirmSheet.message(summary, trashGroup: trash)

        #expect(summary.itemCount == 1)
        #expect(message.contains("등록만 해제해요"))
        #expect(!message.contains(CleanupFormat.bytes(0)))
        #expect(!CleanupConfirmSheet.isDestructive(summary, trashGroup: trash))
        #expect(CleanupConfirmSheet.confirmTitle(summary, trashGroup: trash) == "등록 해제")
    }

    @Test func theRunUnregistersTheEntryAndPerformanceNoLongerListsIt() async throws {
        // Arrange
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world: world)
        store.selectAll(false)
        store.setCategory(category, selected: true)
        let plan = await store.plan()
        let before = await FakeLoginItems(world: world).scan()
        #expect(before.items.contains { $0.id.hasPrefix("classic:\(Self.oldLauncherID):") })
        // Act
        store.clean(plan)
        await store.awaitTask()
        // Assert
        #expect(!world.classicLoginItems.contains { $0.itemID == Self.oldLauncherID })
        #expect(world.classicLoginItems.count == 2)   // Figma and 카카오톡 point at installed apps: they stay
        let after = await FakeLoginItems(world: world).scan()
        #expect(!after.items.contains { $0.id.hasPrefix("classic:\(Self.oldLauncherID):") })
        #expect(world.calls.contains(.toolRun(.unregisterClassicLoginItem(itemID: Self.oldLauncherID, url: nil))))
    }

    @Test func theRunRecorderWritesTheRowsResultRecord() async throws {
        let store = await scanned(world: FakeWorld(sample: .standard))
        store.selectAll(false)
        store.setCategory(category, selected: true)
        let plan = await store.plan()
        let item = try #require(plan.items.first)
        let result = DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path, method: item.method,
                                        outcome: .removed, freedBytes: 0)

        let records = RecordingDisposal.toolRecords([result], of: plan, at: Date())

        #expect(records.count == 1)
        #expect(records.first?.method == .tool(.unregisterClassicLoginItem(itemID: Self.oldLauncherID, url: nil)))
        #expect(records.first?.phase == .result && records.first?.outcome == .removed)
    }

    @Test func settingsAndCheckupNameTheCategory() {
        #expect(SettingsCatalogText.contents(category) != nil)
        #expect(CleanupCopy.groupScopeParts(GlintJunkCatalog.Group.userJunk).contains { $0.categories.contains(category) })
    }
}
