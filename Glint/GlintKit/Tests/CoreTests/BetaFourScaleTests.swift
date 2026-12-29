import Darwin
import Foundation
import Testing
@testable import GlintCore

// Run with GLINT_SCALE=1. All filesystem work is scoped to Fixture.root.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["GLINT_SCALE"] == "1"))
struct BetaFourScaleTests {
    private func log(_ name: String, _ start: ContinuousClock.Instant) {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        print("Scale \(name) wall \(start.duration(to: .now)) peakProcessRSS \(usage.ru_maxrss) cpuProcess \(Double(clock()) / Double(CLOCKS_PER_SEC))")
    }

    @Test func filesystemAndDuplicates() async throws {
        let h = try DiskScannerTests.Harness()
        for i in 0..<10_000 { try h.fx.file("home/d\(i / 100)/n\(i)", bytes: 4096, fill: UInt8(i % 100)) }
        let start = ContinuousClock.now
        let tree = try await h.scanHome()
        #expect(tree.nodes[Int(tree.root)].itemCount >= 10_000)
        let growth = try #require(await SpaceGrowth.analyze(tree, volume: "fixture", access: .denied))
        #expect(growth.snapshot.bytes == 40_960_000)
        #expect(growth.snapshot.folders.count == 64)
        log("disk-10000", start)
        let duplicates = ContinuousClock.now
        let scanner = ClutterScanner(policy: h.policy)
        let request = ClutterRequest(largeThreshold: 10_000_000, duplicateMinimumBytes: 1, ignore: .empty(), findSimilarImages: false)
        var count = 0
        for await event in scanner.scan(request) {
            if case .finished(let result) = event { count = result.duplicateGroups.count }
        }
        #expect(count == 100)
        log("duplicates-10000", duplicates)
    }

    @Test func syntheticTrees() async throws {
        for n in [10_000, 100_000, 1_000_000] {
            let leaf = FileTree.Node(allocatedBytes: 4096, parent: 0, firstChild: FileTree.none,
                                     nextSibling: FileTree.none, nameOffset: 0, nameLength: 0,
                                     kind: [], extra: [], itemCount: 1)
            var nodes = ContiguousArray(repeating: leaf, count: n + 1)
            nodes[0].firstChild = 1
            nodes[0].kind = .directory
            for i in 1..<n { nodes[i].nextSibling = UInt32(i + 1) }
            let tree = FileTree(root: 0, rootPath: "/generated", nodes: nodes, names: [], fileIDs: [],
                                cloudSyncedRoots: [], synthetic: [:], issues: ScanIssues(), hardLinkDuplicates: 0, scannedAt: .now)
            let start = ContinuousClock.now
            let pulse = Task { @MainActor in
                var ticks = 0
                while !Task.isCancelled {
                    ticks += 1
                    try? await Task.sleep(for: .milliseconds(10))
                }
                return ticks
            }
            let growth = try #require(await SpaceGrowth.analyze(tree, volume: "synthetic", access: .denied))
            pulse.cancel()
            let ticks = await pulse.value
            #expect(growth.snapshot.bytes == Int64(n * 4096))
            log("analysis-\(n) mainActorTicks \(ticks)", start)
            let cancelled = Task {
                withUnsafeCurrentTask { $0?.cancel() }
                return await SpaceGrowth.analyze(tree, volume: "synthetic", access: .denied)
            }
            #expect(await cancelled.value == nil)
        }
    }

    @Test func syntheticImages() async {
        let members = (0..<10_000).map { n in
            SimilarImageGrouping.Member(path: "/fixture/\(n)",
                fingerprint: ImageFingerprint(hash: UInt64(n), dimensions: ImageDimensions(width: 640, height: 480)),
                logicalBytes: 4096, allocatedBytes: 4096, birthtimeNanoseconds: 1)
        }
        let start = ContinuousClock.now
        let task = Task.detached { SimilarImageGrouping.groups(members, maxDistance: 4) }
        try? await Task.sleep(for: .milliseconds(25))
        task.cancel()
        #expect(await task.value.isEmpty)
        log("similar-10000-cancel", start)
        let smaller = ContinuousClock.now
        #expect(SimilarImageGrouping.groups(Array(members.prefix(1_000)), maxDistance: 4).count == 1)
        log("similar-1000", smaller)
    }
}
