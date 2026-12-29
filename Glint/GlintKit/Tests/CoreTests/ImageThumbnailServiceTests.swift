import Foundation
@testable import GlintCore
import Testing
import UniformTypeIdentifiers

/// The live thumbnails of the similar-images review: the scanned file only, oriented, bounded.
@Suite struct ImageThumbnailServiceTests {
    private func scannedPicture(_ fx: Fixture, _ relative: String, width: Int, height: Int,
                                orientation: Int? = nil) async throws -> ClutterFile {
        let image = try ImageFixtures.render(.circles, width: width, height: height)
        let stored = orientation == 6 ? try ImageFixtures.storedForOrientation6(image) : image
        try ImageFixtures.write(stored, to: fx.root.appending(path: relative), type: .png, orientation: orientation)
        let request = ClutterRequest(largeThreshold: 1, oldMinimumBytes: 1_000_000_000, findDuplicates: false,
                                     ignore: .empty(), findSimilarImages: false)
        var result: ClutterResult?
        for await event in ClutterScanner(policy: SafetyPolicy(environment: fx.environment())).scan(request) {
            if case .finished(let value) = event { result = value }
        }
        let name = (relative as NSString).lastPathComponent
        return try #require(result?.files.first { $0.candidate.name == name })
    }

    @Test func aScannedPictureGivesAnOrientedThumbnailWithinTheSize() async throws {
        let fx = try Fixture()
        let file = try await scannedPicture(fx, "home/Pictures/wide.png", width: 640, height: 480)
        let turned = try await scannedPicture(fx, "home/Pictures/turned.png", width: 480, height: 640, orientation: 6)

        let thumb = try #require(await ImageThumbnailService().thumbnail(for: file.candidate, maxPixelSize: 160))
        let upright = try #require(await ImageThumbnailService().thumbnail(for: turned.candidate, maxPixelSize: 160))

        #expect(thumb.pixelWidth == 160 && thumb.pixelHeight == 120)
        // Stored landscape with orientation 6: shown (and thumbnailed) portrait.
        #expect(upright.pixelWidth < upright.pixelHeight && max(upright.pixelWidth, upright.pixelHeight) == 160)
    }

    @Test func aFileChangedOrReplacedSinceTheScanHasNoThumbnail() async throws {
        let fx = try Fixture()
        let file = try await scannedPicture(fx, "home/Pictures/a.png", width: 320, height: 240)
        let url = fx.root.appending(path: "home/Pictures/a.png")
        try FileManager.default.removeItem(at: url)
        try ImageFixtures.write(ImageFixtures.render(.stripes, width: 320, height: 240), to: url)

        let thumb = await ImageThumbnailService().thumbnail(for: file.candidate, maxPixelSize: 160)

        #expect(thumb == nil)
    }

    @Test func aSymlinkInPlaceOfThePictureIsNotFollowed() async throws {
        let fx = try Fixture()
        let file = try await scannedPicture(fx, "home/Pictures/b.png", width: 320, height: 240)
        let url = fx.root.appending(path: "home/Pictures/b.png")
        let moved = fx.root.appending(path: "home/b-moved.png")
        try FileManager.default.moveItem(at: url, to: moved)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: moved)

        let thumb = await ImageThumbnailService().thumbnail(for: file.candidate, maxPixelSize: 160)

        #expect(thumb == nil)
    }

    @Test func dataThatIsNotAPictureGivesNothing() throws {
        let fx = try Fixture()
        let url = try ImageFixtures.write(ImageFixtures.render(.circles, width: 64, height: 64),
                                          to: fx.root.appending(path: "square.png"))
        let data = try Data(contentsOf: url)

        #expect(ImageThumbnailService.thumbnail(imageData: Data("not a picture".utf8), maxPixelSize: 64) == nil)
        #expect(ImageThumbnailService.thumbnail(imageData: data, maxPixelSize: 32)?.pixelWidth == 32)
    }
}
