import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// The 2026-11-14 Cleanup categories on the store and the sheet: iCloud 휴지통 (irreversible, every device), Electron
/// app caches, the Time Machine snapshot tool rows (a date instead of a size, no Finder) and device backups grouped by
/// device. None of them is ever preselected, and a saved scan scope keeps the new default-off ones off.
@Suite struct CleanupNewCategoryTests {
    private let icloud = GlintJunkCatalog.icloudTrashID
    private let snapshots = GlintJunkCatalog.localSnapshotsID
    private let electron = GlintJunkCatalog.electronCachesID

    private func makeStore(_ defaults: UserDefaults, world: FakeWorld = FakeWorld(sample: .standard)) -> CleanupStore {
        CleanupStore(services: .fake(timing: .instant, world: world), defaults: defaults)
    }

    /// A store with every catalog category switched on, scanned over the sample Mac.
    private func scannedWithEverything(includeTrash: Bool = false,
                                       world: FakeWorld = FakeWorld(sample: .standard)) async -> CleanupStore {
        let store = makeStore(TestDefaults.advanced("cleanupnew"), world: world)
        store.disabledCategories = []
        store.includeTrashInRecommended = includeTrash
        store.startScan()
        await store.awaitTask()
        return store
    }

    // MARK: Scan scope

    @Test func aScopeSavedBeforeTheNewCategoriesKeepsTheDefaultOffOnesOff() {
        // Arrange: a scope saved by an earlier build (no record of which categories it knew).
        let defaults = TestDefaults.advanced("cleanupnew")
        defaults.set(["brokenPreferences"], forKey: PrefKey.disabledCleanupCategories.rawValue)

        // Act
        let disabled = makeStore(defaults).disabledCategories

        // Assert: the saved choice holds, the new default-off categories are off, the default-on one is on.
        #expect(disabled.contains("brokenPreferences"))
        #expect(disabled.contains(icloud))
        #expect(disabled.contains(snapshots))
        #expect(!disabled.contains(electron))
        #expect(!disabled.contains("userCaches"))
    }

    @Test func aNewCategoryTheUserSwitchedOnStaysOn() {
        let defaults = TestDefaults.advanced("cleanupnew")
        defaults.set(["brokenPreferences"], forKey: PrefKey.disabledCleanupCategories.rawValue)
        let store = makeStore(defaults)

        store.disabledCategories.remove(icloud)

        let again = makeStore(defaults).disabledCategories
        #expect(!again.contains(icloud))
        #expect(again.contains(snapshots))
        #expect(again.contains("brokenPreferences"))
    }

