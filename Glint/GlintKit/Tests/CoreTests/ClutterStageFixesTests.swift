import Darwin
import Foundation
@testable import GlintCore
import Testing
import UniformTypeIdentifiers

/// Review findings on the clutter scan's later stages: cancelling the parallel stages, progress seen on every
/// completion, the picture stage's total, unreadable pictures, streamed fingerprints and cancelled grouping.
@Suite struct ClutterStageFixesTests {
    private static let fixedNow = Date(timeIntervalSince1970: 1_800_000_000)

    /// Runs one walker in its own task. `onProgress` sees every progress call, before throttling; `cancelWhen`
    /// cancels the scan's task at the first progress it accepts.
    private func run(_ fx: Fixture, _ request: ClutterRequest, hashConcurrency: Int = 2,
                     cancelWhen: @escaping @Sendable (ClutterProgress) -> Bool = { _ in false })
        async -> (result: ClutterResult?, progress: [ClutterProgress]) {
        let environment = fx.environment()
        let task = Task { () -> (ClutterResult?, [ClutterProgress]) in
            let (stream, continuation) = AsyncStream<ClutterEvent>.makeStream(bufferingPolicy: .unbounded)
            let walker = ClutterWalker(request: request, policy: SafetyPolicy(environment: environment), now: Self.fixedNow,
                                       fullDiskAccess: .unknown, runningBrowsers: [], hashConcurrency: hashConcurrency,
                                       continuation: continuation)
            var seen: [ClutterProgress] = []
            var cancelled = false
            walker.onProgress = { progress in
                seen.append(progress)
                if !cancelled, cancelWhen(progress) {
                    cancelled = true
                    withUnsafeCurrentTask { $0?.cancel() }
                }
            }
            await walker.run()
            continuation.finish()
            var result: ClutterResult?
            for await event in stream {
                if case .finished(let value) = event { result = value }
            }
            return (result, seen)
        }
        return await task.value
    }

    /// Twelve duplicate pairs and triples (28 files to digest in full).
    private func duplicates(_ fx: Fixture) throws {
        for index in 0..<12 {
            for copy in 0..<(index % 3 == 0 ? 3 : 2) {
                try fx.file("home/Folder\(copy)/file-\(index).bin", bytes: 70_000 + index * 3_000, fill: UInt8(index + 1))
            }
        }
    }

    private static let fullDigests = 28

    private func duplicateRequest() -> ClutterRequest {
        ClutterRequest(largeThreshold: 10_000_000, duplicateMinimumBytes: 1, ignore: .empty(), findSimilarImages: false)
    }

    private func pictureRequest(findDuplicates: Bool = false) -> ClutterRequest {
        ClutterRequest(largeThreshold: 1_000_000_000, oldMinimumBytes: 1_000_000_000, duplicateMinimumBytes: 1,
                       findDuplicates: findDuplicates, ignore: .empty(), findSimilarImages: true, similarMinimumBytes: 1)
    }

    @discardableResult
    private func picture(_ fx: Fixture, _ relative: String, _ scene: ImageFixtures.Scene, _ width: Int, _ height: Int) throws -> URL {
        try ImageFixtures.write(ImageFixtures.render(scene, width: width, height: height), to: fx.root.appending(path: relative),
                                type: .png)
    }

    /// Each of the three scenes at four sizes: three groups of four when the stage runs to the end.
    private func pictures(_ fx: Fixture) throws {
        let scenes: [ImageFixtures.Scene] = [.circles, .stripes, .blocks]
        for (s, scene) in scenes.enumerated() {
            for (k, width) in [640, 560, 480, 400].enumerated() {
                try picture(fx, "home/Pictures/\(s)-\(k).png", scene, width, width * 3 / 4)
            }
        }
    }

    // MARK: Cancellation and progress (#14)

