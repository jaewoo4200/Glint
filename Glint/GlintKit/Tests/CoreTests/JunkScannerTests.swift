import Darwin
import Foundation
import GlintCore
import Testing

@Suite struct JunkScannerTests {
    static let catalog: [JunkCategoryDefinition] = [
        .init(id: "userCaches", group: "userJunk",
              roots: [.children(of: "~/Library/Caches", requiresFullDiskAccess: false),
                      .glob("~/Library/Containers/*/Data/Library/Caches/*", requiresFullDiskAccess: true)],
              risk: .low, disposal: .removePermanently, smartSelect: [.ownerNotRunning],
              hidden: [.prefix("CloudKit"), .exact("com.jaewoolee.Glint")],
              unchecked: [.prefix("com.apple.")]),
        .init(id: "userLogs", group: "userJunk",
              roots: [.children(of: "~/Library/Logs", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.notModifiedFor(days: 7)]),
        .init(id: "archives", group: "developer",
              roots: [.glob("~/Library/Developer/Xcode/Archives/*/*.xcarchive", requiresFullDiskAccess: false)],
              risk: .high, disposal: .moveToTrash, smartSelect: [.never]),
        .init(id: "locked", group: "userJunk",
              roots: [.children(of: "~/Locked/Inner", requiresFullDiskAccess: false)],
              risk: .low, disposal: .removePermanently, smartSelect: [.always]),
    ]

    struct Harness: Sendable {
        let fx: Fixture
        let scanner: JunkScanner
        init(now: @escaping @Sendable () -> Date = { Date() }) throws {
            fx = try Fixture()
            let policy = SafetyPolicy(environment: fx.environment(), catalog: RootCatalog(junkRoots: JunkScannerTests.catalog.rootCatalog))
            scanner = JunkScanner(catalog: JunkScannerTests.catalog, policy: policy, now: now)
        }
        func results(_ categories: [String]) async -> [JunkCategoryResult] {
            var out: [JunkCategoryResult] = []
            let request = JunkScanRequest(categories: categories, ignore: .empty(), fullDiskAccess: .unknown)
            for await event in scanner.scan(request) {
                if case .categoryFinished(let r) = event { out.append(r) }
            }
            return out
        }
    }

    @Test func cachesChildrenAndContainerGlobAreItems() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Caches/com.vendor.App/data.bin", bytes: 8192)
        try h.fx.file("home/Library/Caches/com.apple.Safari/x.bin", bytes: 4096)
        try h.fx.file("home/Library/Caches/CloudKit/y.bin", bytes: 4096)
        try h.fx.file("home/Library/Caches/loose.tmp", bytes: 4096)
        try h.fx.file("home/Library/Containers/com.sand.Box/Data/Library/Caches/com.sand.Box/z.bin", bytes: 16384)
        try h.fx.file("home/Library/Containers/com.sand.Box/Data/Library/Caches/not-a-dir.txt", bytes: 100)
        try h.fx.file("home/Library/Containers/com.sand.Box/Data/Documents/keep.txt", bytes: 100)
        try h.fx.symlink("home/Library/Caches/alias", to: "../../Documents")

        let results = await h.results(["userCaches"])
        let r = try #require(results.first)
        #expect(r.access == .readable)
        let names = Set(r.items.map(\.displayName))
        #expect(names == ["com.vendor.App", "com.apple.Safari", "loose.tmp", "com.sand.Box", "not-a-dir.txt", "alias"])
        let vendor = try #require(r.items.first { $0.displayName == "com.vendor.App" })
        #expect(vendor.allocatedBytes == 8192 && vendor.fileCount == 1 && vendor.isSmartSelected)
        let apple = try #require(r.items.first { $0.displayName == "com.apple.Safari" })
        #expect(!apple.isSmartSelected && apple.uncheckedReason == .appleItem)
        let sandbox = try #require(r.items.first { $0.displayName == "com.sand.Box" })
        #expect(sandbox.candidate.relativeComponents == ["com.sand.Box", "Data", "Library", "Caches", "com.sand.Box"])
        #expect(sandbox.allocatedBytes == 16384)
        #expect(r.totalBytes == r.items.reduce(0) { $0 + $1.allocatedBytes })
        #expect(r.smartSelectedBytes == r.items.filter(\.isSmartSelected).reduce(0) { $0 + $1.allocatedBytes })
        #expect(r.items.first?.allocatedBytes == 16384)   // sorted by size
    }

    @Test func logsRespectModificationAge() async throws {
        let clock = Date()
        let h = try Harness(now: { clock })
        let old = try h.fx.file("home/Library/Logs/old.log", bytes: 4096)
        try h.fx.file("home/Library/Logs/fresh.log", bytes: 4096)
        let tenDaysAgo = clock.addingTimeInterval(-10 * 86_400)
        try FileManager.default.setAttributes([.modificationDate: tenDaysAgo], ofItemAtPath: old.path(percentEncoded: false))
        let r = try #require(await h.results(["userLogs"]).first)
        #expect(r.items.first { $0.displayName == "old.log" }?.isSmartSelected == true)
        let fresh = try #require(r.items.first { $0.displayName == "fresh.log" })
        #expect(!fresh.isSmartSelected && fresh.uncheckedReason == .tooRecent)
    }

    @Test func highRiskGlobItemsAreNeverPreselected() async throws {
        let h = try Harness()
        try h.fx.file("home/Library/Developer/Xcode/Archives/2026-01-01/App 1-1-26.xcarchive/Info.plist", bytes: 100)
        try h.fx.file("home/Library/Developer/Xcode/Archives/2026-01-01/notes.txt", bytes: 100)
        let r = try #require(await h.results(["archives"]).first)
        #expect(r.items.map(\.displayName) == ["App 1-1-26.xcarchive"])
        #expect(r.items[0].isSmartSelected == false && r.items[0].uncheckedReason == .highRisk)
        #expect(r.items[0].candidate.preferredDisposal == .moveToTrash)
    }

    @Test func deniedRootReportsAccessAndAbsentRootIsAbsent() async throws {
        let h = try Harness()
        let locked = try h.fx.dir("home/Locked")
        try h.fx.file("home/Locked/Inner/x.bin", bytes: 100)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path(percentEncoded: false))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: locked.path(percentEncoded: false)) }
        let results = await h.results(["locked", "userLogs"])
        #expect(results.first { $0.id == "locked" }?.access == .posixDenied)
        #expect(results.first { $0.id == "userLogs" }?.access == .absent)   // no ~/Library/Logs in this fixture
    }

    @Test func cancellationStopsEarlyButStillFinishes() async throws {
        let h = try Harness()
        for i in 0..<300 { try h.fx.file("home/Library/Caches/c\(i)/f.bin", bytes: 1024) }
        let request = JunkScanRequest(categories: ["userCaches", "userLogs"], ignore: .empty(), fullDiskAccess: .unknown)
        let task = Task { () -> Int in
            var finished = 0
            for await event in h.scanner.scan(request) {
                if case .finished = event { finished += 1 }
            }
            return finished
        }
        task.cancel()
        let finished = await task.value
        // The stream either ended by cancellation or finished once; it never hangs.
        #expect(finished <= 1)
    }

    @Test func ownerHintsFromCacheFolderNames() {
        let chrome = JunkScanner.ownerHint(forName: "com.google.Chrome")
        #expect(chrome.bundleIDs == ["com.google.chrome"] && chrome.vendorComponent == "google" && chrome.appNames == ["Chrome"])
        let google = JunkScanner.ownerHint(forName: "Google")
        #expect(google.bundleIDs.isEmpty && google.appNames == ["Google"])
    }
}