    @Test func settingsReadsTheSameScopeAsCleanup() {
        let defaults = TestDefaults.advanced("cleanupnew")
        defaults.set(["brokenPreferences"], forKey: PrefKey.disabledCleanupCategories.rawValue)
        let services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))

        let settings = SettingsStore(services: services, defaults: defaults)

        #expect(!settings.isEnabled(icloud))
        #expect(!settings.isEnabled(snapshots))
        #expect(settings.isEnabled(electron))
        #expect(settings.disabledCategories == makeStore(defaults).disabledCategories)
        // Switched on in Settings, Cleanup sees it on too.
        settings.setEnabled(snapshots, true)
        #expect(!makeStore(defaults).disabledCategories.contains(snapshots))
        #expect(!SettingsStore(services: services, defaults: defaults).disabledCategories.contains(snapshots))
    }

    @Test func nothingSavedMeansTheCatalogDefaults() {
        let disabled = makeStore(TestDefaults.advanced("cleanupnew")).disabledCategories
        #expect(disabled == Set(GlintJunkCatalog.catalog.filter { !$0.enabledByDefault }.map(\.id)))
    }

    // MARK: Never preselected

    @Test func theNewCategoriesAreNeverPreselectedEvenWithTheTrashInRecommendations() async {
        let store = await scannedWithEverything(includeTrash: true)

        for id in [icloud, snapshots, electron] {
            #expect(!store.items(in: id).isEmpty, "\(id) found nothing in the sample")
            #expect(store.items(in: id).allSatisfy { !store.isSelected($0) && !$0.isSmartSelected })
            #expect(store.row(id)?.selection == SelectionState.none)
        }
        #expect(store.subtitle(for: try! #require(store.row(icloud))) == "자동 선택 안 함")
    }

    // MARK: Confirmation sheet

    @Test func emptyingTheICloudTrashIsIrreversibleAndSaysEveryDeviceLosesIt() async throws {
        let store = await scannedWithEverything()
        store.selectAll(false)
        store.setCategory(icloud, selected: true)
        let trash = Set(store.categories(inGroup: GlintJunkCatalog.Group.trash).map(\.id))

        let summary = store.summary(of: await store.plan())

        #expect(summary.categories.map(\.id) == [icloud])
        #expect(summary.trashCount == 0)
        #expect(CleanupConfirmSheet.isDestructive(summary, trashGroup: trash))
        let message = CleanupConfirmSheet.message(summary, trashGroup: trash)
        #expect(message.contains(CleanupCopy.icloudTrashWarning))
        #expect(CleanupCopy.icloudTrashWarning == "iCloud 휴지통을 비우면 모든 기기에서 지워져요.")
        #expect(CleanupConfirmSheet.confirmTitle(summary, trashGroup: trash).hasPrefix("휴지통 비우고 정리"))
    }

    @Test func aPlanWithoutTheICloudTrashNeverWarnsAboutOtherDevices() async {
        let store = await scannedWithEverything()
        let trash = Set(store.categories(inGroup: GlintJunkCatalog.Group.trash).map(\.id))
        store.selectAll(false)
        store.setCategory("userTrash", selected: true)

        let summary = store.summary(of: await store.plan())

        #expect(!CleanupConfirmSheet.message(summary, trashGroup: trash).contains(CleanupCopy.icloudTrashWarning))
        #expect(CleanupConfirmSheet.isDestructive(summary, trashGroup: trash))
    }

    @Test func deletingSnapshotsIsIrreversibleAndNeverSpeaksOfZeroBytes() async {
        let store = await scannedWithEverything()
        let trash = Set(store.categories(inGroup: GlintJunkCatalog.Group.trash).map(\.id))
        store.selectAll(false)
        store.setCategory(snapshots, selected: true)

        let summary = store.summary(of: await store.plan())
        let message = CleanupConfirmSheet.message(summary, trashGroup: trash)

        #expect(summary.itemCount == 2)
        #expect(CleanupConfirmSheet.isDestructive(summary, trashGroup: trash))
        #expect(message.contains("로컬 스냅샷 2개를 지워요"))
        #expect(message.contains("되돌릴 수 없어요"))
        #expect(!message.contains(CleanupFormat.bytes(0)))
        #expect(CleanupConfirmSheet.confirmTitle(summary, trashGroup: trash) == "스냅샷 삭제하고 정리")
    }

    @Test func cachesAloneStayAPlainConfirm() async {
        let store = await scannedWithEverything()
        let trash = Set(store.categories(inGroup: GlintJunkCatalog.Group.trash).map(\.id))
        store.selectAll(false)
        store.setCategory(electron, selected: true)

        let summary = store.summary(of: await store.plan())

        #expect(CleanupConfirmSheet.isDestructive(summary, trashGroup: trash))
        #expect(CleanupConfirmSheet.message(summary, trashGroup: trash).contains("앱이 필요할 때 다시 만드는"))
    }

    // MARK: Tool rows

    @Test func snapshotRowsShowTheirDateInsteadOfASize() async throws {
        let store = await scannedWithEverything()

        let rows = store.tableRows(in: snapshots)

        #expect(rows.count == 2)
        for row in rows {
            let date = try #require(row.item.modifiedAt)
            #expect(row.sizeText == CleanupFormat.shortDate(date))
            #expect(row.sizeText != CleanupFormat.bytes(0))
            #expect(row.name == "스냅샷 " + CleanupFormat.dateTime(date))
            #expect(!row.path.hasPrefix("/"))
            #expect(row.isToolRow)
        }
        // Newest first, as the engine lists them.
        #expect(rows.map(\.item.modifiedAt) == rows.map(\.item.modifiedAt).sorted { ($0 ?? .distantPast) > ($1 ?? .distantPast) })
        // A file row keeps its size.
        let cache = try #require(store.tableRows(in: "userCaches").first)
        #expect(cache.sizeText == CleanupFormat.bytes(cache.item.allocatedBytes))
        #expect(!cache.isToolRow)
    }

    @Test func aSnapshotListingThatFailedSaysSoInsteadOfLookingEmpty() async throws {
        // Arrange: tmutil cannot list the snapshots.
        let world = FakeWorld(sample: .standard, failures: [.toolFails])

        // Act
        let store = await scannedWithEverything(world: world)

        // Assert: the row stays listed with the reason and is not counted as an empty category.
        let row = try #require(store.row(snapshots))
        #expect(row.itemCount == 0 && row.result?.access == .unreadable)
        #expect(row.isBlocked)
        #expect(store.visibleRows.contains { $0.id == snapshots })
        #expect(store.subtitle(for: row) == "목록을 읽지 못했어요")
    }

    @Test func reversingTheSizeColumnReversesTheSnapshotRowsToo() async throws {
        // Arrange: every snapshot row is 0 bytes, so the size column orders them by their date.
        let store = await scannedWithEverything()
        store.sortKey = .size

        // Act
        store.sortAscending = false
        let descending = store.visibleItems(in: snapshots).map(\.modifiedAt)
        store.sortAscending = true
        let ascending = store.visibleItems(in: snapshots).map(\.modifiedAt)

        // Assert
        #expect(descending.count == 2 && Set(descending).count == 2)
        #expect(descending == descending.sorted { ($0 ?? .distantPast) > ($1 ?? .distantPast) })
        #expect(ascending == descending.reversed())
    }

    @Test func toolRowsOfferNoFinderAndNoQuickLook() async {
        let world = FakeWorld(sample: .standard)
        let store = await scannedWithEverything(world: world)
        let rows = store.items(in: snapshots)
        let cache = store.items(in: "userCaches").prefix(1)

        #expect(rows.allSatisfy { !store.canReveal($0) })
        #expect(cache.allSatisfy(store.canReveal))
        await store.revealInFinder(rows)
        await store.quickLook(rows)
        #expect(!world.calls.contains { if case .revealInFinder = $0 { true } else if case .quickLook = $0 { true } else { false } })
        // Mixed: only the file is revealed.
        await store.revealInFinder(rows + cache)
        #expect(world.calls.contains(.revealInFinder(cache.map { URL(filePath: $0.candidate.path) })))
    }

    @Test func aDoneRowNamesASnapshotByItsDate() async throws {
        let store = await scannedWithEverything()
        let item = try #require(store.items(in: snapshots).first)
        let date = try #require(item.modifiedAt)
        let result = DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path,
                                        method: item.candidate.preferredDisposal, outcome: .failed, freedBytes: 0, failure: nil)

        #expect(store.displayName(of: result) == "스냅샷 " + CleanupFormat.dateTime(date))
    }

    // MARK: Device backups

    @Test func backupsAreGroupedByDevice() async throws {
        let store = await scannedWithEverything()

        let sections = try #require(store.tableSections(in: "iosBackups"))

        #expect(sections.count == 1)
        let section = try #require(sections.first)
        #expect(section.title == "재우의 iPhone")
        let item = try #require(store.items(in: "iosBackups").first)
        let last = try #require(item.deviceBackup?.lastBackupDate)
        #expect(section.detail == "마지막 백업 \(CleanupFormat.date(last)) · 백업 1개 · \(CleanupFormat.bytes(item.allocatedBytes))")
        #expect(section.rows.map(\.id) == [item.id])
        // A category without device facts stays one plain table.
        #expect(store.tableSections(in: "userCaches") == nil)
    }

    @Test func sectionsKeepTheTableOrderAndPutUnknownBackupsLast() async throws {
        let store = await scannedWithEverything()
        let base = try #require(store.items(in: "iosBackups").first)
        func backup(_ name: String, key: String?, device: String?, daysAgo: Double, bytes: ByteCount) -> JunkItem {
            var item = base
            item.candidate.id = base.id + "-" + name
            item.displayName = name
            item.allocatedBytes = bytes
            item.groupKey = key
            item.deviceBackup = key.map {
                DeviceBackupInfo(deviceName: device, productType: "iPad13,1",
                                 lastBackupDate: Date(timeIntervalSince1970: 1_800_000_000 - daysAgo * 86_400), deviceKey: $0)
            }
            return item
        }
        let ipadOld = backup("a", key: "IPAD", device: "거실 iPad", daysAgo: 90, bytes: 5)
        let phone = backup("b", key: "PHONE", device: nil, daysAgo: 3, bytes: 30)
        let unknown = backup("c", key: nil, device: nil, daysAgo: 0, bytes: 50)
        let ipadNew = backup("d", key: "IPAD", device: "거실 iPad", daysAgo: 10, bytes: 20)

        let sections = CleanupBackupSections.make([unknown, phone, ipadNew, ipadOld], checked: [phone.id])

        #expect(sections.map(\.title) == ["이름 없는 기기", "거실 iPad", "기기 정보를 읽지 못한 백업"])
        #expect(sections[1].rows.map(\.id) == [ipadNew.id, ipadOld.id])
        #expect(sections[1].detail.hasPrefix("마지막 백업 \(CleanupFormat.date(ipadNew.deviceBackup?.lastBackupDate))"))
        #expect(sections[1].detail.contains("백업 2개"))
        #expect(sections[2].detail == "백업 1개 · \(CleanupFormat.bytes(50))")
        #expect(sections[0].rows.first?.checked == true)
        #expect(sections.allSatisfy { !$0.accessibilityLabel.isEmpty })
    }

    // MARK: Copy

    @Test func aDatalessLeftoverIsExplainedAsICloudOnly() {
        let result = DisposalItemResult(id: "x", origin: .junk(category: icloud), path: "/x", method: .removePermanently, outcome: .partial, freedBytes: 0,
                                        failure: .partial(remainingEntries: 2, firstFailedPath: "/x/y", posixCode: EDEADLK))

        #expect(CleanupCopy.failureText(result) == "iCloud에만 있는 파일 2개는 그대로 두었어요")
    }

    @Test func everyNewCategoryHasItsOwnWords() {
        for id in [icloud, snapshots, electron] {
            #expect(CleanupCopy.categoryTitle(id) != id)
            #expect(CleanupCopy.categoryDescription(id).hasSuffix("요."))
            #expect(SettingsCatalogText.contents(id) != nil)
        }
        #expect(CleanupCopy.rebuiltByOwner.contains(electron))
        #expect(!CleanupCopy.categoryDescription(icloud).contains("항상"))
        #expect(CleanupCopy.categoryDescription(icloud).contains("모든 기기"))
    }
}