    @Test func cancellingDuringTheFullDigestsStartsNoMoreAndShowsNoGroups() async throws {
        // Arrange
        let fx = try Fixture()
        try duplicates(fx)
        // Act
        let (result, progress) = await run(fx, duplicateRequest(), hashConcurrency: 2) {
            $0.phase == .hashing && $0.filesHashed >= 1
        }
        // Assert
        let finished = try #require(result)
        #expect(finished.cancelled)
        #expect(finished.duplicateGroups.isEmpty)
        #expect(!finished.files.contains { $0.kinds.contains(.duplicate) })
        // At most the digests already running when it was cancelled finish after the first one.
        let hashed = progress.map(\.filesHashed).max() ?? 0
        #expect(hashed >= 1 && hashed <= 1 + 2)
        // Digests cut short by the cancel are not unreadable files.
        #expect(finished.issues.total == 0)
    }

    @Test func cancellingDuringThePictureComparisonShowsNoGroups() async throws {
        // Arrange
        let fx = try Fixture()
        try pictures(fx)
        let (whole, _) = await run(fx, pictureRequest())
        // Act
        let (result, progress) = await run(fx, pictureRequest()) {
            $0.phase == .comparingImages && $0.imagesCompared >= 1
        }
        // Assert
        #expect(whole?.similarGroups.count == 3)
        let finished = try #require(result)
        #expect(finished.cancelled)
        #expect(finished.similarGroups.isEmpty)
        #expect(finished.similarImagesUnreadable == 0)
        #expect((progress.map(\.imagesCompared).max() ?? 0) < 12)
    }

    @Test func matchingEndsNeedTheFullDigestAndDifferingTailsDropOut() async throws {
        let fx = try Fixture()
        for name in ["same1", "same2", "middle", "tail"] {
            let url = try fx.file("home/" + name, bytes: 200_000)
            if name == "middle" || name == "tail" {
                let file = try FileHandle(forWritingTo: url)
                try file.seek(toOffset: name == "middle" ? 100_000 : 199_999)
                try file.write(contentsOf: Data([0xCC]))
                try file.close()
            }
        }
        let (result, progress) = await run(fx, duplicateRequest(), hashConcurrency: 2)
        let groups = try #require(result?.duplicateGroups)
        #expect(groups.count == 1)
        #expect(Set(groups.first?.files.map { URL(filePath: $0).lastPathComponent } ?? []) == ["same1", "same2"])
        #expect(progress.contains { $0.duplicatePass == .samples(4, of: 4) })
        #expect(progress.contains { $0.duplicatePass == .full(3, of: 3) })
    }

    @Test func everyDigestCompletionMovesTheCountUpByOne() async throws {
        // Arrange
        let fx = try Fixture()
        try duplicates(fx)
        // Act
        let (result, progress) = await run(fx, duplicateRequest(), hashConcurrency: 4)
        // Assert
        #expect(result?.duplicateGroups.count == 12)
        let hashed = progress.map(\.filesHashed)
        #expect(zip(hashed, hashed.dropFirst()).allSatisfy { $1 == $0 || $1 == $0 + 1 })
        #expect(Set(hashed) == Set(0...Self.fullDigests))
    }

    // MARK: The picture stage's total (#12)

    @Test func thePictureStageTotalIsWhatItCompares() async throws {
        // Arrange: an exact duplicate pair (its copy is left to the duplicate check) and one more picture.
        let fx = try Fixture()
        let original = try picture(fx, "home/Pictures/a.png", .circles, 640, 480)
        try fx.dir("home/Documents")
        try FileManager.default.copyItem(at: original, to: fx.root.appending(path: "home/Documents/a copy.png"))
        try picture(fx, "home/Pictures/b.png", .stripes, 640, 480)
        // Act
        let (result, progress) = await run(fx, pictureRequest(findDuplicates: true))
        // Assert
        #expect(result?.duplicateGroups.count == 1)
        let last = try #require(progress.last { $0.phase == .comparingImages })
        #expect(last.imageCandidates == 2)
        #expect(last.imagesCompared == last.imageCandidates)
        let done = try #require(progress.last)
        #expect(done.phase == .done && done.imagesCompared == done.imageCandidates)
    }

