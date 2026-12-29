import Foundation
@testable import GlintCore
import Testing

/// A catalog that reports a fixed list, enriched one app at a time.
struct StubCatalog: AppCataloging {
    let apps: [InstalledApp]
    let fails: Bool
    func scan() -> AsyncStream<AppCatalogEvent> {
        AsyncStream { continuation in
            continuation.yield(.listed(apps))
            if fails {
                continuation.yield(.failed(.permissionDenied(path: "/Applications", posixCode: EIO)))
            } else {
                for app in apps { continuation.yield(.updated(app)) }
                continuation.yield(.finished(count: apps.count))
            }
            continuation.finish()
        }
    }
    func app(forBundleID id: BundleID) async -> InstalledApp? { apps.first { $0.bundleID == id } }
    func changes() -> AsyncStream<[URL]> { AsyncStream { $0.finish() } }
}

@Suite struct AppsScannerTests {
    @Test func overviewFillsInFourSteps() async throws {
        let lib = try LibraryFixture()
        try lib.fx.file("home/Library/Caches/com.gone.app/x", bytes: 2048)
        try lib.fx.file("home/Library/Preferences/com.gone.app.plist", bytes: 100)
        try lib.fx.file("home/Downloads/Alpha 2.dmg", bytes: 5000)
        var old = lib.beta
        old.lastUsed = Date().addingTimeInterval(-400 * 86_400)
        let cache = JSONDocumentStore<AppCatalogCache>(url: lib.fx.root.appending(path: "support/app-catalog-cache.json"),
                                                       defaultValue: AppCatalogCache(apps: [], lastSeen: [:]))
        let scanner = AppsScanner(catalog: StubCatalog(apps: [lib.alpha, old], fails: false), resources: lib.finder(),
                                  installers: InstallerFinder(policy: lib.policy, appNames: { ["Alpha", "Beta"] }), cache: cache)
        var steps: [AppsOverview] = []
        for await overview in scanner.overview(ignore: .empty(), unusedDays: 180, fullDiskAccess: .granted) { steps.append(overview) }
        #expect(steps.count == 6)
        #expect(steps[0].appCount == 2 && steps[0].unusedAppIDs.isEmpty && steps[0].apps.count == 2 && !steps[0].catalogComplete)
        #expect(steps[1].catalogComplete && steps[1].apps.count == 2)
        #expect(steps[2].unusedAppIDs == [old.id])
        #expect(steps[3].leftovers.map(\.id) == ["com.gone.app"] && steps[3].leftovers[0].totalBytes == 0)
        #expect(steps[4].leftovers[0].totalBytes == 8192)   // sizes landed: two files, one 4 KB block each
        #expect(steps[5].isComplete && steps[5].installers.map { $0.url.lastPathComponent } == ["Alpha 2.dmg"])
        #expect(steps[5].installers[0].matchingAppName == "Alpha")
        let saved = try await cache.load()
        #expect(saved.apps.count == 2 && saved.lastSeen["com.example.alpha"] != nil && saved.lastSeen["com.example.alpha.helper"] != nil)
    }

    @Test func aFailedCatalogEndsTheOverview() async throws {
        let lib = try LibraryFixture()
        let scanner = AppsScanner(catalog: StubCatalog(apps: [lib.alpha], fails: true), resources: lib.finder(),
                                  installers: InstallerFinder(policy: lib.policy))
        var steps: [AppsOverview] = []
        for await overview in scanner.overview(ignore: .empty(), unusedDays: 180, fullDiskAccess: .granted) { steps.append(overview) }
        #expect(steps.count == 2 && steps.last?.isComplete == true && steps.last?.leftovers.isEmpty == true)
        #expect(steps.last?.catalogFailure != nil && steps.last?.catalogComplete == true)
    }
}
