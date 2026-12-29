import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Sample data")
struct SampleDataTests {
    @Test("junk rows, the tree and the category totals agree")
    func junkRowsMatchTheTree() throws {
        let world = FakeWorld()
        let result = Fixture.junk(world)
        #expect(result.totalBytes > 30_000_000_000)
        for category in result.categories {
            #expect(category.totalBytes == category.items.reduce(0) { $0 + $1.allocatedBytes }, "\(category.id)")
            #expect(category.smartSelectedBytes
                    == category.items.filter(\.isSmartSelected).reduce(0) { $0 + $1.allocatedBytes })
            // Folder-less tool rows (local snapshots) name no file in the tree.
            let folderless = world.sample.catalog.first { $0.id == category.id }.map(JunkScanner.isFolderlessTool) ?? false
            for item in category.items where !folderless {
                let size = try #require(world.size(of: item.candidate.path), "\(item.candidate.path)")
                #expect(item.allocatedBytes == size.bytes, "\(item.candidate.path)")
                #expect(item.fileCount == size.files, "\(item.candidate.path)")
            }
        }
        // A path is owned by exactly one category.
        let paths = result.categories.flatMap(\.items).map(\.candidate.path)
        #expect(Set(paths).count == paths.count)
    }

    @Test("the start-up disk map adds up to used + purgeable")
    func diskMapMatchesVolumeUsage() async throws {
        let world = FakeWorld()
        let tree = Fixture.tree(world)
        let usage = try await FakeVolumes(world: world).usage(for: URL(filePath: "/"))
        #expect(Fixture.bytes(tree, tree.root) == usage.used + usage.purgeable)
        #expect(usage.used + usage.purgeable + usage.free == usage.total)
        let home = try #require(Fixture.node(tree, "~"))
        #expect(Fixture.bytes(tree, home) == world.size(of: Fixture.sample.home)?.bytes)
        let ssd = try #require(Fixture.node(tree, "/Volumes/백업 SSD"))
        #expect(tree.nodes[Int(ssd)].kind.contains(.mountPoint) && Fixture.bytes(tree, ssd) == 0)
    }

    @Test("every junk folder shows in the disk map with the same size")
    func junkRowsShowInTheDiskMap() throws {
        let world = FakeWorld()
        let tree = Fixture.tree(world)
        let folders = Fixture.junk(world).categories.flatMap(\.items)
            .filter { world.item(at: $0.candidate.path)?.isContainer == true && !$0.candidate.path.hasPrefix("/Volumes/") }
        #expect(folders.count > 20)
        for item in folders {
            let node = try #require(Fixture.node(tree, item.candidate.path), "\(item.candidate.path)")
            #expect(Fixture.bytes(tree, node) == item.allocatedBytes, "\(item.candidate.path)")
        }
    }

    @Test("last-scan summaries are what the fake engines find now")
    func lastScansMatchTheEngines() async throws {
        let world = FakeWorld()
        let summaries = try await Services.fake(world: world).lastScans.load()
        let enabled = world.sample.catalog.filter(\.enabledByDefault).map(\.id)
        let junk = FakeJunkScanner(world: world).result(for: Fixture.junkRequest(world, categories: enabled))
        let cleanup = try #require(summaries.first { $0.module == .cleanup })
        #expect(cleanup.totalBytes == junk.totalBytes)
        #expect(cleanup.itemCount == junk.categories.reduce(0) { $0 + $1.items.count })
        let smart = try #require(summaries.first { $0.module == .checkup })
        #expect(smart.totalBytes == junk.smartSelectedBytes)
        let lens = try #require(summaries.first { $0.module == .spaceMap })
        let tree = Fixture.tree(world)
        #expect(lens.totalBytes == Fixture.bytes(tree, tree.root))
        #expect(summaries.allSatisfy { $0.finishedAt < world.now })
    }

    @Test("the Cleanup categories all have rows")
    func cleanupCategoriesArePopulated() async throws {
        let world = FakeWorld()
        await Fixture.registerVolumes(world)
        let result = Fixture.junk(world)
        for id in ["userCaches", "userLogs", "xcodeDerivedData", "xcodeArchives", "xcodeDeviceSupport",
                   "simulatorCaches", "xcodePreviews", "userTrash", "volumeTrash", "mailDownloads", "iosBackups",
                   "devHomebrew", "devNode", "devPython", "devJVM", "devApple", "devEditors", "devContainers",
                   "devModelDownloads", "devPackageStores", "savedState", "httpStorages", "brokenPreferences",
                   "brokenLaunchAgents"] {
            let category = try Fixture.category(result, id)
            #expect(!category.items.isEmpty, "\(id) is empty")
            #expect(category.access == .readable, "\(id)")
        }
        #expect(world.sample.catalog.map(\.id) == GlintJunkCatalog.catalog.map(\.id))
    }

    @Test("a believable Mac: real app caches, installers, large files, an iOS backup, Korean and English names")
    func believableSample() throws {
        let world = FakeWorld()
        for p in ["~/Library/Caches/com.apple.Safari", "~/Library/Caches/Google", "~/Library/Caches/JetBrains",
                  "~/Library/Developer/Xcode/DerivedData/Glint-fqjzexkbhxwuvbcbmcmvbvdjdkqh", "~/Downloads/Docker.dmg",
                  "~/Downloads/node-v22.12.0.pkg", "~/Downloads/사진 백업 2025.zip",
                  "~/Library/Application Support/MobileSync/Backup/00008110-001A2B3C4D5E6F7A",
                  "/Applications/Google Chrome.app", "/Applications/Xcode.app"] {
            #expect(world.item(at: Fixture.path(p)) != nil, "\(p)")
        }
        let names = Fixture.sample.items.map(\.name)
        #expect(names.contains { $0.unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } })
        #expect(names.contains { $0.hasPrefix("Screenshot") })
        let large = Fixture.sample.items.filter { $0.kind == .file && $0.bytes >= 1_000_000_000 }
        #expect(large.count >= 5)
        let backup = try #require(Fixture.item(Fixture.junk(world), "iosBackups", "00008110-001A2B3C4D5E6F7A"))
        #expect(backup.allocatedBytes == 38_400_000_000 && backup.uncheckedReason == .highRisk)
    }

    @Test("two fresh worlds are identical")
    func deterministic() {
        let a = FakeWorld(), b = FakeWorld()
        #expect(Fixture.junk(a) == Fixture.junk(b))
        let ta = Fixture.tree(a), tb = Fixture.tree(b)
        #expect(ta.nodes.map(\.allocatedBytes) == tb.nodes.map(\.allocatedBytes))
        #expect(ta.fileIDs == tb.fileIDs && ta.names == tb.names)
        #expect(a.nextUUID() == b.nextUUID())
    }

    @Test func inodesAreUnique() {
        let world = FakeWorld()
        let fs = world.fileSystem
        let inodes = fs.items.values.map(\.inode)
        #expect(Set(inodes).count == inodes.count)
        #expect(!inodes.contains(0))
    }

    @Test("the external volumes' usage comes from their items")
    func externalUsage() async throws {
        let world = FakeWorld()
        let ssd = try #require(world.sample.volumes.first { $0.name == "백업 SSD" })
        let usage = try await FakeVolumes(world: world).usage(for: ssd.url)
        #expect(usage.total - usage.available == world.size(of: ssd.mount)!.bytes + ssd.unscanned)
        let tree = FakeDiskScanner(world: world).tree(for: ScanRequest(root: .volume(ssd.url), fullDiskAccess: .granted,
                                                                       ignore: world.ignoreMatcher, deny: []))
        #expect(Fixture.bytes(tree, tree.root) == usage.used + usage.purgeable)
    }
}
