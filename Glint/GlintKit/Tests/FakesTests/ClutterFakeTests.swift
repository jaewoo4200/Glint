import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Fake clutter: similar images and unfinished downloads")
struct ClutterFakeTests {
    private let home = SampleData.standard.home

    private func result(_ world: FakeWorld, findSimilar: Bool = true) -> ClutterResult {
        FakeClutterScanner(world: world).result(for: ClutterRequest(roots: [.clutter(.home), .clutter(.downloads)],
                                                                    ignore: world.ignoreMatcher, findSimilarImages: findSimilar))
    }

    @Test func theSampleHoldsTwoSimilarGroupsWithTheLargestPictureFirst() {
        let found = result(FakeWorld())
        #expect(found.similarGroups.count == 2)
        let trip = found.similarGroups.first { $0.files.count == 3 }
        #expect(trip?.files == [home + "/Pictures/여행 2026/IMG_5012.HEIC", home + "/Pictures/여행 2026/IMG_5012 편집본.jpg",
                                home + "/Pictures/여행 2026/IMG_5012 작게.jpg"])
        #expect(trip?.maxDistance == 3)
        let recordings = found.similarGroups.first { $0.files.count == 2 }
        #expect(recordings?.keeper == home + "/Pictures/화면 기록/화면 기록 2026-10-02 오전 10.15.png")
        // The dataless take of the same photo is never fingerprinted, and an unrelated photo stays out.
        let grouped = Set(found.similarGroups.flatMap(\.files))
        #expect(!grouped.contains(home + "/Pictures/여행 2026/IMG_4999.HEIC"))
        #expect(!grouped.contains(home + "/Pictures/여행 2026/IMG_5020.HEIC"))
        #expect(found.files.filter { $0.kinds.contains(.similarImage) }.allSatisfy { $0.similarGroup != nil })
    }

    @Test func theSampleHoldsOneUnfinishedDownloadPerBrowserKind() {
        let found = result(FakeWorld())
        let byName = Dictionary(uniqueKeysWithValues: found.incompleteDownloads.map { ($0.candidate.name, $0.download) })
        #expect(byName.count == 3)
        let chrome = byName["ubuntu-25.10-desktop-arm64.iso.crdownload"] ?? nil
        #expect(chrome?.browser == .chrome && chrome?.isConfirmedByBrowser == true && chrome?.totalBytes == 3_200_000_000)
        #expect(chrome?.isLikelyActive == true)                          // Chrome runs in the sample
        let firefox = byName["dataset-2026.tar.gz.part"] ?? nil
        #expect(firefox?.browser == .firefox && firefox?.isLikelyActive == false && firefox?.totalBytes == nil)
        let safari = byName["Xcode_26.2.xip.download"] ?? nil
        #expect(safari?.browser == .safari && safari?.isLikelyActive == true && safari?.isConfirmedByBrowser == false)
    }

    @Test func quittingTheBrowserLetsAnOldPartialDownloadGo() {
        let world = FakeWorld()
        world.quit(bundleID: "com.google.Chrome")
        world.advance(by: .seconds(3_600))
        let chrome = result(world).incompleteDownloads.first { $0.candidate.name.hasSuffix(".crdownload") }
        #expect(chrome?.download?.isLikelyActive == false)
    }

    @Test func listingSimilarImagesAndUnfinishedDownloadsLeavesTheFoundTotalsAlone() {
        let world = FakeWorld()
        let with = result(world)
        let without = result(world, findSimilar: false)
        #expect(with.foundBytes == without.foundBytes)
        #expect(with.foundCount == without.foundCount)
        #expect(without.similarGroups.isEmpty)
        let partOnly = with.files.first { $0.candidate.name == "dataset-2026.tar.gz.part" }
        #expect(partOnly?.kinds == [.large, .download, .incompleteDownload])
    }

    @Test func theComparingStageCountsThePicturesFingerprintedSoFar() async {
        // Arrange
        let scanner = FakeClutterScanner(world: FakeWorld(), timing: .instant)
        var comparing: [ClutterProgress] = []
        var done: ClutterProgress?
        // Act
        for await event in scanner.scan(ClutterRequest(roots: [.clutter(.home)], ignore: .empty())) {
            guard case .progress(let p) = event else { continue }
            if p.phase == .comparingImages { comparing.append(p) }
            if p.phase == .done { done = p }
        }
        // Assert
        let last = comparing.last
        #expect((last?.imageCandidates ?? 0) > 0)
        #expect(last?.imagesCompared == last?.imageCandidates)
        #expect(comparing.map(\.imagesCompared) == comparing.map(\.imagesCompared).sorted())
        #expect(done?.imagesCompared == done?.imageCandidates)
    }

    @Test func theComparingStageReportsOnlyThePicturesItCompares() async throws {
        // Arrange: a limit below the sample's picture count, so some pictures are never compared
        let limit = 2
        let scanner = FakeClutterScanner(world: FakeWorld(), timing: .instant)
        let request = ClutterRequest(roots: [.clutter(.home)], ignore: .empty(), similarImageLimit: limit)
        var comparing: [ClutterProgress] = []
        var result: ClutterResult?
        // Act
        for await event in scanner.scan(request) {
            switch event {
            case .progress(let p) where p.phase == .comparingImages: comparing.append(p)
            case .finished(let finished): result = finished
            default: break
            }
        }
        // Assert: the total is the compared set (as the live scanner reports it), not every picture found
        #expect(try #require(result).similarImagesNotCompared > 0)
        #expect(comparing.map(\.imageCandidates) == Array(repeating: limit, count: limit))
        #expect(comparing.map(\.imagesCompared) == Array(1...limit))
    }
}
