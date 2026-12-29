import Foundation
@testable import GlintCore
import Testing
import UniformTypeIdentifiers

@Suite struct ImageFingerprintTests {
    private func fingerprint(_ scene: ImageFixtures.Scene, width: Int, height: Int, type: UTType = .png,
                             fx: Fixture, name: String) throws -> ImageFingerprint {
        let url = try ImageFixtures.write(ImageFixtures.render(scene, width: width, height: height),
                                          to: fx.root.appending(path: name), type: type)
        return try #require(ImageFingerprint.make(imageData: Data(contentsOf: url), minimumShortSide: 1))
    }

    @Test func aFlatGrayPictureHashesToZero() {
        // Arrange: no AC energy at all, so no coefficient lies above the median.
        let gray = [Double](repeating: 128, count: ImageFingerprint.side * ImageFingerprint.side)
        // Act
        let hash = ImageFingerprint.hash(gray: gray)
        // Assert
        #expect(hash == 0)
    }

    @Test func distanceCountsDifferingBits() {
        #expect(ImageFingerprint.distance(0b1011, 0b0001) == 2)
        #expect(ImageFingerprint.distance(.max, 0) == 64)
    }

    @Test func aDownscaledJpegCopyStaysWithinTheDefaultDistance() throws {
        let fx = try Fixture()
        let original = try fingerprint(.circles, width: 640, height: 480, fx: fx, name: "a.png")
        let smaller = try fingerprint(.circles, width: 320, height: 240, type: .jpeg, fx: fx, name: "b.jpg")
        #expect(ImageFingerprint.distance(original.hash, smaller.hash) <= ClutterRequest.defaultSimilarMaxDistance)
        #expect(original.dimensions == ImageDimensions(width: 640, height: 480))
        #expect(smaller.dimensions == ImageDimensions(width: 320, height: 240))
    }

    @Test func differentScenesAreFarApart() throws {
        let fx = try Fixture()
        let circles = try fingerprint(.circles, width: 400, height: 300, fx: fx, name: "c.png")
        let stripes = try fingerprint(.stripes, width: 400, height: 300, fx: fx, name: "s.png")
        let blocks = try fingerprint(.blocks, width: 400, height: 300, fx: fx, name: "b.png")
        #expect(ImageFingerprint.distance(circles.hash, stripes.hash) > ClutterRequest.defaultSimilarMaxDistance)
        #expect(ImageFingerprint.distance(circles.hash, blocks.hash) > ClutterRequest.defaultSimilarMaxDistance)
        #expect(ImageFingerprint.distance(stripes.hash, blocks.hash) > ClutterRequest.defaultSimilarMaxDistance)
    }

    @Test func exifOrientationIsAppliedBeforeHashing() throws {
        let fx = try Fixture()
        let display = try ImageFixtures.render(.circles, width: 480, height: 360)
        let upright = try ImageFixtures.write(display, to: fx.root.appending(path: "upright.jpg"), type: .jpeg)
        let rotated = try ImageFixtures.write(ImageFixtures.storedForOrientation6(display),
                                              to: fx.root.appending(path: "tagged.jpg"), type: .jpeg, orientation: 6)
        let a = try #require(ImageFingerprint.make(imageData: Data(contentsOf: upright), minimumShortSide: 1))
        let b = try #require(ImageFingerprint.make(imageData: Data(contentsOf: rotated), minimumShortSide: 1))
        #expect(b.dimensions == ImageDimensions(width: 480, height: 360))
        #expect(ImageFingerprint.distance(a.hash, b.hash) <= ClutterRequest.defaultSimilarMaxDistance)
    }

    @Test func picturesBelowTheShortSideAndNonImagesGiveNoFingerprint() throws {
        let fx = try Fixture()
        let url = try ImageFixtures.write(ImageFixtures.render(.circles, width: 300, height: 100),
                                          to: fx.root.appending(path: "thin.png"))
        let data = try Data(contentsOf: url)
        #expect(ImageFingerprint.make(imageData: data, minimumShortSide: 128) == nil)
        #expect(ImageFingerprint.make(imageData: data, minimumShortSide: 100) != nil)
        #expect(ImageFingerprint.make(imageData: Data(repeating: 7, count: 4096), minimumShortSide: 1) == nil)
    }
}

