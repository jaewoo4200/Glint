import Foundation
import GlintCore
import Testing
import UniformTypeIdentifiers

@Suite struct SimilarImageScanTests {
    private func scan(_ fx: Fixture, _ request: ClutterRequest) async throws -> ClutterResult {
        let scanner = ClutterScanner(policy: SafetyPolicy(environment: fx.environment()))
        var result: ClutterResult?
        for await event in scanner.scan(request) {
            if case .finished(let value) = event { result = value }
        }
        return try #require(result)
    }

    private func request(minimumBytes: ByteCount = 1, limit: Int = ClutterRequest.defaultSimilarImageLimit,
                         findDuplicates: Bool = true, findSimilar: Bool = true, ignore: IgnoreMatcher = .empty()) -> ClutterRequest {
        ClutterRequest(largeThreshold: 1_000_000_000, oldMinimumBytes: 1_000_000_000, duplicateMinimumBytes: 1,
                       findDuplicates: findDuplicates, ignore: ignore, findSimilarImages: findSimilar,
                       similarMinimumBytes: minimumBytes, similarImageLimit: limit)
    }

    @discardableResult
    private func picture(_ fx: Fixture, _ relative: String, _ scene: ImageFixtures.Scene, _ width: Int, _ height: Int,
                         type: UTType = .png) throws -> URL {
        try ImageFixtures.write(ImageFixtures.render(scene, width: width, height: height), to: fx.root.appending(path: relative), type: type)
    }

    @Test func aDownscaledCopyGroupsWithItsOriginalAndTheLargerPictureIsTheKeeper() async throws {
        let fx = try Fixture()
        try picture(fx, "home/Pictures/trip.png", .circles, 640, 480)
        try picture(fx, "home/Pictures/trip-small.jpg", .circles, 320, 240, type: .jpeg)
        try picture(fx, "home/Pictures/other.png", .stripes, 640, 480)
        try fx.file("home/Pictures/notes.txt", bytes: 90_000)

        let result = try await scan(fx, request())

        #expect(result.similarGroups.count == 1)
        let group = try #require(result.similarGroups.first)
        #expect(group.files.map { ($0 as NSString).lastPathComponent } == ["trip.png", "trip-small.jpg"])
        #expect(group.maxDistance <= ClutterRequest.defaultSimilarMaxDistance)
        #expect(group.dimensionsByFile[group.files[0]] == ImageDimensions(width: 640, height: 480))
        let members = result.files.filter { $0.kinds.contains(.similarImage) }
        #expect(Set(members.map(\.id)) == Set(group.files))
        #expect(members.allSatisfy { $0.similarGroup == group.id && $0.kinds == [.similarImage] })
        #expect(group.reclaimableBytes == members.first { $0.id == group.files[1] }?.candidate.allocatedBytes)
        #expect(result.similarReclaimableBytes == group.reclaimableBytes)
        // Listed, not found: the totals behind the sidebar, the Checkup tile and last-scans stay untouched.
        #expect(result.foundBytes == 0 && result.foundCount == 0 && result.isClean)
    }

    @Test func aRotatedCopyWithoutOrientationIsNotGrouped() async throws {
        let fx = try Fixture()
        let display = try ImageFixtures.render(.circles, width: 480, height: 360)
        try ImageFixtures.write(display, to: fx.root.appending(path: "home/Pictures/a.png"))
        try ImageFixtures.write(ImageFixtures.storedForOrientation6(display), to: fx.root.appending(path: "home/Pictures/turned.png"))
        let result = try await scan(fx, request())
        #expect(result.similarGroups.isEmpty)
    }

    @Test func extraCopiesOfAnExactDuplicateAreLeftToTheDuplicateCheck() async throws {
        let fx = try Fixture()
        let original = try picture(fx, "home/Pictures/a.png", .circles, 640, 480)
        try FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-86_400)], ofItemAtPath: original.path)
        try fx.dir("home/Documents")
        let copy = fx.root.appending(path: "home/Documents/a copy.png")
        try FileManager.default.copyItem(at: original, to: copy)
        try FileManager.default.setAttributes([.creationDate: Date()], ofItemAtPath: copy.path)
        try picture(fx, "home/Pictures/a-small.jpg", .circles, 320, 240, type: .jpeg)

        let result = try await scan(fx, request())

        #expect(result.duplicateGroups.count == 1)
        let group = try #require(result.similarGroups.first)
        #expect(group.files.map { ($0 as NSString).lastPathComponent } == ["a.png", "a-small.jpg"])
        #expect(result.files.first { $0.candidate.name == "a copy.png" }?.kinds == [.duplicate])
    }

    @Test func candidatesBeyondTheLimitAreCountedNotCompared() async throws {
        let fx = try Fixture()
        try picture(fx, "home/Pictures/1.png", .circles, 400, 300)
        try picture(fx, "home/Pictures/2.png", .stripes, 400, 300)
        try picture(fx, "home/Pictures/3.png", .blocks, 400, 300)
        let result = try await scan(fx, request(limit: 2))
        #expect(result.similarImagesNotCompared == 1)
        #expect(result.issues.total == 0)
    }

    @Test func smallFilesThinPicturesPackagesAndIgnoredPathsAreSkipped() async throws {
        let fx = try Fixture()
        try picture(fx, "home/Pictures/thin.png", .circles, 300, 100)
        try picture(fx, "home/Pictures/thin-big.png", .circles, 600, 200)
        try picture(fx, "home/Pictures/Lib.photoslibrary/a.png", .stripes, 400, 300)
        try picture(fx, "home/Pictures/b.png", .stripes, 400, 300)
        try picture(fx, "home/Private/c.png", .blocks, 400, 300)
        try picture(fx, "home/Pictures/c.png", .blocks, 400, 300)
        let ignore = IgnoreMatcher(rules: [IgnoreRule(addedFrom: .clutter, target: .path(fx.canonicalRoot + "/home/Private"))],
                                   loadedAt: Date())

        let result = try await scan(fx, request(findDuplicates: false, ignore: ignore))

        #expect(result.similarGroups.isEmpty)
        let tiny = try await scan(fx, request(minimumBytes: 10_000_000))
        #expect(tiny.similarGroups.isEmpty)
    }

    @Test func turningTheSearchOffListsNoSimilarImages() async throws {
        let fx = try Fixture()
        try picture(fx, "home/Pictures/a.png", .circles, 640, 480)
        try picture(fx, "home/Pictures/b.jpg", .circles, 320, 240, type: .jpeg)
        let result = try await scan(fx, request(findSimilar: false))
        #expect(result.similarGroups.isEmpty)
        #expect(!result.files.contains { $0.kinds.contains(.similarImage) })
    }
}
