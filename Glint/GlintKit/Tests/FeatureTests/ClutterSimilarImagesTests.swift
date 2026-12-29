import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// The 유사 이미지 tab over the fake world: the engine's groups as listed, the keeper rule, changing the keeper, and
/// the numbers that must not move (found total, sidebar badge, 점검 tile, last-scans).
@Suite struct ClutterSimilarImagesTests {
    private let home = SampleData.standard.home

    private func scanned(_ world: FakeWorld = FakeWorld(sample: .standard)) async -> ClutterStore {
        let store = ClutterStore(services: .fake(timing: .instant, world: world), defaults: TestDefaults.suite("clutter.similar"))
        store.startScan()
        await store.awaitTask()
        return store
    }

    private func tripGroup(_ store: ClutterStore) throws -> SimilarImageGroup {
        try #require(store.similarGroups.first { $0.files.count == 3 })
    }

    @Test func theSimilarTabListsTheEnginesGroupsAndSelectsNothing() async throws {
        let store = await scanned()
        let result = try #require(store.result)

        #expect(ClutterStore.Tab.allCases == [.large, .old, .duplicates, .similar, .downloads])
        #expect(store.count(for: .similar) == 2)
        #expect(store.similarCopyCount == 3)
        #expect(store.similarMemberCount == 5)
        #expect(store.files(for: .similar).count == 5)
        #expect(store.bytes(for: .similar) == result.similarReclaimableBytes)
        #expect(store.bytes(for: .similar) == 2_900_000 + 640_000 + 1_850_000)
        #expect(store.selected.isEmpty)
        let trip = try tripGroup(store)
        let keeper = try #require(store.files(in: trip).first)
        #expect(keeper.candidate.name == "IMG_5012.HEIC")
        #expect(store.isSimilarKeeper(keeper))
        #expect(store.dimensions(of: keeper) == ImageDimensions(width: 4032, height: 3024))
        #expect(store.similarImagesNotCompared == 0)
    }

    @Test func pickingCopiesLeavesTheKeeperAndNeverMovesTheFoundTotals() async throws {
        let world = FakeWorld(sample: .standard)
        let model = AppModel(services: .fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.suite("clutter.similar.model"))
        let store = model.clutter
        store.startScan()
        await store.awaitTask()
        let found = try #require(store.result?.foundBytes)
        let badge = model.badge(for: .clutter)
        let tile = model.checkup.bytes(.clutter)
        let lastScan = try #require(await model.services.lastScans.load().first { $0.module == .clutter })
        let trip = try tripGroup(store)

        store.selectSimilarCopies(in: trip)

        #expect(store.selectedCount(in: .similar) == 2)
        #expect(!store.selected.contains(trip.files[0]))
        #expect(store.similarCopiesSelected(in: trip))
        #expect(store.selectedBytes(in: .similar) == 2_900_000 + 640_000)
        #expect(store.selectedBytes == 2_900_000 + 640_000)
        #expect(store.result?.foundBytes == found)
        #expect(model.badge(for: .clutter) == badge)
        #expect(model.checkup.bytes(.clutter) == tile)
        #expect(try await model.services.lastScans.load().first { $0.module == .clutter } == lastScan)
        #expect(store.selectedBytes <= store.listedBytes)
    }

    @Test func aGroupAlwaysKeepsOnePhoto() async throws {
        let store = await scanned()
        let recordings = try #require(store.similarGroups.first { $0.files.count == 2 })
        let files = store.files(in: recordings)
        let keeper = try #require(files.first)
        let copy = try #require(files.last)

        store.setSelected(copy, true)
        store.setSelected(keeper, true)

        #expect(store.isSelected(copy))
        #expect(!store.isSelected(keeper) && !store.canSelect(keeper))
        #expect(ClutterCopy.lockedReason(lastCopy: true, cloud: false) == ClutterCopy.lastCopyReason)
        // Clearing the copy frees the keeper again.
        store.setSelected(copy, false)
        #expect(store.canSelect(keeper))
    }