@Suite struct SimilarImageGroupingTests {
    private func member(_ path: String, hash: UInt64, width: Int = 400, height: Int = 300, bytes: Int64 = 100_000,
                        birth: Int64 = 0) -> SimilarImageGrouping.Member {
        SimilarImageGrouping.Member(path: path, fingerprint: ImageFingerprint(hash: hash, dimensions: ImageDimensions(width: width, height: height)),
                                    logicalBytes: bytes, allocatedBytes: bytes, birthtimeNanoseconds: birth)
    }

    @Test func membersChainIntoOneGroupThroughUnionFind() {
        // a–b differ by 4 bits, b–c by 4, a–c by 8: c joins through b.
        let groups = SimilarImageGrouping.groups([member("/a", hash: 0), member("/b", hash: 0xF), member("/c", hash: 0xFF),
                                                  member("/far", hash: 0xFFFF_FFFF_0000_0000)], maxDistance: 6)
        #expect(groups.count == 1)
        #expect(Set(groups[0].members.map(\.path)) == ["/a", "/b", "/c"])
        #expect(groups[0].maxDistance == 8)
    }

    @Test func aspectRatiosMoreThanFourPercentApartNeverGroup() {
        let groups = SimilarImageGrouping.groups([member("/wide", hash: 0, width: 400, height: 300),
                                                  member("/square", hash: 0, width: 300, height: 300),
                                                  member("/near", hash: 1, width: 410, height: 300)], maxDistance: 6)
        #expect(groups.map { Set($0.members.map(\.path)) } == [["/wide", "/near"]])
    }

    @Test func keeperIsMostPixelsThenLargestFileThenOldest() {
        let pixels = SimilarImageGrouping.groups([member("/small", hash: 0, width: 400, height: 300, bytes: 900_000),
                                                  member("/big", hash: 0, width: 800, height: 600, bytes: 100_000)], maxDistance: 6)
        #expect(pixels.first?.members.map(\.path) == ["/big", "/small"])
        let size = SimilarImageGrouping.groups([member("/light", hash: 0, bytes: 100_000),
                                                member("/heavy", hash: 0, bytes: 300_000)], maxDistance: 6)
        #expect(size.first?.members.map(\.path) == ["/heavy", "/light"])
        let age = SimilarImageGrouping.groups([member("/newer", hash: 0, birth: 2_000), member("/older", hash: 0, birth: 1_000)],
                                              maxDistance: 6)
        #expect(age.first?.members.map(\.path) == ["/older", "/newer"])
    }

    @Test func groupsAreOrderedByWhatTheCopiesHold() {
        let groups = SimilarImageGrouping.groups([member("/a1", hash: 0, bytes: 10), member("/a2", hash: 0, bytes: 10),
                                                  member("/b1", hash: .max, bytes: 500), member("/b2", hash: .max, bytes: 500)],
                                                 maxDistance: 6)
        #expect(groups.map { $0.members[0].path } == ["/b1", "/a1"])
    }

    @Test func candidateRuleTakesImageExtensionsAtSizeAndNeverDatalessFiles() {
        let request = ClutterRequest(ignore: .empty())
        #expect(SimilarImageRules.isCandidate(name: "IMG_1.HEIC", logicalBytes: 70_000, isDataless: false, request: request))
        #expect(SimilarImageRules.isCandidate(name: "a.webp", logicalBytes: 64 * 1024, isDataless: false, request: request))
        #expect(!SimilarImageRules.isCandidate(name: "a.jpg", logicalBytes: 64 * 1024 - 1, isDataless: false, request: request))
        #expect(!SimilarImageRules.isCandidate(name: "a.jpg", logicalBytes: 900_000, isDataless: true, request: request))
        #expect(!SimilarImageRules.isCandidate(name: "a.psd", logicalBytes: 900_000, isDataless: false, request: request))
        var off = request
        off.findSimilarImages = false
        #expect(!SimilarImageRules.isCandidate(name: "a.jpg", logicalBytes: 900_000, isDataless: false, request: off))
    }
}
