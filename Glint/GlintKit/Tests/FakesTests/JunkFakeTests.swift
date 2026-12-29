import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Fake junk scanner")
struct JunkFakeTests {
    @Test("user caches: smart selection follows the catalog rules and the running apps")
    func userCachesSelection() throws {
        let world = FakeWorld()
        let result = Fixture.junk(world, categories: ["userCaches"])
        func reason(_ name: String) throws -> UncheckedReason? {
            try #require(Fixture.item(result, "userCaches", name), "\(name)").uncheckedReason
        }
        #expect(try reason("com.apple.dt.Xcode") == .appleItem)
        #expect(Fixture.item(result, "userCaches", "Google") == nil) // browser category owns the profile cache
        let browser = Fixture.junk(world, categories: ["browserChrome"])
        #expect(try #require(Fixture.item(browser, "browserChrome", "Cache")).uncheckedReason == .ownerRunning)
        #expect(try reason("com.microsoft.VSCode.ShipIt") == .needsReview)
        #expect(try reason("com.tinyspeck.slackmacgap") == .ownerRunning)  // Slack is running
        #expect(try reason("com.kakao.KakaoTalkMac") == .ownerRunning)     // container cache, KakaoTalk running
        #expect(try reason("com.apple.Notes") == .appleItem)
        #expect(try reason("com.google.SoftwareUpdate") == nil)   // vendor matching needs a bare hint
        let zoom = try #require(Fixture.item(result, "userCaches", "us.zoom.xos"))
        #expect(zoom.isSmartSelected && zoom.allocatedBytes == 380_000_000 && zoom.fileCount == 640)
        #expect(zoom.candidate.ownerHint?.bundleIDs == ["us.zoom.xos"] && !zoom.candidate.mustRemovePermanently)
        #expect(zoom.candidate.preferredDisposal == .removePermanently)
        #expect(zoom.candidate.origin == .junk(category: "userCaches"))
        // Spotify's app is ignored by bundle ID: its cache is skipped, not refused.
        #expect(Fixture.item(result, "userCaches", "com.spotify.client") == nil)
        #expect(try Fixture.category(result, "userCaches").refused.allSatisfy { !$0.path.hasSuffix("com.spotify.client") })
    }

    @Test("hidden names are never offered; ignored and foreign items are refused")
    func hiddenAndRefused() throws {
        let world = FakeWorld()
        let caches = try Fixture.category(Fixture.junk(world, categories: ["userCaches"]), "userCaches")
        let names = Set(caches.items.map(\.displayName))
        for hidden in ["CloudKit", "com.jaewoolee.Glint", "Homebrew", "JetBrains", "pip", "CocoaPods", "Yarn",
                       "com.apple.Safari", "org.swift.swiftpm"] {
            #expect(!names.contains(hidden), "\(hidden) was offered")
        }
        let refusals = Dictionary(uniqueKeysWithValues: caches.refused.map { (FakePath.name($0.path), $0.refusal) })
        #expect(refusals["com.figma.Desktop"] == .ignoredByUser)
        #expect(refusals["com.microsoft.autoupdate.helper"] == .otherOwner)
        #expect(caches.refusedCount == caches.refused.count)
    }

    @Test("logs: recent ones wait, Glint's own crash reports are hidden")
    func logs() throws {
        let world = FakeWorld()
        let result = Fixture.junk(world, categories: ["userLogs"])
        let logs = try Fixture.category(result, "userLogs")
        #expect(Fixture.item(result, "userLogs", "zoom.us")?.isSmartSelected == true)
        #expect(Fixture.item(result, "userLogs", "Xcode-2026-09-30-174501.ips")?.isSmartSelected == true)
        #expect(!logs.items.contains { $0.displayName.hasPrefix("Glint") || $0.displayName == "DiagnosticReports" })
        #expect(!logs.items.contains { $0.displayName == "JetBrains" })   // owned by devEditors
    }

