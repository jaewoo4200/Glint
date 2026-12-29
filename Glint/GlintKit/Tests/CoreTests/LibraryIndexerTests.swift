import Foundation
@testable import GlintCore
import Testing

@Suite struct LibraryIndexerTests {
    @Test func inaccessibleProgramsAreUnknownRatherThanMissing() throws {
        #expect(LibraryIndexer.existenceAfterFailure(EACCES) == nil)
        #expect(LibraryIndexer.existenceAfterFailure(EPERM) == nil)
        #expect(LibraryIndexer.existenceAfterFailure(EIO) == nil)
        #expect(LibraryIndexer.existenceAfterFailure(ELOOP) == nil)
        #expect(LibraryIndexer.existenceAfterFailure(ENOENT) == false)
        #expect(LibraryIndexer.existenceAfterFailure(ENOTDIR) == false)
        let fx = try Fixture()
        let file = try fx.file("program")
        #expect(LibraryIndexer.programExists(at: file.path) == true)
        #expect(LibraryIndexer.programExists(at: file.appending(path: "missing").path) == false)
    }

    @Test func listsEveryLocationAndParsesJobs() async throws {
        let fx = try Fixture()
        try fx.file("home/Library/Caches/com.a/x", bytes: 10)
        try fx.file("home/Library/Caches/.DS_Store", bytes: 10)
        try fx.file("home/.zshrc", bytes: 10)
        try fx.file("home/Documents/visible.txt", bytes: 10)
        try LibraryFixture.plist(fx, "home/Library/LaunchAgents/com.a.agent.plist",
                                 ["Label": "com.a.agent", "ProgramArguments": ["true", "--flag"], "AssociatedBundleIdentifiers": "com.a"])
        try LibraryFixture.plist(fx, "home/Library/LaunchAgents/empty.plist", [:])
        try fx.file("home/Library/LaunchAgents/notes.txt", bytes: 10)
        let index = await LibraryIndexer(environment: fx.environment(), includeReceipts: false).build(fullDiskAccess: .granted)

        let caches = index.entries.filter { $0.location == .caches }
        #expect(caches.map(\.name) == ["com.a"] && caches[0].isDirectory && caches[0].ownerUID == getuid())
        #expect(index.entries.filter { $0.location == .dotfiles }.map(\.name) == [".zshrc"])
        #expect(index.access[.caches] == .readable && index.access[.cookies] == .absent)
        #expect(index.launchdJobs.count == 2)
        let job = try #require(index.launchdJobs.first { $0.label == "com.a.agent" })
        #expect(job.firstArgument == "/usr/bin/true" && job.programExists == true && job.associatedBundleIDs == ["com.a"])
        #expect(job.domain == .gui(uid: getuid()) && !job.isPlaceholder)
        let empty = try #require(index.launchdJobs.first { $0.label == "empty" })
        #expect(empty.isPlaceholder)
        #expect(index.receipts.receipts.isEmpty)
    }

    @Test func fullDiskAccessGatesConsentLocations() async throws {
        let fx = try Fixture()
        try fx.file("home/Library/Containers/com.a/Data/x", bytes: 10)
        let index = await LibraryIndexer(environment: fx.environment(), includeReceipts: false).build(fullDiskAccess: .denied)
        #expect(index.access[.containers] == .tccDenied)
        #expect(index.entries.contains { $0.location == .containers && $0.name == "com.a" })   // listed by name only
    }

    @Test func receiptsJoinBOMPathsToTheInstallPrefix() async throws {
        let fx = try Fixture()
        let plist = fx.root.appending(path: "receipts/com.vendor.tool.pkg.plist")
        try LibraryFixture.plist(fx, "receipts/com.vendor.tool.pkg.plist",
                                 ["PackageIdentifier": "com.vendor.tool.pkg", "InstallPrefixPath": "Applications",
                                  "InstallDate": Date(timeIntervalSince1970: 1_700_000_000)])
        try fx.file("Applications/Tool.app/Contents/Info.plist", bytes: 10)
        let root = fx.canonicalRoot
        let indexer = LibraryIndexer(environment: fx.environment(), bomLister: { bom in
            #expect(bom.hasSuffix("com.vendor.tool.pkg.bom"))
            return [".", "./Tool.app", "./Tool.app/Contents/Info.plist", "./Tool.app/Contents/MacOS/Tool"]
        })
        let receipt = try #require(await indexer.receipt(plistURL: plist))
        #expect(receipt.id == "com.vendor.tool.pkg" && receipt.location == "Applications")
        #expect(receipt.sampleLeafPaths == ["/Applications/Tool.app", "/Applications/Tool.app/Contents/Info.plist", "/Applications/Tool.app/Contents/MacOS/Tool"])
        #expect(!receipt.isLive)   // the fixture's /Applications is not the real one
        _ = root
    }
}
