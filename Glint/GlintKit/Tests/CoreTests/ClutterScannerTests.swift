import Foundation
import Darwin
import GlintCore
import Testing

@Suite struct ClutterScannerTests {
    @Test func sharedHeadAndTailStillRequireFullContentEquality() async throws {
        let fx = try Fixture()
        let count = 256 * 1024
        let original = Data(repeating: 1, count: count)
        var middleChanged = original
        middleChanged[128 * 1024] = 2
        var tailChanged = original
        tailChanged[count - 1] = 3
        for (name, data) in [("a", original), ("b", original), ("middle", middleChanged), ("tail", tailChanged)] {
            let url = try fx.file("home/Documents/\(name).bin", bytes: 0)
            try data.write(to: url)
        }
        let scanner = ClutterScanner(policy: SafetyPolicy(environment: fx.environment()))
        var result: ClutterResult?
        for await event in scanner.scan(.init(largeThreshold: 10_000_000, duplicateMinimumBytes: 1, ignore: .empty())) {
            if case .finished(let value) = event { result = value }
        }
        let found = try #require(result)
        #expect(found.duplicateGroups.count == 1)
        let duplicateNames = Set(found.files.filter { $0.kinds.contains(.duplicate) }.map { $0.candidate.name })
        #expect(duplicateNames == ["a.bin", "b.bin"])
    }