    @Test("developer caches: one row per tool folder, sized from the tree")
    func devCaches() throws {
        let world = FakeWorld()
        let result = Fixture.junk(world)
        let brew = try #require(Fixture.item(result, "devHomebrew", "Homebrew"))
        #expect(brew.allocatedBytes == 2_050_000_000 + 1_260_000_000 + 38_000_000 + 12_000_000)
        #expect(brew.isSmartSelected && brew.candidate.root.canonicalPath == Fixture.path("~/Library/Caches"))
        #expect(Set(try Fixture.category(result, "devNode").items.map(\.displayName))
                == ["_cacache", "Yarn", "ms-playwright"])
        #expect(Fixture.item(result, "devModelDownloads", "hub")?.uncheckedReason == .needsReview)
        #expect(Fixture.item(result, "devEditors", "JetBrains")?.isSmartSelected == true)
        #expect(Fixture.item(result, "devContainers", "log") != nil)
    }

    @Test("Xcode: DerivedData selected, module cache hidden, archives high risk, recent device support waits")
    func xcode() throws {
        let world = FakeWorld()
        let result = Fixture.junk(world)
        let derived = try Fixture.category(result, "xcodeDerivedData")
        #expect(derived.items.count == 3 && derived.items.allSatisfy { $0.isSmartSelected })
        #expect(!derived.items.contains { $0.displayName == "ModuleCache.noindex" })
        #expect(try Fixture.category(result, "xcodeArchives").items.allSatisfy { $0.uncheckedReason == .highRisk })
        #expect(Fixture.item(result, "xcodeDeviceSupport", "iPhone17,1 26.0 (23A341)")?.uncheckedReason == .tooRecent)
        #expect(Fixture.item(result, "xcodeDeviceSupport", "iPhone16,2 18.6 (22G86)")?.isSmartSelected == true)
    }

    @Test("Trash: opt-in only, and never what Glint itself trashed within 30 days")
    func trash() async throws {
        let world = FakeWorld()
        let before = try Fixture.category(Fixture.junk(world, categories: ["userTrash"]), "userTrash")
        #expect(before.items.count == 4 && before.items.allSatisfy { $0.uncheckedReason == .optInRequired })
        let optedIn = try Fixture.category(Fixture.junk(world, categories: ["userTrash"], includeTrash: true), "userTrash")
        #expect(optedIn.items.allSatisfy { $0.isSmartSelected })
        #expect(optedIn.smartSelectedBytes == optedIn.totalBytes)

        // Trash a cache through the fake disposal: it moves into ~/.Trash and is never recommended for 30 days.
        _ = try await Fixture.run(world, try Fixture.candidates(world, "userCaches", ["us.zoom.xos"]),
                                  alwaysTrash: true)
        let after = Fixture.junk(world, categories: ["userTrash"], includeTrash: true)
        let moved = try #require(Fixture.item(after, "userTrash", "us.zoom.xos"))
        #expect(moved.uncheckedReason == .trashedByGlintRecently && moved.allocatedBytes == 380_000_000)
        #expect(moved.candidate.mustRemovePermanently)
        world.advance(by: .seconds(31 * 86_400))
        let later = Fixture.junk(world, categories: ["userTrash"], includeTrash: true)
        #expect(Fixture.item(later, "userTrash", "us.zoom.xos")?.isSmartSelected == true)

        // Emptying the Trash never goes back through the Trash, even with alwaysTrash on.
        let trashItems = try #require(later.categories.first).items.map(\.candidate)
        let plan = await FakeDisposal(world: world).plan(trashItems, module: .cleanup, settings: DisposalSettings())
        #expect(plan.items.allSatisfy { $0.method == .removePermanently } && plan.trashBoundBytes == 0)
    }

    @Test("mounted volume Trash, Mail downloads and iOS backups")
    func appDataAndVolumeTrash() async throws {
        let world = FakeWorld()
        #expect(try Fixture.category(Fixture.junk(world), "volumeTrash").items.isEmpty)   // no volume registered yet
        await Fixture.registerVolumes(world)
        let result = Fixture.junk(world)
        let volume = try #require(Fixture.item(result, "volumeTrash", "프로젝트 백업 (이전).zip"))
        #expect(volume.candidate.root.canonicalPath == "/Volumes/백업 SSD/.Trashes/501")
        #expect(volume.candidate.root.volume.fsTypeName == "exfat")
        let mail = try Fixture.category(result, "mailDownloads")
        #expect(mail.items.count == 5)
        #expect(Fixture.item(result, "mailDownloads", "계약서_최종본.docx")?.uncheckedReason == .tooRecent)
        #expect(Fixture.item(result, "mailDownloads", "회의자료.zip")?.isSmartSelected == true)
        #expect(mail.items.allSatisfy { $0.candidate.preferredDisposal == .moveToTrash })
    }

    @Test("an ignored category comes back empty and readable")
    func ignoredCategory() async throws {
        let world = FakeWorld()
        try await FakeIgnoreStore(world: world).add([IgnoreRule(addedFrom: .cleanup, target: .category("userLogs"))])
        let logs = try Fixture.category(Fixture.junk(world, categories: ["userLogs"]), "userLogs")
        #expect(logs.items.isEmpty && logs.access == .readable && logs.refusedCount == 0)
    }

    @Test("removed items disappear from the next scan")
    func disposalShowsInLaterScans() async throws {
        let world = FakeWorld()
        let candidates = try Fixture.candidates(world, "xcodeDerivedData",
                                                ["Tidy-bxqkzjgnhfmwrcdvtloaeypuisx",
                                                 "SwiftUIPlayground-axhgqkrwtyzmfbdcnplevujosi"])
        let before = try Fixture.category(Fixture.junk(world), "xcodeDerivedData")
        _ = try await Fixture.run(world, candidates)
        let after = try Fixture.category(Fixture.junk(world), "xcodeDerivedData")
        #expect(after.items.map(\.displayName) == ["Glint-fqjzexkbhxwuvbcbmcmvbvdjdkqh"])
        #expect(before.totalBytes - after.totalBytes == 1_940_000_000 + 640_000_000)
    }

    @Test("the catalog is the real one; categories come back in catalog order")
    func catalogOrder() async throws {
        let world = FakeWorld()
        let scanner = FakeJunkScanner(world: world)
        #expect(scanner.catalog.map(\.id) == GlintJunkCatalog.catalog.map(\.id))
        let ids = ["iosBackups", "userCaches", "devHomebrew"]
        let events = try await collect(scanner.scan(Fixture.junkRequest(world, categories: ids)))
        guard case .finished(let result) = events.last else { Issue.record("no result"); return }
        #expect(result.categories.map(\.id) == GlintJunkCatalog.catalog.map(\.id).filter(ids.contains))
    }
}