    // MARK: Unreadable pictures (#54)

    @Test func aPictureThatCannotBeDecodedIsCountedNotDropped() async throws {
        // Arrange
        let fx = try Fixture()
        try picture(fx, "home/Pictures/good.png", .circles, 640, 480)
        try fx.file("home/Pictures/broken.jpg", bytes: 80_000, fill: 0x5A)
        try picture(fx, "home/Pictures/thin.png", .stripes, 600, 40)    // too small to compare: not a failure
        // Act
        let (result, _) = await run(fx, pictureRequest())
        // Assert
        let finished = try #require(result)
        #expect(finished.similarImagesUnreadable == 1)
        #expect(finished.similarImagesNotCompared == 0)
    }

    // MARK: Streamed fingerprints (#13)

    private func ref(_ fx: Fixture, _ relative: String) throws -> ClutterFileRef {
        let path = fx.canonicalRoot + "/" + relative
        var st = stat()
        #expect(lstat(path, &st) == 0)
        return ClutterFileRef(path: path, inode: UInt64(st.st_ino), logicalBytes: Int64(st.st_size),
                              mtimeNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
                              fsid: try #require(ClutterContent.fsid(ofParentOf: path)))
    }

    @Test func aStreamedFingerprintMatchesTheOneFromTheWholeFile() throws {
        // Arrange
        let fx = try Fixture()
        let url = try picture(fx, "home/Pictures/a.png", .blocks, 800, 600)
        let ref = try ref(fx, "home/Pictures/a.png")
        let inMemory = try #require(ImageFingerprint.make(imageData: Data(contentsOf: url), minimumShortSide: 100))
        // Act
        let streamed = ClutterContent.fingerprint(of: ref, maxBytes: SimilarImageRules.maximumBytes, minimumShortSide: 100)
        let tooBig = ClutterContent.fingerprint(of: ref, maxBytes: ref.logicalBytes - 1, minimumShortSide: 100)
        let tooSmall = ClutterContent.fingerprint(of: ref, maxBytes: SimilarImageRules.maximumBytes, minimumShortSide: 700)
        var stale = ref
        stale.mtimeNanoseconds -= 1_000_000_000
        // Assert
        #expect(streamed == .fingerprint(inMemory))
        #expect(tooBig == .unreadable)
        #expect(tooSmall == .tooSmall)
        #expect(ClutterContent.fingerprint(of: stale, maxBytes: SimilarImageRules.maximumBytes, minimumShortSide: 100) == .unreadable)
    }

    @Test func decodesRunOnHalfTheCoresAtMostFour() {
        #expect((1...4).contains(SimilarImageRules.defaultDecodeConcurrency))
        #expect(SimilarImageRules.decodeConcurrency(forCores: 16) == 4)
        #expect(SimilarImageRules.decodeConcurrency(forCores: 6) == 3)
        #expect(SimilarImageRules.decodeConcurrency(forCores: 1) == 1)
    }

    // MARK: Cancelled grouping (#19)

    @Test func groupingStopsWhenTheTaskIsCancelled() async {
        // Arrange: identical fingerprints, so a whole grouping would give one group.
        let members = (0..<40).map { index in
            SimilarImageGrouping.Member(path: "/p/\(index).png",
                                        fingerprint: ImageFingerprint(hash: 0xF0F0, dimensions: ImageDimensions(width: 400, height: 300)),
                                        logicalBytes: 1_000, allocatedBytes: 1_000, birthtimeNanoseconds: Int64(index))
        }
        // Act
        let whole = SimilarImageGrouping.groups(members, maxDistance: 4)
        let cancelled = await Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return SimilarImageGrouping.groups(members, maxDistance: 4)
        }.value
        // Assert
        #expect(whole.count == 1)
        #expect(cancelled.isEmpty)
    }
}
