import Foundation
import GlintCore
@testable import GlintFakes
import Testing

@Suite("Fake disk map")
struct DiskMapFakeTests {
    @Test("the start-up tree: synthetic buckets, mount points, protected stores, iCloud folders")
    func startupTreeShape() throws {
        let world = FakeWorld()
        let tree = Fixture.tree(world)
        #expect(tree.rootPath == "/" && tree.name(tree.root) == "/")
        let synthetic = Set(tree.synthetic.values)
        #expect(synthetic.isSuperset(of: [.otherVolumes, .unscanned, .otherFiles]))
        let photos = try #require(Fixture.node(tree, "~/Pictures/Photos Library.photoslibrary"))
        #expect(tree.nodes[Int(photos)].kind.isSuperset(of: [.directory, .package, .protected]))
        let pictures = try #require(Fixture.node(tree, "~/Pictures"))
        #expect(tree.nodes[Int(pictures)].extra.contains(.containsProtected))
        let sketch = try #require(Fixture.node(tree, "~/Documents/업무/앱 아이콘.sketch"))   // ignored by name
        #expect(tree.nodes[Int(sketch)].kind.contains(.protected))
        let desktop = try #require(Fixture.node(tree, "~/Desktop"))
        #expect(tree.cloudSyncedRoots.contains(desktop))
        let archive = try #require(Fixture.node(tree, "~/Documents/아카이브 2023.zip"))
        #expect(tree.nodes[Int(archive)].kind.contains(.dataless))
        #expect(tree.fileIDs.count == tree.nodes.count && tree.names.count > 0)
    }

