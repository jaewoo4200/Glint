import Foundation
import GlintCore
import Testing

/// IgnoreListStore (fails closed) and JSONDocumentStore (falls back to the default), both in a fixture folder.
@Suite struct PlatformStoreTests {
    static let addedAt = Date(timeIntervalSince1970: 1_792_000_000.25)

    static func corruptCopies(of url: URL) throws -> [URL] {
        let dir = url.deletingLastPathComponent()
        return try FileManager.default.contentsOfDirectory(atPath: dir.path(percentEncoded: false))
            .filter { $0.hasPrefix(url.lastPathComponent + ".corrupt-") }
            .map { dir.appending(path: $0) }
    }

    // MARK: IgnoreListStore

    @Test func ignoreListRoundTrip() async throws {
        let fx = try Fixture()
        let url = fx.root.appending(path: "support/ignore-list.json")
        let store = IgnoreListStore(url: url)
        #expect(try await store.load().rules.isEmpty)   // no file yet: an empty list, not an error

        let cache = try fx.file("home/Library/Caches/com.example.app/blob")
        let rules = [
            IgnoreRule(addedFrom: .cleanup, target: .path(cache.path(percentEncoded: false)), addedAt: Self.addedAt,
                       note: "keep"),
            IgnoreRule(addedFrom: .applications, target: .bundleID("com.example.app"), addedAt: Self.addedAt),
            IgnoreRule(addedFrom: .cleanup, target: .category("xcodeJunk"), addedAt: Self.addedAt),
            IgnoreRule(addedFrom: .clutter, target: .namePattern(.suffix(".sparsebundle")), addedAt: Self.addedAt),
        ]
        try await store.add(rules)
        #expect(FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))

        let reloaded = try await IgnoreListStore(url: url).load()
        #expect(reloaded.rules == rules)
        #expect(reloaded.isIgnored(path: cache.path(percentEncoded: false)))
        #expect(reloaded.isIgnored(bundleID: "COM.example.APP"))
        #expect(reloaded.isIgnored(category: "xcodeJunk"))

        try await store.remove(ids: [rules[1].id])
        #expect(try await store.load().rules.map(\.id) == [rules[0].id, rules[2].id, rules[3].id])
        try await store.removeAll(addedFrom: .cleanup)
        #expect(try await store.load().rules.map(\.id) == [rules[3].id])
    }

    @Test func ignoreListDedupesOnTarget() async throws {
        let fx = try Fixture()
        let store = IgnoreListStore(url: fx.root.appending(path: "ignore-list.json"))
        let first = IgnoreRule(addedFrom: .cleanup, target: .path("/Users/me/Library/Caches/Foo"))
        try await store.add([first])
        try await store.add([
            IgnoreRule(addedFrom: .spaceMap, target: .path("/users/ME/library/caches/foo")),   // same path, folded
            IgnoreRule(addedFrom: .cleanup, target: .bundleID("com.example.App")),
            IgnoreRule(addedFrom: .cleanup, target: .bundleID("com.example.app")),             // same batch
            IgnoreRule(addedFrom: .cleanup, target: .namePattern(.prefix("Foo"))),
            IgnoreRule(addedFrom: .cleanup, target: .namePattern(.suffix("Foo"))),             // different kind: kept
        ])
        let rules = try await store.load().rules
        #expect(rules.count == 4)
        #expect(rules.first?.id == first.id)
        #expect(rules.filter { if case .bundleID = $0.target { true } else { false } }.count == 1)
    }

