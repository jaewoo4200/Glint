import Darwin
import Foundation
@testable import GlintCore
import Testing

@Suite struct DuplicateHashingTests {
    /// Twelve duplicate pairs and triples of different sizes, plus same-size files that differ only at the end.
    private func populate(_ fx: Fixture) throws {
        for index in 0..<12 {
            let size = 70_000 + index * 3_000
            let copies = index % 3 == 0 ? 3 : 2
            for copy in 0..<copies {
                try fx.file("home/Folder\(copy)/file-\(index).bin", bytes: size, fill: UInt8(index + 1))
            }
            var different = Data(repeating: UInt8(index + 1), count: size)
            different[size - 1] = 0xEE
            try different.write(to: fx.root.appending(path: "home/Folder0/near-\(index).bin"))
        }
    }

    private func scan(_ fx: Fixture, concurrency: Int) async throws -> (ClutterResult, [ClutterProgress]) {
        let scanner = ClutterScanner(policy: SafetyPolicy(environment: fx.environment()), hashConcurrency: concurrency)
        var result: ClutterResult?
        var progress: [ClutterProgress] = []
        for await event in scanner.scan(ClutterRequest(largeThreshold: 10_000_000, duplicateMinimumBytes: 1,
                                                       ignore: .empty(), findSimilarImages: false)) {
            switch event {
            case .progress(let p): progress.append(p)
            case .finished(let value): result = value
            }
        }
        return (try #require(result), progress)
    }

    @Test func parallelHashingFindsTheSameGroupsInTheSameOrderAsOneWorker() async throws {
        // Arrange
        let fx = try Fixture()
        try populate(fx)
        // Act
        let (serial, _) = try await scan(fx, concurrency: 1)
        let (parallel, _) = try await scan(fx, concurrency: 4)
        let (again, _) = try await scan(fx, concurrency: 4)
        // Assert
        #expect(serial.duplicateGroups.count == 12)
        #expect(serial.duplicateGroups == parallel.duplicateGroups)
        #expect(parallel.duplicateGroups == again.duplicateGroups)
        #expect(serial.files.map(\.id) == parallel.files.map(\.id))
        #expect(!parallel.files.contains { $0.candidate.name.hasPrefix("near-") })
    }

    @Test func hashingProgressNeverGoesBackwards() async throws {
        let fx = try Fixture()
        try populate(fx)
        let (_, progress) = try await scan(fx, concurrency: 4)
        let hashed = progress.map(\.filesHashed)
        #expect(zip(hashed, hashed.dropFirst()).allSatisfy { $0 <= $1 })
        #expect(progress.last?.phase == .done)
        #expect((progress.last?.filesHashed ?? 0) >= 28)
    }

    @Test func aFileThatChangedSinceTheWalkIsNotDigested() throws {
        let fx = try Fixture()
        let url = try fx.file("home/a.bin", bytes: 8_000, fill: 3)
        var st = stat()
        #expect(lstat(url.path, &st) == 0)
        let ref = ClutterFileRef(path: fx.canonicalRoot + "/home/a.bin", inode: UInt64(st.st_ino), logicalBytes: Int64(st.st_size),
                                 mtimeNanoseconds: Int64(st.st_mtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_mtimespec.tv_nsec),
                                 fsid: ClutterContent.fsid(ofParentOf: fx.canonicalRoot + "/home/a.bin") ?? 0)
        #expect(ClutterContent.digest(of: ref, limit: nil) != nil)
        var stale = ref
        stale.mtimeNanoseconds -= 1_000_000_000
        #expect(ClutterContent.digest(of: stale, limit: nil) == nil)
        var resized = ref
        resized.logicalBytes += 1
        #expect(ClutterContent.digest(of: resized, limit: nil) == nil)
    }

    @Test func defaultConcurrencyIsHalfTheCoresAtMostFour() {
        #expect((1...4).contains(ClutterScanner.defaultHashConcurrency))
        #expect(ClutterScanner.hashConcurrency(forCores: 16) == 4)
        #expect(ClutterScanner.hashConcurrency(forCores: 6) == 3)
        #expect(ClutterScanner.hashConcurrency(forCores: 1) == 1)
    }
}
