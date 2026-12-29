import CoreGraphics
import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Fake image thumbnails")
struct FakeImageThumbnailTests {
    private let home = SampleData.standard.home

    private func file(_ world: FakeWorld, _ relative: String) throws -> ClutterFile {
        let found = FakeClutterScanner(world: world).result(for: ClutterRequest(roots: [.clutter(.home)],
                                                                                ignore: world.ignoreMatcher))
        return try #require(found.files.first { $0.candidate.path == home + relative })
    }

    private func pixels(_ thumb: ImageThumbnail?) -> Data? {
        thumb?.image.dataProvider?.data.map { $0 as Data }
    }

    @Test func aSamplePictureIsDrawnTheSameWayEveryTimeAtItsOwnAspect() async throws {
        let world = FakeWorld()
        let photo = try file(world, "/Pictures/여행 2026/IMG_5012.HEIC")
        let thumbnails = FakeImageThumbnails(world: world)

        let first = await thumbnails.thumbnail(for: photo.candidate, maxPixelSize: 160)
        let second = await thumbnails.thumbnail(for: photo.candidate, maxPixelSize: 160)

        #expect(first?.pixelWidth == 160 && first?.pixelHeight == 120)   // 4032 × 3024
        #expect(pixels(first) != nil && pixels(first) == pixels(second))
    }

    @Test func differentPicturesGiveDifferentPixels() async throws {
        let world = FakeWorld()
        let thumbnails = FakeImageThumbnails(world: world)
        let photo = try file(world, "/Pictures/여행 2026/IMG_5012.HEIC")
        let other = try file(world, "/Pictures/화면 기록/화면 기록 2026-10-02 오전 10.14.png")

        let a = await thumbnails.thumbnail(for: photo.candidate, maxPixelSize: 96)
        let b = await thumbnails.thumbnail(for: other.candidate, maxPixelSize: 96)

        #expect(pixels(a) != pixels(b))
    }

    @Test func aDatalessItemOrAnUnknownPictureHasNoThumbnail() async throws {
        let world = FakeWorld()
        let thumbnails = FakeImageThumbnails(world: world)
        var photo = try file(world, "/Pictures/여행 2026/IMG_5012.HEIC").candidate
        let notAPicture = try #require(FakeClutterScanner(world: world)
            .result(for: ClutterRequest(roots: [.clutter(.home)], ignore: world.ignoreMatcher))
            .files.first { world.sample.imageFingerprints[$0.candidate.path] == nil })

        let unknown = await thumbnails.thumbnail(for: notAPicture.candidate, maxPixelSize: 96)
        let zero = await thumbnails.thumbnail(for: photo, maxPixelSize: 0)
        photo.cloud = .dataless
        let dataless = await thumbnails.thumbnail(for: photo, maxPixelSize: 96)

        #expect(unknown == nil && zero == nil && dataless == nil)
    }
}