    @Test func corruptIgnoreListFailsClosedAndIsKept() async throws {
        let fx = try Fixture()
        let url = fx.root.appending(path: "ignore-list.json")
        let garbage = Data(#"{"version":1,"rules":[{"id":"not-a-uuid""#.utf8)
        try garbage.write(to: url)
        let store = IgnoreListStore(url: url)

        await #expect(throws: GlintError.ignoreListUnavailable(path: url.path(percentEncoded: false))) {
            _ = try await store.load()
        }
        let copies = try Self.corruptCopies(of: url)
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: copies[0]) == garbage)
        #expect(try Data(contentsOf: url) == garbage)   // the original stays: the next load fails closed again

        // Still closed: loads and every mutation throw, nothing is overwritten, no second copy of the same bytes.
        await #expect(throws: GlintError.self) { _ = try await store.load() }
        await #expect(throws: GlintError.self) {
            try await store.add([IgnoreRule(addedFrom: .cleanup, target: .category("userCaches"))])
        }
        await #expect(throws: GlintError.self) { try await store.removeAll(addedFrom: .cleanup) }
        #expect(try Data(contentsOf: url) == garbage)
        #expect(try Self.corruptCopies(of: url).count == 1)
        #expect(await store.missingTargets().isEmpty)

        // Reset is the way out: an empty list, the bad file still kept as its copy.
        try await store.reset()
        #expect(try await store.load().rules.isEmpty)
        #expect(try Self.corruptCopies(of: url).count == 1)
    }

    @Test func unknownIgnoreListVersionFailsClosed() async throws {
        let fx = try Fixture()
        let url = fx.root.appending(path: "ignore-list.json")
        try Data(#"{"version":99,"rules":[]}"#.utf8).write(to: url)
        await #expect(throws: GlintError.self) { _ = try await IgnoreListStore(url: url).load() }
    }

    @Test func missingTargetsUsesLstat() async throws {
        let fx = try Fixture()
        let store = IgnoreListStore(url: fx.root.appending(path: "ignore-list.json"))
        let present = try fx.file("home/present.txt")
        try fx.symlink("home/dangling", to: fx.root.appending(path: "home/nowhere").path(percentEncoded: false))
        let kept = IgnoreRule(addedFrom: .cleanup, target: .path(present.path(percentEncoded: false)))
        let dangling = IgnoreRule(addedFrom: .cleanup, target: .path(fx.root.appending(path: "home/dangling").path(percentEncoded: false)))
        let gone = IgnoreRule(addedFrom: .cleanup, target: .path(fx.root.appending(path: "home/gone/file").path(percentEncoded: false)))
        let notAPath = IgnoreRule(addedFrom: .cleanup, target: .bundleID("com.example.gone"))
        try await store.add([kept, dangling, gone, notAPath])
        // A dangling symlink still exists for lstat; only the vanished path is reported.
        #expect(await store.missingTargets() == [gone.id])
    }

    // MARK: JSONDocumentStore

    @Test func documentStoreRoundTrip() async throws {
        let fx = try Fixture()
        let url = fx.root.appending(path: "support/last-scans.json")
        let store = JSONDocumentStore<[ModuleScanSummary]>(url: url, defaultValue: [])
        #expect(try await store.load().isEmpty)
        let value = [
            ModuleScanSummary(module: .cleanup, finishedAt: Self.addedAt, totalBytes: 1_234_567, itemCount: 42),
            ModuleScanSummary(module: .spaceMap, finishedAt: Self.addedAt.addingTimeInterval(60), totalBytes: 9, itemCount: 1),
        ]
        try await store.save(value)
        #expect(try await JSONDocumentStore<[ModuleScanSummary]>(url: url, defaultValue: []).load() == value)
        #expect(store.url == url)
    }

    @Test func corruptDocumentFallsBackToDefaultAndIsKept() async throws {
        let fx = try Fixture()
        let url = fx.root.appending(path: "last-scans.json")
        let garbage = Data("[{\"module\": \"nope\"".utf8)
        try garbage.write(to: url)
        let fallback = [ModuleScanSummary(module: .checkup, finishedAt: Self.addedAt, totalBytes: 0, itemCount: 0)]
        let store = JSONDocumentStore<[ModuleScanSummary]>(url: url, defaultValue: fallback)

        #expect(try await store.load() == fallback)
        let copies = try Self.corruptCopies(of: url)
        #expect(copies.count == 1)
        #expect(try Data(contentsOf: copies[0]) == garbage)
        #expect(!FileManager.default.fileExists(atPath: url.path(percentEncoded: false)))

        // A second load sees no file (default again, no new copy); a save starts a clean file.
        #expect(try await store.load() == fallback)
        #expect(try Self.corruptCopies(of: url).count == 1)
        try await store.save([])
        #expect(try await store.load().isEmpty)
    }
}
