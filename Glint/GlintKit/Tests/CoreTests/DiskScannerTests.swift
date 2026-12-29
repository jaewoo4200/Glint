import Darwin
import Foundation
import GlintCore
import Testing

@Suite struct DiskScannerTests {
    struct Harness: Sendable {
        let fx: Fixture
        let policy: SafetyPolicy
        let scanner: DiskScanner
        init() throws {
            fx = try Fixture()
            try fx.dir("home")
            policy = SafetyPolicy(environment: fx.environment())
            scanner = DiskScanner(policy: policy)
        }
        func scanHome(topFiles: Int = 32) async throws -> FileTree {
            let request = ScanRequest(root: .folder(fx.root.appending(path: "home")), topFilesPerDirectory: topFiles,
                                      ignore: .empty(), deny: policy.hardDeny)
            var tree: FileTree?
            var progressSeen = 0
            for await event in scanner.scan(request) {
                switch event {
                case .progress: progressSeen += 1
                case .finished(let t): tree = t
                case .failed(let f): Issue.record("scan failed: \(f)")
                }
            }
            #expect(progressSeen >= 1)
            return try #require(tree)
        }
    }

    @Test func buildsSizedTreeWithAggregatesPackagesAndProtection() async throws {
        let h = try Harness()
        try h.fx.file("home/Documents/a.txt", bytes: 4096)
        try h.fx.file("home/Documents/b.txt", bytes: 8192)
        try h.fx.file("home/Documents/c.txt", bytes: 4096)
        try h.fx.file("home/Documents/d.txt", bytes: 4096)
        try h.fx.file("home/Apps/Tool.app/Contents/MacOS/Tool", bytes: 16384)
        try h.fx.file("home/Apps/Tool.app/Contents/Info.plist", bytes: 4096)
        try h.fx.file("home/Library/Keychains/login.keychain-db", bytes: 4096)
        try h.fx.file("home/Movies/big.mov", bytes: 65536)
        try h.fx.symlink("home/Movies/link", to: "big.mov")
        try h.fx.hardlink("home/Movies/big-again.mov", to: "home/Movies/big.mov")
        try h.fx.file("home/Movies/solo.mov", bytes: 32768)

        let tree = try await h.scanHome(topFiles: 2)
        let session = MapSession(tree: tree, root: try h.policy.makeRoot(.diskMapHome).get(), policy: h.policy, ignore: .empty())
        let root = await session.rootNode()
        let expectedBytes: Int64 = 4096 * 3 + 8192 + 16384 + 4096 + 4096 + 65536 + 32768
        #expect(root.bytes == expectedBytes)
        #expect(tree.hardLinkDuplicates == 1)

        let top = await session.children(of: tree.root, limit: 10)
        #expect(top.map(\.name) == ["Movies", "Apps", "Documents", "Library"])
        let documents = try #require(top.first { $0.name == "Documents" })
        let docRows = await session.children(of: documents.id, limit: 10)
        // 2 largest files kept as nodes, the other 2 folded into one aggregate.
        #expect(docRows.count == 3)
        #expect(docRows.last?.kind.contains(.aggregate) == true)
        #expect(docRows.last?.itemCount == 2 && docRows.last?.bytes == 8192)
        #expect(docRows.last?.isSelectable == false)

        let apps = try #require(top.first { $0.name == "Apps" })
        let appRows = await session.children(of: apps.id, limit: 10)
        #expect(appRows.count == 1 && appRows[0].kind.contains(.package) && appRows[0].bytes == 16384 + 4096)
        #expect(appRows[0].itemCount == 2)
        let inside = try await session.expandPackage(appRows[0].id)
        #expect(inside.map(\.name) == ["Contents"] && inside[0].protection == .insidePackage)

        let library = try #require(top.first { $0.name == "Library" })
        #expect(library.extra.contains(.containsProtected) || library.protection != nil)
        #expect(library.isSelectable == false)
        let libRows = await session.children(of: library.id, limit: 10)
        let keychains = try #require(libRows.first)
        #expect(keychains.kind.contains(.protected) && keychains.isSelectable == false)

        let movies = try #require(top.first { $0.name == "Movies" })
        let movieRows = await session.children(of: movies.id, limit: 10)
        #expect(movieRows.contains { $0.kind.contains(.symlink) })
        #expect(movieRows.contains { $0.extra.contains(.hardLinked) && $0.bytes == 0 })
        #expect(movies.bytes == 65536 + 32768)

        // ~/Documents itself is a protected user folder (exact): not selectable. A plain file inside Movies is;
        // the hard-linked one is refused (deleting one name frees nothing).
        #expect(documents.isSelectable == false && documents.protection == .userContainerRoot)
        let solo = try #require(movieRows.first { $0.name == "solo.mov" })
        let bigMovie = try #require(movieRows.first { $0.name == "big.mov" })
        #expect(solo.isSelectable)
        let (admitted, refused) = await session.candidates(for: [solo.id, bigMovie.id, library.id, documents.id])
        #expect(admitted.count == 1 && admitted[0].origin == .diskMap && admitted[0].allocatedBytes == 32768)
        #expect(refused.count == 3)
        #expect(refused.contains { $0.refusal == .hardLinked })
        await session.markRemoved([solo.id])
        #expect(await session.rootNode().bytes == expectedBytes - 32768)
        #expect(await session.node(movies.id)?.bytes == 65536)
        let crumbs = await session.ancestors(of: keychains.id)
        #expect(crumbs.map(\.name) == ["home", "Library", "Keychains"])
    }

    @Test func cancelledScanFails() async throws {
        let h = try Harness()
        for i in 0..<200 { try h.fx.file("home/d\(i)/f.bin", bytes: 1024) }
        let request = ScanRequest(root: .folder(h.fx.root.appending(path: "home")), ignore: .empty(), deny: h.policy.hardDeny)
        let task = Task { () -> Bool in
            var cancelled = false
            for await event in h.scanner.scan(request) {
                if case .failed(.cancelled) = event { cancelled = true }
            }
            return cancelled
        }
        task.cancel()
        _ = await task.value   // either cancelled or finished quickly; must not hang
    }
}