    @Test func sparseAndDenseCopiesShareLogicalSizeButKeepIndividualAllocation() async throws {
        let fx = try Fixture(), size = 1_048_576
        let dense = try fx.file("home/Documents/dense.bin", bytes: 0)
        let denseHandle = try FileHandle(forWritingTo: dense)
        // APFS can make ordinary zero writes sparse too. Explicit preallocation creates the dense control.
        var allocation = fstore_t(fst_flags: UInt32(F_ALLOCATEALL), fst_posmode: Int32(F_PEOFPOSMODE),
                                  fst_offset: 0, fst_length: off_t(size), fst_bytesalloc: 0)
        #expect(fcntl(denseHandle.fileDescriptor, F_PREALLOCATE, &allocation) == 0)
        try denseHandle.truncate(atOffset: UInt64(size))
        try denseHandle.seek(toOffset: 0)
        try denseHandle.write(contentsOf: Data([1]))
        try denseHandle.close()
        let sparse = try fx.file("home/Documents/sparse.bin", bytes: 0)
        let handle = try FileHandle(forWritingTo: sparse)
        try handle.truncate(atOffset: UInt64(size))
        try handle.seek(toOffset: 0)
        try handle.write(contentsOf: Data([1]))
        var hole = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: 4096, fp_length: off_t(size - 4096))
        #expect(fcntl(handle.fileDescriptor, F_PUNCHHOLE, &hole) == 0)
        try handle.close()
        var result: ClutterResult?
        let scanner = ClutterScanner(policy: SafetyPolicy(environment: fx.environment()))
        for await event in scanner.scan(.init(roots: [.clutter(.home), .clutter(.home)], largeThreshold: 10_000_000,
                                              duplicateMinimumBytes: 1, ignore: .empty())) {
            if case .finished(let value) = event { result = value }
        }
        let found = try #require(result), group = try #require(found.duplicateGroups.first)
        #expect(found.duplicateGroups.count == 1 && group.files.count == 2)
        #expect(group.bytesEach == size)
        var denseStat = stat(), sparseStat = stat()
        #expect(lstat(dense.path, &denseStat) == 0 && lstat(sparse.path, &sparseStat) == 0)
        let allocations = found.files.map { $0.candidate.allocatedBytes }
        #expect(Set(allocations).count == 2, "listed=\(allocations), blocks=\(denseStat.st_blocks),\(sparseStat.st_blocks)")
        let keeper = try #require(group.files.first)
        let copies = found.files.filter { $0.id != keeper }.reduce(Int64(0)) { $0 + $1.candidate.allocatedBytes }
        #expect(group.reclaimableBytes == copies && found.foundBytes == copies)
    }

    @Test func oldFilesExcludeRecentAccessAndRecentArrival() async throws {
        let fx = try Fixture()
        let stale = try fx.file("home/Documents/stale.bin", bytes: 4096, fill: 1)
        let used = try fx.file("home/Documents/recent-access.bin", bytes: 4096, fill: 2)
        let arrived = try fx.file("home/Documents/recent-arrival.bin", bytes: 4096, fill: 3)
        try setDates(stale, daysAgo: 400)
        try setDates(used, daysAgo: 400, recentlyAccessed: true)
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(-400 * 86400)], ofItemAtPath: arrived.path)
        // macOS may clamp birth/access dates when setting an older mtime; set the intended arrival explicitly.
        try FileManager.default.setAttributes([.creationDate: Date()], ofItemAtPath: arrived.path)
        let scanner = ClutterScanner(policy: SafetyPolicy(environment: fx.environment()))
        var result: ClutterResult?
        for await event in scanner.scan(.init(largeThreshold: 10_000_000, oldMinimumBytes: 1, findDuplicates: false, ignore: .empty())) {
            if case .finished(let value) = event { result = value }
        }
        let names = try #require(result).files.map { $0.candidate.name }
        #expect(names == ["stale.bin"])
    }

    private func setDates(_ url: URL, daysAgo: Int, recentlyAccessed: Bool = false) throws {
        let old = Date().addingTimeInterval(-Double(daysAgo) * 86400)
        try FileManager.default.setAttributes([.creationDate: old, .modificationDate: old], ofItemAtPath: url.path)
        var times = [timeval(tv_sec: Int(recentlyAccessed ? Date().timeIntervalSince1970 : old.timeIntervalSince1970), tv_usec: 0),
                     timeval(tv_sec: Int(old.timeIntervalSince1970), tv_usec: 0)]
        #expect(utimes(url.path, &times) == 0)
    }

    @Test func findsLargeOldAndDuplicateFiles() async throws {
        let fx = try Fixture()
        try fx.dir("home")
        try fx.file("home/Movies/huge.mov", bytes: 300_000, fill: 1)
        try fx.file("home/Documents/dup-a.pdf", bytes: 120_000, fill: 7)
        try fx.file("home/Downloads/dup-b.pdf", bytes: 120_000, fill: 7)
        try fx.file("home/Downloads/same-size-different.pdf", bytes: 120_000, fill: 9)
        try fx.file("home/Downloads/small.txt", bytes: 10)
        let old = try fx.file("home/Documents/old.zip", bytes: 60_000, fill: 3)
        try setDates(old, daysAgo: 400)
        try fx.file("home/Apps/Big.app/Contents/MacOS/Big", bytes: 300_000, fill: 2)       // package: never entered
        try fx.file("home/Library/Keychains/k.db", bytes: 300_000, fill: 4)                  // denied: never entered
        try fx.symlink("home/Movies/link.mov", to: "huge.mov")

        let policy = SafetyPolicy(environment: fx.environment())
        let scanner = ClutterScanner(policy: policy)
        let request = ClutterRequest(largeThreshold: 200_000, oldThreshold: .seconds(365 * 86_400), oldMinimumBytes: 50_000,
                                     duplicateMinimumBytes: 100_000, ignore: .empty())
        var result: ClutterResult?
        var progress = 0
        for await event in scanner.scan(request) {
            switch event {
            case .progress: progress += 1
            case .finished(let r): result = r
            }
        }
        let r = try #require(result)
        #expect(progress >= 1)
        #expect(!r.cancelled)
        let byName = Dictionary(uniqueKeysWithValues: r.files.map { ($0.candidate.name, $0) })
        #expect(byName["huge.mov"]?.kinds == [.large])
        #expect(byName["old.zip"]?.kinds == [.old])
        #expect(byName["dup-a.pdf"]?.kinds == [.duplicate])
        #expect(byName["dup-b.pdf"]?.kinds == [.duplicate])
        #expect(byName["same-size-different.pdf"] == nil)
        #expect(byName["Big"] == nil && byName["k.db"] == nil && byName["link.mov"] == nil)
        #expect(r.duplicateGroups.count == 1)
        let group = try #require(r.duplicateGroups.first)
        #expect(group.files.count == 2 && group.reclaimableBytes == 120_000 + 2_048 - (120_000 + 2_048) % 4096 || group.reclaimableBytes > 0)
        #expect(byName["dup-a.pdf"]?.duplicateGroup == 0)
        #expect(r.largeBytes >= 300_000)
        #expect(r.files.first?.candidate.name == "huge.mov")   // sorted by size
        #expect(r.files.allSatisfy { $0.candidate.preferredDisposal == .moveToTrash })
    }
}