    @Test("without Full Disk Access consent-gated folders stay closed and their bytes move to unscanned")
    func consentGating() throws {
        let world = FakeWorld()
        let open = Fixture.tree(world)
        let gated = Fixture.tree(world, Fixture.startupScan(world, fullDiskAccess: .unknown))
        #expect(Fixture.bytes(gated, gated.root) == Fixture.bytes(open, open.root))
        let containers = try #require(Fixture.node(gated, "~/Library/Containers"))
        #expect(gated.nodes[Int(containers)].extra.contains(.needsFullDiskAccess))
        #expect(Fixture.bytes(gated, containers) == 0 && gated.children(containers).isEmpty)
        #expect(gated.issues.needsFullDiskAccess >= 3)
        let unscanned = { (t: FileTree) in t.synthetic.first { $0.value == .unscanned }.map { Fixture.bytes(t, $0.key) } ?? 0 }
        #expect(unscanned(gated) - unscanned(open) == world.size(of: Fixture.path("~/Library/Containers"))!.bytes
                + world.size(of: Fixture.path("~/Library/Mail"))!.bytes
                + world.size(of: Fixture.path("~/Library/Safari"))!.bytes
                + world.size(of: Fixture.path("~/Library/Messages"))!.bytes
                + world.size(of: Fixture.path("~/Library/Group Containers"))!.bytes)
    }

    @Test("top files stay nodes, the rest folds into one aggregate")
    func topFilesFold() throws {
        let world = FakeWorld()
        let tree = Fixture.tree(world, Fixture.folderScan(world, "~/Downloads", topFiles: 3))
        #expect(Fixture.bytes(tree, tree.root) == world.size(of: Fixture.path("~/Downloads"))!.bytes)
        let files = tree.children(tree.root).filter { tree.nodes[Int($0)].kind.isEmpty }
        #expect(files.count == 3)
        #expect(Set(files.map(tree.name)) == ["사진 백업 2025.zip", "회의 녹화 2026-09-14.mov",
                                               "ubuntu-24.04.3-desktop-arm64.iso"])
        let aggregate = try #require(tree.children(tree.root).first { tree.nodes[Int($0)].kind.contains(.aggregate) })
        #expect(tree.synthetic[aggregate] == .otherFiles && tree.nodes[Int(aggregate)].itemCount > 5)
    }

    @Test("browsing: sorted rows with an aggregate past the limit, breadcrumbs, URLs, info")
    func browsing() async throws {
        let world = FakeWorld()
        let tree = Fixture.tree(world)
        let session = FakeDiskScanner(world: world).makeSession(tree, scanRoot: try Fixture.homeRoot(world),
                                                                ignore: world.ignoreMatcher)
        let home = try #require(Fixture.node(tree, "~"))
        let rows = await session.children(of: home, limit: 4)
        #expect(rows.count == 5)
        #expect(rows.dropLast().map(\.bytes) == rows.dropLast().map(\.bytes).sorted(by: >))
        #expect(rows.last?.id == FileTree.none && rows.last?.synthetic == .otherFiles && rows.last?.name == "")
        #expect(rows.reduce(0) { $0 + $1.bytes } == Fixture.bytes(tree, home))
        #expect(rows.first?.name == "Library" && rows.first?.protection == .userContainerRoot)

        let derived = try #require(Fixture.node(tree, "~/Library/Developer/Xcode/DerivedData"))
        let crumbs = await session.ancestors(of: derived)
        #expect(crumbs.map(\.name) == ["/", "Users", "jaewoo", "Library", "Developer", "Xcode", "DerivedData"])
        #expect(await session.url(of: derived)?.path(percentEncoded: false) == Fixture.path("~/Library/Developer/Xcode/DerivedData"))
        let derivedRows = await session.children(of: derived, limit: 10)
        #expect(derivedRows.allSatisfy { $0.isSelectable || $0.synthetic != nil })

        let mov = try #require(Fixture.node(tree, "~/Downloads/회의 녹화 2026-09-14.mov"))
        let info = try #require(await session.info(of: mov))
        #expect(info.allocatedBytes == 4_820_000_000 && info.kindDescription == "QuickTime movie")
        #expect(info.modified == world.sample.daysAgo(38) && info.cloud == .local && info.protection == nil)

        let desktopFile = try #require(Fixture.node(tree, "~/Desktop/프로젝트 제안서.key"))
        #expect(await session.node(desktopFile)?.cloud == .synced)
        let apps = try #require(Fixture.node(tree, "/Applications"))
        let appRows = await session.children(of: apps, limit: 20)
        #expect(appRows.first { $0.name == "Xcode.app" }?.protection == .rootOwned)
        #expect(appRows.first { $0.name == "Glint.app" }?.protection == .ownData)
    }

    @Test("candidates: deletable rows admitted, protected, synced and replaced rows refused")
    func candidates() async throws {
        let world = FakeWorld()
        let tree = Fixture.tree(world)
        let session = FakeDiskScanner(world: world).makeSession(tree, scanRoot: try Fixture.homeRoot(world),
                                                                ignore: world.ignoreMatcher)
        let iso = try #require(Fixture.node(tree, "~/Downloads/ubuntu-24.04.3-desktop-arm64.iso"))
        let photos = try #require(Fixture.node(tree, "~/Pictures/Photos Library.photoslibrary"))
        let synced = try #require(Fixture.node(tree, "~/Desktop/영수증 모음"))
        let replaced = try #require(Fixture.node(tree, "~/Downloads/Docker.dmg"))
        let outside = try #require(Fixture.node(tree, "/Users/Shared"))
        world.simulateReplace(at: Fixture.path("~/Downloads/Docker.dmg"))
        let (admitted, refused) = await session.candidates(for: [iso, photos, synced, replaced, outside])
        #expect(admitted.map(\.path) == [Fixture.path("~/Downloads/ubuntu-24.04.3-desktop-arm64.iso")])
        #expect(admitted.first?.origin == .diskMap && admitted.first?.preferredDisposal == .moveToTrash)
        #expect(admitted.first?.allocatedBytes == 3_050_000_000)
        let byName = Dictionary(uniqueKeysWithValues: refused.map { (FakePath.name($0.path), $0.refusal) })
        #expect(byName["Photos Library.photoslibrary"] == .containsProtected(Fixture.path("~/Pictures/Photos Library.photoslibrary")))
        #expect(byName["영수증 모음"] == .cloudSynced)
        #expect(byName["Docker.dmg"] == .changed("inode"))
        #expect(byName["Shared"] == .notBeneathRoot)
    }

    @Test("markRemoved subtracts up the chain; a package expands into view-only rows")
    func markRemovedAndExpand() async throws {
        let world = FakeWorld()
        let tree = Fixture.tree(world)
        let session = FakeMapSession(tree: tree, root: try Fixture.homeRoot(world), ignore: world.ignoreMatcher,
                                     world: world)
        let downloads = try #require(Fixture.node(tree, "~/Downloads"))
        let zip = try #require(Fixture.node(tree, "~/Downloads/사진 백업 2025.zip"))
        let rootBefore = await session.rootNode().bytes
        await session.markRemoved([zip])
        #expect(await session.node(downloads)?.bytes == Fixture.bytes(tree, downloads) - 6_340_000_000)
        #expect(await session.rootNode().bytes == rootBefore - 6_340_000_000)
        #expect(await session.node(zip)?.extra.contains(.removed) == true)

        let xcode = try #require(Fixture.node(tree, "/Applications/Xcode.app"))
        let rows = try await session.expandPackage(xcode)
        #expect(rows.allSatisfy { $0.extra.contains(.insidePackage) && $0.protection == .insidePackage && !$0.isSelectable })
        #expect(rows.reduce(0) { $0 + $1.bytes } == Fixture.bytes(tree, xcode))
        #expect(rows.first?.name == "Contents")
        let installer = try #require(Fixture.node(tree, "~/Downloads/Install macOS Tahoe.app"))
        let contents = try await session.expandPackage(installer)
        #expect(contents.map(\.name) == ["Contents"] && contents[0].bytes == 17_200_000_000)
        await #expect(throws: GlintError.self) { try await session.expandPackage(downloads) }
    }

    @Test("the external SSD scans on its own; a missing folder fails")
    func otherRoots() async throws {
        let world = FakeWorld()
        let ssd = URL(filePath: "/Volumes/백업 SSD", directoryHint: .isDirectory)
        let request = ScanRequest(root: .volume(ssd), fullDiskAccess: .granted, ignore: world.ignoreMatcher, deny: [])
        let events = try await collect(FakeDiskScanner(world: world).scan(request))
        guard case .finished(let tree) = events.last else { Issue.record("no tree"); return }
        #expect(tree.rootPath == "/Volumes/백업 SSD")
        let trashes = try #require(Fixture.node(tree, "/Volumes/백업 SSD/.Trashes"))
        #expect(tree.nodes[Int(trashes)].kind.contains(.protected))
        let missing = try await collect(FakeDiskScanner(world: world).scan(Fixture.folderScan(world, "~/Nowhere")))
        guard case .failed(.rootUnreadable(let code)) = missing.last else { Issue.record("expected failure"); return }
        #expect(code == ENOENT)
    }

    @Test("bubbles come from the real CirclePacker over a level's rows")
    func bubbles() async throws {
        let world = FakeWorld()
        let services = Services.fake(world: world)
        let tree = Fixture.tree(world)
        let session = services.disk.makeSession(tree, scanRoot: try Fixture.homeRoot(world), ignore: world.ignoreMatcher)
        let home = try #require(Fixture.node(tree, "~"))
        let rows = await session.children(of: home, limit: 30).filter { $0.id != FileTree.none }
        let layout = services.bubbles.layout(rows.map { BubbleInput(id: $0.id, bytes: $0.bytes) },
                                             options: BubbleLayoutOptions(side: 1000, maxBubbles: 12, minFraction: 0.005,
                                                                          padding: 0, nestDepth: 0, labelMinRadius: 30))
        #expect(!layout.bubbles.isEmpty && layout.bubbles.count <= 12)
        #expect(layout.enclosing == BubbleCircle(x: 500, y: 500, r: 500))
    }

    @Test("item sizes and reclaim estimates come from the tree")
    func sizing() async throws {
        let world = FakeWorld()
        let sizer = FakeItemSizer(world: world)
        let rows = await sizer.sizeChildren(of: Fixture.url("~/Library/Caches"), excluding: world.ignoreMatcher)
        #expect(!rows.contains { $0.url.lastPathComponent == "com.figma.Desktop" })   // ignored
        let spotify = try #require(rows.first { $0.url.lastPathComponent == "com.spotify.client" })
        #expect(spotify.allocated == 2_140_000_000 && spotify.fileCount == 1_850 && spotify.newestModification != nil)
        let sized = await sizer.size(of: [Fixture.url("~/.npm"), Fixture.url("~/missing")])
        #expect(sized[0].allocated == 2_310_000_000 + 96_000_000 + 4_000_000 && sized[1].unreadable == 1)
        let estimate = await FakeReclaimEstimator(world: world).estimateReclaim(for: [Fixture.url("~/Downloads/Docker.dmg")])
        #expect(estimate.allocated == 1_620_000_000 && estimate.lowerBound + estimate.sharedWithOutside == estimate.allocated)
        #expect(estimate.lowerBound < estimate.allocated)
    }
}