    @Test func keepingAnotherPhotoReordersTheGroupAndSelectsTheRest() async throws {
        let store = await scanned()
        let trip = try tripGroup(store)
        let chosen = try #require(store.files(in: trip).last)
        let before = store.result?.files.count

        store.keepSimilar(chosen)

        let updated = try #require(store.similarGroup(of: chosen))
        #expect(updated.files.first == chosen.id)
        #expect(store.isSimilarKeeper(chosen))
        #expect(!store.isSelected(chosen) && !store.canSelect(chosen))
        #expect(store.similarCopiesSelected(in: updated))
        #expect(updated.reclaimableBytes == 4_200_000 + 2_900_000)
        #expect(store.bytes(for: .similar) == 4_200_000 + 2_900_000 + 1_850_000)
        #expect(store.result?.files.count == before && store.report == nil)
        let plan = await store.plan()
        #expect(!plan.items.contains { $0.id == chosen.id })
        #expect(plan.items.count == 2)
    }

    @Test func theHeaderBoxActsOnTheGroupsOnScreen() async throws {
        let store = await scanned()
        store.searchText = "화면 기록"
        #expect(store.visibleSimilarGroups.count == 1)
        #expect(store.visibleFiles(.similar).count == 2)

        store.selectAllSimilarCopies()

        #expect(store.selectedCount(in: .similar) == 1)
        #expect(store.allSimilarCopiesSelected)
        store.searchText = ""
        #expect(!store.allSimilarCopiesSelected)
        store.searchText = "화면 기록"
        store.clearSimilarSelection()
        #expect(store.selected.isEmpty)
        store.searchText = "zzz"
        #expect(store.visibleSimilarGroups.isEmpty)
    }

    @Test func movingACopyDissolvesAGroupLeftWithOnePhoto() async throws {
        let store = await scanned()
        let recordings = try #require(store.similarGroups.first { $0.files.count == 2 })
        let keeper = try #require(store.files(in: recordings).first)
        let copy = try #require(store.files(in: recordings).last)
        store.setSelected(copy, true)

        let plan = await store.plan()
        store.remove(plan)
        await store.awaitTask()

        #expect(store.phase == .done)
        #expect(store.doneLines.map(\.kind) == [.similarImage])
        #expect(store.doneLines.first?.bytes == copy.candidate.allocatedBytes)
        #expect(store.movedResults(of: .similarImage).count == 1)
        #expect(store.similarGroups.count == 1)
        // The keeper was only a similar image: with its group gone it leaves the result.
        #expect(store.file(keeper.id) == nil)
        #expect(store.result?.files.contains { $0.similarGroup == recordings.id } == false)
        #expect(ClutterStore.primaryKind(copy) == .similarImage)
    }

    @Test func ignoringAPhotoTakesItOutOfItsGroup() async throws {
        let store = await scanned()
        let trip = try tripGroup(store)
        let copy = try #require(store.files(in: trip).last)

        #expect(await store.ignore([copy]))

        let keeper = try #require(store.file(trip.files[0]))
        let updated = try #require(store.similarGroup(of: keeper))
        #expect(updated.files.count == 2 && !updated.files.contains(copy.id))
        #expect(store.similarCopyCount == 2)
    }

    @Test func thumbnailsComeFromTheServiceAndAreKept() async throws {
        let store = await scanned()
        let keeper = try #require(store.files(for: .similar).first)

        let first = await store.thumbnail(for: keeper)
        let again = await store.thumbnail(for: keeper)

        let image = try #require(first)
        #expect(max(image.pixelWidth, image.pixelHeight) <= ClutterStore.thumbnailPixels)
        #expect(again?.image === first?.image)
        let notAPicture = try #require(store.files(for: .downloads).first)
        #expect(await store.thumbnail(for: notAPicture) == nil)
    }

    @Test func similarOnlyRowsCountInTheReviewTotalOnce() async throws {
        let store = await scanned()
        let result = try #require(store.result)
        let similarOnly = result.files.filter { $0.kinds == [.similarImage] }
        #expect(similarOnly.count == 5)
        var noPictures = SampleData.standard
        noPictures.imageFingerprints = [:]
        let without = await scanned(FakeWorld(sample: noPictures))
        let similarBytes = similarOnly.reduce(ByteCount(0)) { $0 + $1.candidate.allocatedBytes }

        #expect(without.similarGroups.isEmpty)
        #expect(store.listedBytes == without.listedBytes + similarBytes)
        #expect(result.foundBytes == without.result?.foundBytes)
    }
}
