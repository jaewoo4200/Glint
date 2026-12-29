import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// Review findings on the clutter store: arriving duplicate copies, the ignore list that fails to load, the bounded
/// thumbnail cache, and the compact tile caption.
@Suite struct ClutterReviewFixesTests {
    private func scanned(_ world: FakeWorld = FakeWorld(sample: .standard)) async -> ClutterStore {
        let store = ClutterStore(services: .fake(timing: .instant, world: world), defaults: TestDefaults.suite("clutter.fixes"))
        store.startScan()
        await store.awaitTask()
        return store
    }

    /// Marks the second member of the first duplicate group as a download its browser may still be writing.
    private func arrivingCopy(_ store: ClutterStore) throws -> (DuplicateGroup, LocationKey) {
        var result = try #require(store.result)
        let group = try #require(result.duplicateGroups.first { $0.files.count >= 2 })
        let copy = group.files[1]
        let index = try #require(result.files.firstIndex { $0.id == copy })
        result.files[index].download = IncompleteDownload(browser: .chrome, receivedBytes: 1, isLikelyActive: true)
        store.result = result
        return (try #require(store.duplicateGroups.first { $0.id == group.id }), copy)
    }

    @Test func selectingDuplicateCopiesSkipsACopyThatMayStillBeArriving() async throws {
        // Arrange
        let store = await scanned()
        let (group, copy) = try arrivingCopy(store)
        // Act
        store.selectDuplicateCopies(in: group)
        store.selectAllDuplicateCopies()
        // Assert
        #expect(!store.selected.contains(copy))
        #expect(!store.selected.isEmpty)
    }

    @Test func thePlanLeavesOutAnArrivingFileEvenWhenItIsSelected() async throws {
        // Arrange
        let store = await scanned()
        let (_, copy) = try arrivingCopy(store)
        let other = try #require(store.largeFiles.first { $0.id != copy && !store.isArriving($0) })
        store.selected = [copy, other.id]
        // Act
        let plan = await store.plan()
        // Assert
        #expect(plan.items.map(\.id) == [other.id])
    }

    @Test func anIgnoreListThatFailsToLoadIsReported() async throws {
        // Arrange
        let world = FakeWorld(sample: .standard, failures: .ignoreListUnavailable)
        // Act
        let store = await scanned(world)
        // Assert
        guard case .ignoreListUnavailable? = store.lastError else {
            Issue.record("expected .ignoreListUnavailable, got \(String(describing: store.lastError))")
            return
        }
        #expect(store.phase == .results)
        #expect(ClutterCopy.ignoreListNotice.hasSuffix("요"))
    }

    @Test func aScanWithAReadableIgnoreListHasNoError() async throws {
        let store = await scanned()
        #expect(store.lastError == nil)
    }

    @Test func theThumbnailCacheDropsTheLeastRecentlyUsedPictureAtItsLimit() throws {
        // Arrange
        var cache = ClutterThumbnailCache<Int>(capacity: 2)
        // Act
        cache.insert(1, for: "a")
        cache.insert(2, for: "b")
        _ = cache.value(for: "a")
        cache.insert(3, for: "c")
        // Assert
        #expect(cache.value(for: "a") == 1)
        #expect(cache.value(for: "b") == nil)
        #expect(cache.value(for: "c") == 3)
        #expect(cache.count == 2)
        #expect(ClutterStore.thumbnailCacheLimit > 0)
    }

    @Test func picturesThatCouldNotBeReadAreCountedForTheSimilarPanel() async throws {
        // Arrange
        let store = await scanned()
        var result = try #require(store.result)
        #expect(store.similarImagesUnreadable == 0)
        // Act
        result.similarImagesUnreadable = 3
        store.result = result
        // Assert
        #expect(store.similarImagesUnreadable == 3)
        #expect(ClutterCopy.unreadable(3).contains("3장") && ClutterCopy.unreadable(3).hasSuffix("요"))
    }

    @Test func aCompactTileCaptionDropsTheTrailingWords() {
        #expect(ClutterCopy.tileCaption(.old, largeThresholdMB: 100, oldMonths: 12, compact: false) == "12개월 넘게 안 씀")
        #expect(ClutterCopy.tileCaption(.old, largeThresholdMB: 100, oldMonths: 12, compact: true) == "12개월 넘게")
        #expect(ClutterCopy.tileCaption(.large, largeThresholdMB: 100, oldMonths: 12, compact: true) == "100 MB 이상")
        #expect(ClutterCopy.tileCaption(.duplicates, largeThresholdMB: 100, oldMonths: 12, compact: true) == "회수 가능")
    }
}
