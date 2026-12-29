import Foundation
import Testing
@testable import GlintCore

@Suite struct LargestFilesTests {
    @Test func stableTiesAndFoldedBytes() {
        var files: [DirectoryEntry] = []
        for i in 0..<8192 {
            let size = Int64(i * 71 % 137) * 4096
            let kind: DirectoryEntry.Kind = i % 5 == 0 ? .symlink : .file
            files.append(DirectoryEntry(name: String(i), kind: kind, inode: UInt64(i),
                           allocatedBytes: size, linkCount: 1, mtimeNanoseconds: 1,
                           birthtimeNanoseconds: 1, ownerUID: 0, flags: 0, error: 0))
        }
        let sorted = files.sorted { $0.allocatedBytes > $1.allocatedBytes }
        for k in [-1, 0, 1, 2, 32, 133, 8192, Int.max] {
            var top = LargestFiles(limit: k)
            for f in files { top.insert(f) }
            let rest = sorted.dropFirst(max(0, k))
            #expect(top.ranked == Array(sorted.prefix(max(0, k))))
            #expect(top.otherCount == rest.count)
            #expect(top.otherBytes == rest.reduce(0) { $0 + $1.allocatedBytes })
        }
    }

    @Test func flatDirectoryWithTies() async throws {
        let h = try DiskScannerTests.Harness()
        for i in 0..<1_024 { try h.fx.file("home/item-\(i)", bytes: 11) }
        let tree = try await h.scanHome()
        #expect(tree.nodes.count == 34)
        #expect(tree.nodes[Int(tree.root)].itemCount == 1024)
        #expect(tree.nodes.first { $0.kind.contains(.aggregate) }?.itemCount == 992)
    }
}
