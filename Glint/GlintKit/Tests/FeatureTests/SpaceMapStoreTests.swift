import AppKit
import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// 공간 지도 store over the fake world (Services.fake(timing: .instant)): scan → map, selection, navigation,
/// bubbles, review and removal.
@Suite struct SpaceMapStoreTests {
    /// A store with the startup disk scanned and the map open at "/".
    private func scannedStore(folder: Bool = false) async -> (SpaceMapStore, FakeWorld) {
        let world = FakeWorld(sample: .standard)
        let store = SpaceMapStore(services: Services.fake(timing: .instant, world: world))
        await store.refreshTargets()
        if folder { await store.chooseFolder() }
        store.startScan()
        await store.awaitTask()
        return (store, world)
    }

    private func open(_ store: SpaceMapStore, _ names: String...) async {
        for name in names {
            guard let row = store.currentRows.first(where: { $0.name == name }) else {
                Issue.record("no row \(name) in \(store.currentRows.map(\.name))")
                return
            }
            await store.openAndWait(row)
        }
    }

    private func row(_ store: SpaceMapStore, _ name: String) -> MapNode? {
        store.currentRows.first { $0.name == name }
    }

    @Test func scanOpensTheMapSortedBySize() async {
        let (store, _) = await scannedStore()
        #expect(store.phase == .map)
        #expect(store.failure == nil)
        #expect(store.breadcrumbs.count == 1)
        #expect(store.currentFolder?.id == store.rootNode?.id)
        let real = store.currentRows.filter { !$0.kind.contains(.aggregate) }
        #expect(!real.isEmpty)
        #expect(zip(real, real.dropFirst()).allSatisfy { $0.bytes >= $1.bytes })
        // Aggregates ("기타") come last.
        if let first = store.currentRows.firstIndex(where: { $0.kind.contains(.aggregate) }) {
            #expect(store.currentRows[first...].allSatisfy { $0.kind.contains(.aggregate) })
        }
        #expect(store.storage != nil)
        #expect(store.mapTitle == "Macintosh HD")
        // Every real row has a full path for the inspector.
        #expect(real.filter { $0.synthetic == nil }.allSatisfy { store.path(of: $0) != nil })
        #expect(store.path(of: row(store, "Users")!) == "/Users")
    }

    @Test func folderScanStartsAtTheChosenFolder() async {
        let (store, _) = await scannedStore(folder: true)
        #expect(store.chosenFolder?.lastPathComponent == "Downloads")
        #expect(store.chosenTarget?.isRootFileSystem == true)
        #expect(store.phase == .map)
        // The chosen folder is titled as Finder names it.
        #expect(store.mapTitle == "다운로드")
        #expect(row(store, "사진 백업 2025.zip") != nil)
    }

    @Test func selectionBytesFollowTheRows() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo")
        // Protected rows (the folder itself is a default user folder) cannot be selected.
        let library = row(store, "Library")!
        #expect(!library.isSelectable)
        store.toggle(library)
        #expect(store.selected.isEmpty)
        #expect(store.protectedRows.contains { $0.id == library.id })

        await open(store, "Downloads")
        let zip = row(store, "사진 백업 2025.zip")!
        let iso = row(store, "ubuntu-24.04.3-desktop-arm64.iso")!
        store.toggle(zip)
        store.toggle(iso)
        #expect(store.selected == [zip.id, iso.id])
        #expect(store.selectedBytesTotal == zip.bytes + iso.bytes)
        #expect(store.storage?.selected == zip.bytes + iso.bytes)
        #expect(store.selectedBytes == zip.bytes + iso.bytes)
        #expect(!store.selectionIsFolders)
        store.toggle(zip)
        #expect(store.selectedBytesTotal == iso.bytes)

        // Selection survives navigation; totals are across levels.
        await store.goBackAndWait()
        #expect(store.selectedBytesTotal == iso.bytes)
        store.clearSelection()
        #expect(store.selected.isEmpty && store.selectedBytesTotal == 0)
    }

    @Test func aFolderAndItsContentAreNeverCountedTwice() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Movies", "가족 여행 2025")
        let clip = store.currentRows.first { $0.isSelectable }!
        store.toggle(clip)
        #expect(store.selectedBytesTotal == clip.bytes)
        await store.goBackAndWait()
        let trip = row(store, "가족 여행 2025")!
        store.toggle(trip)
        // The folder replaces the clip it contains.
        #expect(store.selected == [trip.id])
        #expect(store.selectedBytesTotal == trip.bytes)
        #expect(store.selectionIsFolders)
        // Inside a selected folder every row is covered and not selectable on its own.
        await store.openAndWait(trip)
        #expect(store.currentRows.allSatisfy { store.isCoveredBySelection($0) && !store.canSelect($0) })
        store.toggle(store.currentRows[0])
        #expect(store.selected == [trip.id])
    }

    @Test func navigationKeepsBackAndForwardHistory() async {
        let (store, _) = await scannedStore()
        #expect(!store.canGoBack && !store.canGoForward && !store.canGoUp)
        await open(store, "Users", "jaewoo", "Downloads")
        #expect(store.breadcrumbs.map(\.name) == ["/", "Users", "jaewoo", "Downloads"])
        #expect(store.canGoBack && store.canGoUp)
        await store.goBackAndWait()
        #expect(store.currentFolder?.name == "jaewoo")
        await store.goBackAndWait()
        #expect(store.currentFolder?.name == "Users")
        #expect(store.canGoForward)
        await store.goForwardAndWait()
        #expect(store.currentFolder?.name == "jaewoo")
        #expect(store.navigation?.forward.count == 1)
        // Opening something new clears the forward history.
        await open(store, "Movies")
        #expect(!store.canGoForward)
        #expect(store.navigation?.back.count == 3)
    }

    @Test func candidatesForAProtectedRowAreRefusedWithAReason() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Pictures")
        let photos = row(store, "Photos Library.photoslibrary")!
        #expect(!photos.isSelectable)
        #expect(SpaceMapText.protectionBadge(photos) != nil)
        let result = await store.reviewCandidates(for: [photos.id])
        #expect(result.admitted.isEmpty)
        #expect(result.refused.count == 1)
        let reason = SpaceMapText.refusal(result.refused[0].refusal)
        #expect(reason.containsHangul)
        #expect(store.refused.count == 1)
    }

    @Test func reviewThenRemoveMovesOnlyThePlan() async {
        let (store, world) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        let zip = row(store, "사진 백업 2025.zip")!
        let dmg = row(store, "Docker.dmg")!
        store.toggle(zip)
        store.toggle(dmg)
        await store.prepareReview()
        let review = try! #require(store.review)
        #expect(review.admitted.count == 2)
        #expect(review.refused.isEmpty)
        #expect(review.bytes == zip.bytes + dmg.bytes)
        #expect(Set(review.admitted.map(\.name)) == ["사진 백업 2025.zip", "Docker.dmg"])
        #expect(!review.hasPermanent)
        store.confirmReview()
        #expect(store.review == nil)
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.report?.trashedBytes == zip.bytes + dmg.bytes)
        #expect(store.movedResults.count == 2)
        #expect(store.failedResults.isEmpty)
        #expect(store.selected.isEmpty && store.selectedBytesTotal == 0)
        // The map no longer shows what left, and the world's Trash has it.
        #expect(row(store, "사진 백업 2025.zip") == nil)
        #expect(row(store, "Docker.dmg") == nil)
        #expect(world.item(at: "/Users/jaewoo/Downloads/Docker.dmg") == nil)
        store.backToMap()
        #expect(store.phase == .map)
    }

    @Test func cancellingTheReviewChangesNothing() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        store.toggle(row(store, "Docker.dmg")!)
        await store.prepareReview()
        #expect(store.review != nil)
        store.cancelReview()
        #expect(store.review == nil)
        #expect(store.phase == .map)
        #expect(store.selected.count == 1)
    }

    @Test func bubblesAreLabelledAndFoldSmallItems() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        let bubbles = store.bubbles(side: 400, minRadius: 30)
        #expect(!bubbles.isEmpty)
        #expect(bubbles.allSatisfy { $0.r >= 30 })
        #expect(bubbles.allSatisfy { $0.x - $0.r >= -0.5 && $0.x + $0.r <= 400.5 && $0.y - $0.r >= -0.5 && $0.y + $0.r <= 400.5 })
        // Largest first, then the folded bucket.
        let small = bubbles.compactMap { b -> Int? in if case .small(let n, _) = b.content { n } else { nil } }
        #expect(small.count == 1)
        #expect((small.first ?? 0) > 0)
        let drawnNodes = bubbles.compactMap(\.node).count
        #expect(drawnNodes + (small.first ?? 0) == store.currentRows.filter { $0.bytes > 0 }.count)
        let total = store.currentRows.reduce(ByteCount(0)) { $0 + $1.bytes }
        #expect(bubbles.reduce(ByteCount(0)) { $0 + $1.bytes } == total)
        // Same level and size: served from the cache.
        #expect(store.bubbles(side: 400, minRadius: 30) == bubbles)
        #expect(store.cachedBubbles() == bubbles)
    }

    @Test func theAggregateRowBecomesTheOtherBubble() async {
        let world = FakeWorld(sample: .standard)
        let store = SpaceMapStore(services: Services.fake(timing: .instant, world: world))
        store.rowLimit = 5
        await store.refreshTargets()
        store.startScan()
        await store.awaitTask()
        await open(store, "Users", "jaewoo", "Downloads")
        let aggregate = try! #require(store.currentRows.last)
        #expect(aggregate.kind.contains(.aggregate))
        #expect(store.currentRows.count == 6)
        #expect(SpaceMapText.name(aggregate) == "기타 \(SpaceMapText.count(aggregate.itemCount))개")
        #expect(!aggregate.isSelectable && !SpaceMapStore.isProtectedRow(aggregate))
        let bubbles = store.bubbles(side: 400, minRadius: 30)
        let drawnAggregate = bubbles.contains { $0.node?.id == aggregate.id }
        let folded = bubbles.contains { b in if case .small(_, let ids) = b.content { ids.contains(aggregate.id) } else { false } }
        #expect(drawnAggregate || folded)
        store.hover(aggregate.id)
        #expect(store.inspectedNode?.id == aggregate.id)
    }

    @Test func inspectorFollowsHoverThenSelectionThenFolder() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        #expect(store.inspectedNode?.name == "Downloads")
        let dmg = row(store, "Docker.dmg")!
        store.toggle(dmg)
        #expect(store.inspectedNode?.id == dmg.id)
        let zip = row(store, "사진 백업 2025.zip")!
        store.hover(zip.id)
        #expect(store.inspectedNode?.id == zip.id)
        store.hoverSmallItems()
        #expect(store.isSmallHovered)
        await store.goBackAndWait()
        #expect(store.hovered == nil)
    }

    @Test func finderAndInfoGoThroughTheWorkspaceAndSession() async {
        let (store, world) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        let dmg = row(store, "Docker.dmg")!
        await store.revealInFinder(dmg)
        #expect(world.calls.contains(.revealInFinder([URL(filePath: "/Users/jaewoo/Downloads/Docker.dmg")])))
        await store.showInfo(dmg)
        #expect(store.info?.path == "/Users/jaewoo/Downloads/Docker.dmg")
        store.dismissInfo()
        #expect(store.info == nil)
    }

    @Test func koreanCopyCoversEveryRefusalAndPolicy() {
        let refusals: [Refusal] = [
            .notBeneathRoot, .isRoot, .symlinkInPath, .crossesVolume, .sealedSystemVolume, .sipRestricted, .noUnlinkFlag,
            .immutable, .denylisted("/x"), .protectedUserData("/x"), .containsProtected("/a/b"), .containsIgnored("/a/b"),
            .otherOwner, .hardLinked, .changed("inode"), .volumeChanged, .vanished, .busy, .ownerRunning("Xcode"),
            .planExpired, .notDownloaded, .cloudConfirmationMissing, .cloudSynced, .insidePackage, .viewOnlyVolume,
            .redirectedRoot("/x"), .privilegedTargetNotAllowed, .outsideTestFixture, .needsFullDiskAccess,
            .readOnlyVolume, .ownData, .ignoredByUser, .systemApp, .posix(1),
        ]
        for r in refusals { #expect(SpaceMapText.refusal(r).containsHangul, "\(r)") }
        #expect(SpaceMapText.policy(.allowed).badge == "쓰기 가능")
        #expect(SpaceMapText.policy(.trashOnly).badge == "휴지통만")
        #expect(SpaceMapText.policy(.viewOnly(.timeMachine)).badge == "보기 전용")
        #expect(SpaceMapText.policy(.viewOnly(.timeMachine)).reason?.containsHangul == true)
    }

    @Test func aViewOnlyVolumeOpensAsAReadOnlyMap() async {
        let store = SpaceMapStore(services: Services.fake(timing: .instant))
        await store.refreshTargets()
        store.choose(store.targets.first { $0.name == "Time Machine" }!)
        store.startScan()
        await store.awaitTask()
        #expect(store.phase == .map)
        #expect(store.failure == nil)
        #expect(!store.currentRows.isEmpty)
        #expect(store.currentRows.allSatisfy { !store.canSelect($0) })
    }

    // MARK: v2: level transactions, click semantics, field layout

    @Test func aLevelChangePublishesRowsCrumbsAndLevelTogether() async {
        let (store, _) = await scannedStore()
        #expect(store.levelID == store.rootNode?.id)
        #expect(store.levelMotion == .jump)
        let rootID = try! #require(store.levelID)
        let users = row(store, "Users")!
        await store.openAndWait(users)
        // One transaction: the level, its crumbs and its rows all describe Users.
        #expect(store.levelID == users.id)
        #expect(store.breadcrumbs.last?.id == users.id)
        #expect(store.currentRows.allSatisfy { store.path(of: $0)?.hasPrefix("/Users") ?? true })
        #expect(store.levelMotion == LevelMotion(direction: .into, pivot: users.id, previous: rootID))

        await open(store, "jaewoo", "Downloads")
        let jaewoo = store.breadcrumbs[2]
        let downloads = store.breadcrumbs[3]
        await store.goBackAndWait()
        #expect(store.levelID == jaewoo.id)
        #expect(store.levelMotion == LevelMotion(direction: .outOf, pivot: downloads.id, previous: downloads.id))
        await store.goForwardAndWait()
        #expect(store.levelMotion == LevelMotion(direction: .into, pivot: downloads.id, previous: jaewoo.id))

        // A crumb jump up several levels pivots on the root's child on the way (Users).
        store.jump(to: store.breadcrumbs[0])
        await waitForLevel(store, rootID)
        #expect(store.levelMotion == LevelMotion(direction: .outOf, pivot: users.id, previous: downloads.id))
    }

    @Test func levelMotionClassifiesPaths() {
        #expect(SpaceMapStore.levelMotion(from: [], to: [1]) == .jump)
        #expect(SpaceMapStore.levelMotion(from: [1], to: [1, 2, 3]) == LevelMotion(direction: .into, pivot: 2, previous: 1))
        #expect(SpaceMapStore.levelMotion(from: [1, 2, 3], to: [1]) == LevelMotion(direction: .outOf, pivot: 2, previous: 3))
        #expect(SpaceMapStore.levelMotion(from: [1, 2], to: [1, 4]) == LevelMotion(direction: .jump, pivot: nil, previous: 2))
    }

    @Test func theZoomPivotsOnTheOpenedFolderAndOnTheFolderLeft() async {
        let (store, _) = await scannedStore()
        let root = store.bubbles(width: 600, height: 360)
        let users = row(store, "Users")!
        let usersBubble = try! #require(root.first { $0.node?.id == users.id })
        await store.openAndWait(users)
        let into = try! #require(store.levelPivot())
        #expect(abs(into.x - usersBubble.x / 600) < 1e-9 && abs(into.y - usersBubble.y / 360) < 1e-9)
        _ = store.bubbles(width: 600, height: 360)
        await store.goBackAndWait()
        // Back at the root: the same layout (cache hit, rows unchanged) and the pivot is Users again.
        #expect(store.bubbles(width: 600, height: 360) == root)
        let out = try! #require(store.levelPivot())
        #expect(abs(out.x - into.x) < 1e-9 && abs(out.y - into.y) < 1e-9)
    }

    @Test func aFolderIsInspectedByAClickAndOpenedByADoubleClick() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Movies")
        let trip = row(store, "가족 여행 2025")!
        #expect(store.canOpen(trip) && store.canSelect(trip))
        // Single click: the inspector points at it, nothing is selected (the first click of a double click).
        store.activate(trip, clickCount: 1, from: .map)
        #expect(store.hovered == trip.id && store.hoverOrigin == .map)
        #expect(store.selected.isEmpty)
        // Keyboard / VoiceOver press: toggles the folder.
        store.activate(trip, clickCount: 0)
        #expect(store.selected == [trip.id])
        store.activate(trip, clickCount: 0)
        #expect(store.selected.isEmpty)
        // Double click: opens it, still without selecting.
        store.activate(trip, clickCount: 2, from: .map)
        await waitForLevel(store, trip.id)
        #expect(store.currentFolder?.id == trip.id)
        #expect(store.selected.isEmpty)
    }

    @Test func aFileTogglesOnAClickAndADoubleClickAddsNothing() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        let zip = row(store, "사진 백업 2025.zip")!
        store.activate(zip, clickCount: 1)
        #expect(store.selected == [zip.id])
        store.activate(zip, clickCount: 2)
        #expect(store.selected == [zip.id])
        #expect(store.currentFolder?.name == "Downloads")
        store.activate(zip, clickCount: 1)
        #expect(store.selected.isEmpty)
        // A protected row only moves the inspector.
        await store.goBackAndWait()
        let library = row(store, "Library")!
        store.activate(library, clickCount: 1)
        #expect(store.selected.isEmpty && store.hovered == library.id && store.hoverOrigin == .list)
    }

    @Test func aWideFieldIsFilledWithoutOverlapsOrSmallerBubbles() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        let square = store.bubbles(side: 360, minRadius: 30)
        let wide = store.bubbles(width: 640, height: 360, minRadius: 30)
        #expect(wide.map(\.id) == square.map(\.id))
        #expect(wide.map(\.bytes) == square.map(\.bytes))
        // Inside the field, never smaller than the square layout (labels still fit), never overlapping.
        #expect(wide.allSatisfy { $0.x - $0.r >= -0.5 && $0.x + $0.r <= 640.5 && $0.y - $0.r >= -0.5 && $0.y + $0.r <= 360.5 })
        #expect(zip(wide, square).allSatisfy { $0.r >= $1.r - 1e-6 })
        #expect(wide.allSatisfy { $0.r >= 30 - 1e-6 })
        #expect(BubbleSpread.minimumGap(wide.map { BubbleSpread.Circle(x: $0.x, y: $0.y, r: $0.r) }) >= 0)
        // The cluster uses the width, not just the 360 pt square in the middle.
        let left = wide.map { $0.x - $0.r }.min()!, right = wide.map { $0.x + $0.r }.max()!
        #expect(right - left > 360 + 60)
        // Areas stay proportional to bytes: one common radius factor.
        let factors = zip(wide, square).map { $0.r / $1.r }
        #expect(factors.allSatisfy { abs($0 - factors[0]) < 1e-6 })
        // Deterministic and cached per size.
        #expect(store.bubbles(width: 640, height: 360, minRadius: 30) == wide)
    }

    @Test func bubbleSpreadKeepsATallFieldInsideToo() {
        // A square packing of five circles in a 300 pt square, spread over 300 × 520.
        let packed: [BubbleSpread.Circle] = [
            .init(x: 150, y: 110, r: 90), .init(x: 70, y: 235, r: 50), .init(x: 230, y: 235, r: 48),
            .init(x: 150, y: 262, r: 26), .init(x: 35, y: 45, r: 28),
        ]
        let spread = BubbleSpread.fit(packed, width: 300, height: 520, gap: 6)
        #expect(spread.count == packed.count)
        #expect(spread.allSatisfy { $0.x - $0.r >= -0.5 && $0.x + $0.r <= 300.5 && $0.y - $0.r >= -0.5 && $0.y + $0.r <= 520.5 })
        #expect(BubbleSpread.minimumGap(spread) >= 3 - 1e-6)
        #expect(zip(spread, packed).allSatisfy { $0.r >= $1.r - 1e-6 })
        #expect(BubbleSpread.minimumGap(packed) >= 6 - 1e-6)
        #expect(BubbleSpread.fit(packed, width: 300, height: 520, gap: 6) == spread)
        // It uses the height, not just the 300 pt square in the middle.
        #expect(spread.map { $0.y + $0.r }.max()! - spread.map { $0.y - $0.r }.min()! > 300 + 40)
        // A square field keeps the packer's layout as it is.
        #expect(BubbleSpread.fit(packed, width: 300, height: 300, gap: 6) == packed)
    }

    @Test func aFolderScanHasNoFractionAndAVolumeScanHasOne() async {
        let (volume, _) = await scannedStore()
        #expect(volume.scanFraction != nil)
        #expect(volume.scanElapsedSeconds() >= 0)
        let (folder, _) = await scannedStore(folder: true)
        #expect(folder.scanFraction == nil)
    }

    @Test func preparingTheReviewIsGuardedAndEnds() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        store.toggle(row(store, "Docker.dmg")!)
        #expect(!store.isPreparingReview)
        await store.prepareReview()
        #expect(!store.isPreparingReview)
        #expect(store.review?.admitted.count == 1)
    }

    @Test func aNewScanStartsWithoutALevelToZoomFrom() async {
        let (store, _) = await scannedStore()
        await open(store, "Users")
        store.startScan()
        await store.awaitTask()
        #expect(store.phase == .map)
        #expect(store.levelMotion == .jump)
        #expect(store.levelID == store.rootNode?.id)
        store.startOver()
        #expect(store.levelID == nil && store.phase == .idle)
    }

    @Test func theEntranceTokenPlaysOncePerScanInTheSharedLedger() async throws {
        let (store, _) = await scannedStore()
        // Namespaced: the ledger is shared by every module.
        let token = try #require(SpaceMapMapView.entranceToken(store))
        #expect(token.hasPrefix("spacemap."))
        let start = Date()
        #expect(!GlintRevealLedger.hasPlayed(token, now: start))
        #expect(GlintRevealLedger.claim(token, now: start))
        // The same layout pass (within the window) belongs to the entrance; later arrivals appear at rest.
        #expect(GlintRevealLedger.claim(token, now: start.addingTimeInterval(0.1)))
        #expect(!GlintRevealLedger.claim(token, now: start.addingTimeInterval(1)))
        #expect(GlintRevealLedger.hasPlayed(token, now: start.addingTimeInterval(1)))
        // A new scan draws a new map, which arrives again.
        try? await Task.sleep(for: .milliseconds(5))
        store.startScan()
        await store.awaitTask()
        #expect(SpaceMapMapView.entranceToken(store) != token)
    }

    @Test func theCaptureHookReadsItsStep() {
        #expect(SpaceMapCaptureHook.step(arguments: ["Glint", "-GlintSpaceMapCapture", "folder"]) == "folder")
        #expect(SpaceMapCaptureHook.step(arguments: ["Glint", "-GlintSpaceMapCapture"]) == nil)
        #expect(SpaceMapCaptureHook.step(arguments: ["Glint"]) == nil)
    }

    /// `open` / `jump` refresh in an unawaited task: wait until the level lands.
    private func waitForLevel(_ store: SpaceMapStore, _ id: FileTree.NodeID) async {
        for _ in 0..<200 where store.levelID != id {
            try? await Task.sleep(for: .milliseconds(5))
        }
        #expect(store.levelID == id)
    }

    // MARK: v2 review: overtaken refreshes, unknown totals, click freshness, resize cache

    /// A store whose session parks every level read at `gate` while the gate is armed.
    private func gatedStore(_ gate: RefreshGate, services: Services? = nil) async -> SpaceMapStore {
        var services = services ?? Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        services.disk = GatedDisk(base: services.disk, gate: gate)
        let store = SpaceMapStore(services: services)
        await store.refreshTargets()
        store.startScan()
        await store.awaitTask()
        return store
    }

    @Test func aRefreshOvertakenByStartOverPublishesNothing() async {
        let gate = RefreshGate()
        let store = await gatedStore(gate)
        let users = try! #require(row(store, "Users"))
        await gate.arm()
        store.open(users)
        await gate.waitForParked(1)
        #expect(await gate.parked == 1)
        // The refresh is inside the session when the map is dropped.
        store.startOver()
        await gate.release()
        try? await Task.sleep(for: .milliseconds(30))
        #expect(store.phase == .idle)
        #expect(store.levelID == nil)
        #expect(store.currentRows.isEmpty && store.breadcrumbs.isEmpty && store.rowPaths.isEmpty)
    }

    @Test func overtakenNavigationLandsOnTheLastTargetWithItsCrumbs() async {
        let gate = RefreshGate()
        let store = await gatedStore(gate)
        await open(store, "Users", "jaewoo")
        let root = store.breadcrumbs[0]
        let movies = try! #require(row(store, "Movies"))
        let downloads = try! #require(row(store, "Downloads"))
        await gate.arm()
        // open → jump → open, each refresh parked before the next navigation.
        store.open(movies)
        await gate.waitForParked(1)
        store.jump(to: root)
        await gate.waitForParked(2)
        store.open(downloads)
        await gate.waitForParked(3)
        #expect(await gate.parked == 3)
        #expect(store.levelID != downloads.id)
        await gate.release()
        await waitForLevel(store, downloads.id)
        try? await Task.sleep(for: .milliseconds(30))
        // Only the last refresh published: level, crumbs and rows all describe Downloads.
        #expect(store.levelID == downloads.id)
        #expect(store.breadcrumbs.map(\.name) == ["/", "Users", "jaewoo", "Downloads"])
        #expect(store.currentRows.allSatisfy { store.path(of: $0)?.hasPrefix("/Users/jaewoo/Downloads") ?? true })
        #expect(row(store, "Docker.dmg") != nil)
    }

    @Test func aVolumeScanWithoutUsageSweepsInsteadOfSittingAtZero() async {
        let world = FakeWorld(sample: .standard)
        var services = Services.fake(timing: .instant, world: world)
        services.volumes = NoUsageVolumes(base: FakeVolumes(world: world))
        let store = SpaceMapStore(services: services)
        await store.refreshTargets()
        store.startScan()
        // The volume's usage is still being read: the ring holds at 0 (no sweep → arc flip).
        #expect(store.scanFraction == 0)
        await store.awaitTask()
        #expect(store.phase == .map)
        #expect(store.usage == nil)
        // No total: no fraction, so the ring sweeps and the bar counts folders instead of a 0 % that never moves.
        #expect(store.scanFraction == nil)
    }

    @Test func onlyAFreshClickInTheKeyWindowCountsItsClicks() {
        #expect(SpaceMapClick.count(clicks: 1, age: 0.01, inKeyWindow: true) == 1)
        #expect(SpaceMapClick.count(clicks: 2, age: 0.01, inKeyWindow: true) == 2)
        #expect(SpaceMapClick.count(clicks: 0, age: 0.01, inKeyWindow: true) == 1)
        // A click left over from earlier (VoiceOver, Voice Control presses) or from another window: the keyboard rule.
        #expect(SpaceMapClick.count(clicks: 1, age: 3, inKeyWindow: true) == 0)
        #expect(SpaceMapClick.count(clicks: 2, age: SpaceMapClick.freshness, inKeyWindow: true) == 0)
        #expect(SpaceMapClick.count(clicks: 1, age: 0.01, inKeyWindow: false) == 0)
    }

    @Test func aResizeUnder8PointsReusesTheCachedLayout() async {
        let a = SpaceMapBubbleField.layoutSpace(for: CGSize(width: 641, height: 362))
        let b = SpaceMapBubbleField.layoutSpace(for: CGSize(width: 647.5, height: 367.9))
        #expect(a.width == 640 && a.height == 360)
        #expect(a.width == b.width && a.height == b.height)
        #expect(a.scale >= 1 && b.scale >= 1)
        #expect(SpaceMapBubbleField.layoutSpace(for: CGSize(width: 3, height: 0)).scale >= 1)

        let counter = PackCounter()
        var services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        services.bubbles = CountingPacker(base: services.bubbles, counter: counter)
        let store = SpaceMapStore(services: services)
        await store.refreshTargets()
        store.startScan()
        await store.awaitTask()
        // What the field asks for on every frame of that resize: the same key, so one layout.
        let radius = Double(GlintTheme.Size.minLabelledBubbleRadius)
        let first = store.bubbles(width: a.width, height: a.height, minRadius: radius)
        let packs = counter.calls
        #expect(packs > 0)
        for _ in 0..<20 { _ = store.bubbles(width: b.width, height: b.height, minRadius: radius) }
        #expect(counter.calls == packs)
        #expect(store.cachedBubbles() == first)
        // Drawn at the field's scale, every bubble still carries a label.
        #expect(first.allSatisfy { $0.r * b.scale >= radius - 1e-9 })
    }

    @Test func aLevelChangePacksOnlyTheNewLevelAndAReturnPacksNothing() async throws {
        let gate = RefreshGate()
        let counter = PackCounter()
        var services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        services.bubbles = CountingPacker(base: services.bubbles, counter: counter)
        let store = await gatedStore(gate, services: services)
        let root = store.bubbles(width: 600, height: 360)
        let rootID = try #require(store.levelID)
        let users = try #require(row(store, "Users"))
        var packs = counter.calls
        await gate.arm()
        store.open(users)
        await gate.waitForParked(1)
        // The gap: navigation already points at Users, its rows have not landed. The field still draws the root, and
        // that is a cache hit (no pack, and nothing stored under Users' id).
        #expect(store.navigation?.current == users.id && store.levelID == rootID)
        #expect(store.bubbles(width: 600, height: 360) == root)
        #expect(store.cachedBubbles() == root)
        #expect(counter.calls == packs)
        await gate.release()
        await waitForLevel(store, users.id)
        let usersLayout = store.bubbles(width: 600, height: 360)
        #expect(counter.calls > packs && usersLayout != root)
        packs = counter.calls
        // Back to the root, then forward to Users: both layouts come from the cache.
        await store.goBackAndWait()
        #expect(store.bubbles(width: 600, height: 360) == root)
        await store.goForwardAndWait()
        #expect(store.bubbles(width: 600, height: 360) == usersLayout)
        #expect(counter.calls == packs)
    }

    @Test func openingTheFolderOnItsWayAddsNoSecondHistoryEntry() async throws {
        let gate = RefreshGate()
        let store = await gatedStore(gate)
        let users = try #require(row(store, "Users"))
        await gate.arm()
        store.open(users)
        await gate.waitForParked(1)
        // A second Return on the old level's bubble, and a third click, before the new level lands.
        store.open(users)
        store.activate(users, clickCount: 3, from: .map)
        #expect(await gate.parked == 1)
        await gate.release()
        await waitForLevel(store, users.id)
        #expect(store.navigation?.back.count == 1)
        // So the first ⌘[ goes back.
        await store.goBackAndWait()
        #expect(store.breadcrumbs.count == 1 && !store.canGoBack)
    }

    @Test func aPressOpensAFolderThatCannotBeSelected() async throws {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo")
        // A protected folder (a user container root): the press opens it.
        let downloads = try #require(row(store, "Downloads"))
        #expect(!store.canSelect(downloads) && store.canOpen(downloads))
        #expect(store.pressAction(downloads) == .open)
        // A folder inside a selected folder is covered (not selectable) but can still be opened.
        let gradle = try #require(row(store, ".gradle"))
        #expect(store.pressAction(gradle) == .toggle)
        store.toggle(gradle)
        await store.openAndWait(gradle)
        let caches = try #require(row(store, "caches"))
        #expect(!store.canSelect(caches) && store.canOpen(caches))
        #expect(store.pressAction(caches) == .open)
        // A click only inspects it; Space / VoiceOver open it, and the selection stays as it was.
        store.activate(caches, clickCount: 1, from: .map)
        #expect(store.currentFolder?.id == gradle.id && store.hovered == caches.id)
        store.activate(caches, clickCount: 0, from: .map)
        await waitForLevel(store, caches.id)
        #expect(store.currentFolder?.id == caches.id && store.selected == [gradle.id])
        // A row that can be neither selected nor opened: the press does nothing (VoiceOver reads no button).
        await store.goBackAndWait()
        await store.goBackAndWait()
        await open(store, "Movies")
        let library = try #require(store.currentRows.first { store.pressAction($0) == .none })
        store.activate(library, clickCount: 0)
        #expect(store.currentFolder?.name == "Movies" && store.selected == [gradle.id])
        // The hints say what the press does.
        #expect(SpaceMapHint.text(press: .open, selected: false, openable: true) == "누르면 폴더를 열어요")
        #expect(SpaceMapHint.text(press: .toggle, selected: false, openable: true) == "누르면 선택해요. 들어가기 동작으로 폴더를 열어요")
        #expect(SpaceMapHint.text(press: .toggle, selected: true, openable: false) == "누르면 선택을 해제해요")
        #expect(SpaceMapHint.text(press: .none, selected: false, openable: false).isEmpty)
    }

    @Test func selectAllTakesEveryLocalSelectableRowOfTheLevel() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        #expect(store.canSelectAllVisible)
        store.selectAllVisible(true)
        let expected = Set(store.currentRows.filter { $0.isInSelectAll }.map(\.id))
        #expect(!expected.isEmpty && store.selected == expected)
        #expect(!store.canSelectAllVisible)
        #expect(store.selectedBytesTotal == store.currentRows.filter { expected.contains($0.id) }.reduce(0) { $0 + $1.bytes })
        store.selectAllVisible(false)
        #expect(store.selected.isEmpty && store.canSelectAllVisible)
    }

    @Test func theBarCarriesItsKeysAndWaitsForTheDryRun() async throws {
        let gate = RefreshGate()
        var services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        services.disk = GatedDisk(base: services.disk, gate: gate)
        let model = AppModel(services: services, mode: .fake)
        let store = model.spaceMap
        #expect(ShellBarState.spaceMap(model) == nil)
        await store.refreshTargets()
        store.startScan()
        // Scanning: 중지 answers Esc.
        let scanning = try #require(ShellBarState.spaceMap(model))
        #expect(scanning.secondary?.title == "중지" && scanning.secondary?.shortcut == .cancelAction)
        #expect(scanning.primary == nil && scanning.live != nil)
        await store.awaitTask()
        await open(store, "Users", "jaewoo", "Downloads")

        // Nothing selected: both pills off on their own (the summary stays live), ⌘⌫ on the primary.
        let empty = try #require(ShellBarState.spaceMap(model))
        #expect(!empty.isDisabled)
        #expect(empty.primary?.shortcut == ShellBarState.spaceMapTrashShortcut)
        #expect(empty.primary?.isEnabled == false && empty.primary?.isBusy == false)
        #expect(empty.secondary?.isEnabled == false)
        #expect(empty.lead == "고른 항목 없음")

        let dmg = try #require(row(store, "Docker.dmg"))
        store.toggle(dmg)
        let picked = try #require(ShellBarState.spaceMap(model))
        #expect(picked.primary?.isEnabled == true && picked.primary?.isBusy == false)
        #expect(picked.primary?.amount == SpaceMapText.size(dmg.bytes))
        #expect(picked.secondary?.isEnabled == true)

        // While the dry-run plan is built the primary is busy (it ignores presses); 모두 해제 stays live (the store
        // plans a changed selection again before the sheet opens).
        await gate.armForCandidates()
        let preparing = Task { await store.prepareReview() }
        await gate.waitForParked(1)
        #expect(store.isPreparingReview)
        let busy = try #require(ShellBarState.spaceMap(model))
        #expect(busy.primary?.isBusy == true && busy.primary?.isEnabled == true)
        #expect(busy.secondary?.isEnabled == true && busy.tail == "확인하는 중")
        #expect(busy.primary?.morphKey != picked.primary?.morphKey)
        await gate.release()
        await preparing.value
        #expect(!store.isPreparingReview && store.review != nil)
        #expect(ShellBarState.spaceMap(model)?.primary?.isBusy == false)

        // Done: 완료 answers Return; the hero plays once per run (its id and the rows' token are this run's).
        store.confirmReview()
        await store.awaitTask()
        #expect(store.phase == .done)
        let done = try #require(ShellBarState.spaceMap(model))
        #expect(done.primary?.title == "완료" && done.primary?.shortcut == .defaultAction)
        #expect(done.secondary?.shortcut == nil)
        let report = try #require(store.report)
        #expect(SpaceMapDoneView.heroPlayID(report).contains(report.runID.uuidString))
        #expect(SpaceMapDoneView.heroPlayID(report) != SpaceMapDoneView.panelsToken(report))
        #expect(SpaceMapDoneView.panelsToken(report).hasPrefix("spacemap."))
        // The panels wait for the hero's ring and check (§7 완료), not for the whole count-up.
        #expect(SpaceMapDoneView.panelRevealDelay == GlintTheme.Motion.ringClose + GlintTheme.Motion.checkDraw)
        #expect(SpaceMapDoneView.panelRevealDelay < GlintTheme.Motion.completionSequence)
    }

    // MARK: v2 review 2: stale dry runs, a stop while the map opens, the info popover, the computed time

    /// A store on the Downloads level with Docker.dmg selected, whose candidate reads park at `gate` once armed.
    private func downloadsWithDmg(_ gate: RefreshGate) async -> (SpaceMapStore, dmg: MapNode, zip: MapNode) {
        let store = await gatedStore(gate)
        await open(store, "Users", "jaewoo", "Downloads")
        let dmg = row(store, "Docker.dmg")!
        let zip = row(store, "사진 백업 2025.zip")!
        store.toggle(dmg)
        return (store, dmg, zip)
    }

    @Test func aDryRunOvertakenByStartOverOpensNoSheet() async {
        let gate = RefreshGate()
        let (store, _, _) = await downloadsWithDmg(gate)
        await gate.armForCandidates()
        let preparing = Task { await store.prepareReview() }
        await gate.waitForParked(1)
        #expect(store.isPreparingReview)
        // 다른 위치 while the plan is built: the map it was built from is gone.
        store.startOver()
        #expect(!store.isPreparingReview)
        await gate.release()
        await preparing.value
        #expect(store.review == nil)
        #expect(!store.isPreparingReview)
        #expect(store.phase == .idle)
    }

    @Test func aDryRunOvertakenByANewScanOpensNoSheet() async {
        let gate = RefreshGate()
        let (store, _, _) = await downloadsWithDmg(gate)
        await gate.armForCandidates()
        let preparing = Task { await store.prepareReview() }
        await gate.waitForParked(1)
        // 다시 계산 while the plan is built: the new map lands first, the old dry run after it.
        store.startScan()
        await store.awaitTask()
        #expect(store.phase == .map)
        await gate.release()
        await preparing.value
        #expect(store.review == nil)
        #expect(!store.isPreparingReview)
        #expect(store.selected.isEmpty)
    }

    @Test func aSelectionChangedDuringTheDryRunIsPlannedAgain() async {
        let gate = RefreshGate()
        let (store, dmg, zip) = await downloadsWithDmg(gate)
        await gate.armForCandidates()
        let preparing = Task { await store.prepareReview() }
        await gate.waitForParked(1)
        // The list and the map stay live: a checkbox while the plan is built.
        store.toggle(zip)
        await gate.release()
        await preparing.value
        let review = try! #require(store.review)
        #expect(Set(review.admitted.map(\.name)) == [dmg.name, zip.name])
        #expect(review.bytes == dmg.bytes + zip.bytes)
        #expect(!store.isPreparingReview)
    }

    @Test func aSelectionEmptiedDuringTheDryRunOpensNoSheet() async {
        let gate = RefreshGate()
        let (store, _, _) = await downloadsWithDmg(gate)
        await gate.armForCandidates()
        let preparing = Task { await store.prepareReview() }
        await gate.waitForParked(1)
        store.clearSelection()
        await gate.release()
        await preparing.value
        #expect(store.review == nil)
        #expect(!store.isPreparingReview)
        #expect(store.phase == .map)
    }

    @Test func leavingTheModuleDropsTheDryRunAndANewOneOwnsTheSheet() async {
        let gate = RefreshGate()
        let (store, dmg, zip) = await downloadsWithDmg(gate)
        await gate.armForCandidates()
        let first = Task { await store.prepareReview() }
        await gate.waitForParked(1)
        // Another module took the column (SpaceMapScreen.onDisappear).
        store.abandonReview()
        #expect(!store.isPreparingReview)
        // Back again, the selection grows and the user asks once more while the first dry run is still out.
        store.toggle(zip)
        let second = Task { await store.prepareReview() }
        await gate.waitForParked(2)
        #expect(store.isPreparingReview)
        await gate.release()
        await first.value
        await second.value
        // Whatever order they finish in, only the second dry run lands, and the flag is its to clear.
        let review = try! #require(store.review)
        #expect(Set(review.admitted.map(\.name)) == [dmg.name, zip.name])
        #expect(!store.isPreparingReview)
    }

    @Test func aStopWhileTheFirstMapOpensLeavesTheStartScreen() async {
        let gate = RefreshGate()
        var services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        services.disk = GatedDisk(base: services.disk, gate: gate)
        let store = SpaceMapStore(services: services)
        await store.refreshTargets()
        // The scan finishes and the map's first level read parks: 중지 (Esc) lands in that window.
        await gate.arm()
        store.startScan()
        await gate.waitForParked(1)
        #expect(store.phase == .scanning)
        store.cancelScan()
        #expect(store.phase == .idle)
        await gate.release()
        try? await Task.sleep(for: .milliseconds(50))
        // The stop stands: no map flips in over the start screen.
        #expect(store.phase == .idle)
        #expect(store.rootNode == nil && store.levelID == nil && store.currentRows.isEmpty)
        #expect(store.navigation == nil)
        // A new scan still opens its map.
        store.startScan()
        await store.awaitTask()
        #expect(store.phase == .map && store.levelID == store.rootNode?.id)
    }

    @Test func aStopWhileARescanOpensKeepsTheMapThatWasThere() async {
        let gate = RefreshGate()
        let store = await gatedStore(gate)
        await open(store, "Users")
        let users = try! #require(store.currentFolder)
        let before = store.scannedAt
        await gate.arm()
        store.startScan()
        await gate.waitForParked(1)
        store.cancelScan()
        #expect(store.phase == .map)
        await gate.release()
        try? await Task.sleep(for: .milliseconds(50))
        // Still the old map, on the level it was on.
        #expect(store.phase == .map)
        #expect(store.levelID == users.id)
        #expect(store.breadcrumbs.map(\.name) == ["/", "Users"])
        #expect(store.scannedAt == before)
    }

    @Test func theInfoPopoverNamesTheNodeItWasLoadedFor() async {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        let dmg = row(store, "Docker.dmg")!
        let zip = row(store, "사진 백업 2025.zip")!
        store.hover(dmg.id)
        await store.showInfo(dmg)
        #expect(store.infoNode?.id == dmg.id && store.infoNodeID == dmg.id)
        // The pointer moves on to another row while the popover is up: the popover still describes Docker.dmg.
        store.hover(zip.id, from: .map)
        #expect(store.inspectedNode?.id == zip.id)
        #expect(store.infoNode?.id == dmg.id)
        #expect(store.info?.path == "/Users/jaewoo/Downloads/Docker.dmg")
        store.dismissInfo()
        #expect(store.info == nil && store.infoNode == nil && store.infoNodeID == nil)
        // A new map drops it too.
        await store.showInfo(zip)
        #expect(store.infoNode?.id == zip.id)
        store.startOver()
        #expect(store.info == nil && store.infoNode == nil)
    }

    @Test func theMapSaysWhenItWasComputedAsAClockTime() throws {
        let seoul = try #require(TimeZone(identifier: "Asia/Seoul"))
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = seoul
        func at(_ y: Int, _ mo: Int, _ d: Int, _ h: Int, _ mi: Int) -> Date {
            calendar.date(from: DateComponents(year: y, month: mo, day: d, hour: h, minute: mi))!
        }
        let now = at(2026, 10, 28, 16, 40)
        #expect(SpaceMapText.computedAt(at(2026, 10, 28, 15, 7), now: now, timeZone: seoul) == "오후 3:07에 계산함")
        #expect(SpaceMapText.computedAt(at(2026, 10, 28, 9, 30), now: now, timeZone: seoul) == "오전 9:30에 계산함")
        #expect(SpaceMapText.computedAt(at(2026, 10, 26, 15, 7), now: now, timeZone: seoul) == "10월 26일 오후 3:07에 계산함")
        #expect(SpaceMapText.computedAt(at(2025, 12, 31, 23, 50), now: now, timeZone: seoul)
            == "2025년 12월 31일 오후 11:50에 계산함")
    }

    @Test func targetsCarryTheirDeletionPolicy() async {
        let store = SpaceMapStore(services: Services.fake(timing: .instant))
        await store.refreshTargets()
        #expect(store.targets.count == 3)
        #expect(store.chosenTarget?.isRootFileSystem == true)
        let policies = Set(store.targets.map { SpaceMapText.policy($0.deletion).badge })
        #expect(policies == ["쓰기 가능", "휴지통만", "보기 전용"])
        let ssd = store.targets.first { $0.name == "백업 SSD" }!
        store.choose(ssd)
        #expect(store.chosenTarget?.id == ssd.id)
        #expect(store.chosenFolder == nil)
    }

    // MARK: Visual-review fixes (2026-11-03)

    @Test func theSheetsRowsAddUpToTheTotalItStates() async throws {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        let zip = try #require(row(store, "사진 백업 2025.zip"))
        let dmg = try #require(row(store, "Docker.dmg"))
        store.toggle(zip)
        store.toggle(dmg)
        await store.prepareReview()
        let review = try #require(store.review)
        // Rounded on their own the rows read 6.3 + 1.6 = 7.9 beside "8.0 GB" (bar, legend, message).
        #expect(SpaceMapText.size(review.bytes) == "8.0 GB")
        #expect(SpaceMapText.size(store.selectedBytesTotal) == "8.0 GB")
        let rows = SpaceMapText.sizes(review.admitted.map(\.bytes), addingUpTo: review.bytes)
        #expect(Set(rows) == ["6.34 GB", "1.62 GB"])
        #expect(Self.shownSum(rows) == Self.shown(SpaceMapText.size(review.bytes)))
        // Rows that already add up keep their usual form; a single row is always the total's own.
        #expect(SpaceMapText.sizes([1_200_000_000, 800_000_000], addingUpTo: 2_000_000_000) == ["1.2 GB", "800 MB"])
        #expect(SpaceMapText.sizes([7_960_000_000], addingUpTo: 7_960_000_000) == ["8.0 GB"])
        // Three parts: 6.34 + 4.76 + 1.62 = 12.72, read 12.7 = the total's 12.7.
        let three = SpaceMapText.sizes([6_340_000_000, 4_760_000_000, 1_620_000_000], addingUpTo: 12_720_000_000)
        #expect(Self.shownSum(three) == Self.shown(SpaceMapText.size(12_720_000_000)))
        // Rows that are not the total's parts are written as usual.
        #expect(SpaceMapText.sizes([1_000_000_000, 1_000_000_000], addingUpTo: 5_000_000_000) == ["1.0 GB", "1.0 GB"])
    }

    /// The sum of shown sizes, rounded the way the total is written (one decimal in GB here).
    private static func shownSum(_ texts: [String]) -> Double {
        (texts.map(shown).reduce(0, +) * 10).rounded() / 10
    }

    private static func shown(_ text: String) -> Double {
        let parts = text.split(separator: " ")
        let value = Double(parts[0]) ?? 0
        return parts[1] == "MB" ? value / 1000 : value
    }

    @Test func theConfirmKeepsTheMapUntilTheSheetIsGone() async throws {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        store.toggle(try #require(row(store, "Docker.dmg")))
        await store.prepareReview()
        let review = try #require(store.review)
        store.acceptReview()
        // The sheet closes; the screen (and so the bar and the toolbar) is still the map while it fades.
        #expect(store.review == nil)
        #expect(store.acceptedReview?.id == review.id)
        #expect(store.phase == .map)
        // The bar's primary pressed meanwhile opens no second sheet.
        await store.prepareReview()
        #expect(store.review == nil && !store.isPreparingReview)
        // The sheet's onDismiss starts the move.
        store.startAcceptedReview()
        #expect(store.acceptedReview == nil)
        #expect(store.phase == .removing)
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.runName(path: "/Users/jaewoo/Downloads/Docker.dmg") == "Docker.dmg")
        // A second start is a no-op.
        store.startAcceptedReview()
        #expect(store.phase == .done)
    }

    @Test func aNewScanDropsAnAcceptedReviewThatNeverStarted() async throws {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        store.toggle(try #require(row(store, "Docker.dmg")))
        await store.prepareReview()
        store.acceptReview()
        store.startScan()
        #expect(store.acceptedReview == nil)
        await store.awaitTask()
        store.startAcceptedReview()
        #expect(store.phase == .map)
        #expect(row(store, "Users") != nil)
    }

    @Test func foldersAreNamedAsFinderNamesThem() async throws {
        #expect(SpaceMapText.finderFolderName(path: "/Users") == "사용자")
        #expect(SpaceMapText.finderFolderName(path: "/Applications") == "응용 프로그램")
        #expect(SpaceMapText.finderFolderName(path: "/Library") == "라이브러리")
        #expect(SpaceMapText.finderFolderName(path: "/System") == "시스템")
        #expect(SpaceMapText.finderFolderName(path: "/Users/Shared") == "공유")
        #expect(SpaceMapText.finderFolderName(path: "/Users/jaewoo/Downloads") == "다운로드")
        #expect(SpaceMapText.finderFolderName(path: "/Users/jaewoo/Pictures") == "그림")
        // Only in their place: the same names elsewhere keep their own.
        #expect(SpaceMapText.finderFolderName(path: "/Users/jaewoo/Projects/Downloads") == nil)
        #expect(SpaceMapText.finderFolderName(path: "/Users/Shared/Downloads") == nil)
        #expect(SpaceMapText.finderFolderName(path: "/private") == nil)

        let (store, _) = await scannedStore()
        let users = try #require(row(store, "Users"))
        #expect(store.displayName(users) == "사용자")
        #expect(store.displayName(try #require(row(store, "Applications"))) == "응용 프로그램")
        // The root keeps the volume's name; the model keeps the POSIX name for paths and lookups.
        #expect(store.displayName(try #require(store.rootNode)) == "Macintosh HD")
        #expect(users.name == "Users" && store.path(of: users) == "/Users")
        await open(store, "Users", "jaewoo", "Downloads")
        #expect(store.breadcrumbs.map(store.displayName) == ["Macintosh HD", "사용자", "jaewoo", "다운로드"])
        // Files keep their names, extension included.
        #expect(store.displayName(try #require(row(store, "Docker.dmg"))) == "Docker.dmg")
        // A selection made here is named the same way in the sheet.
        store.toggle(try #require(row(store, "Docker.dmg")))
        await store.prepareReview()
        #expect(store.review?.admitted.map(\.name) == ["Docker.dmg"])
        // A new map reads its names again.
        store.startOver()
        #expect(store.displayNames.isEmpty)
    }

    @Test func theVolumeRootSaysItIncludesThePurgeableSpace() async throws {
        let (store, _) = await scannedStore()
        let root = try #require(store.rootNode)
        let usage = try #require(store.usage)
        #expect(usage.purgeable > 0)
        #expect(store.isVolumeRoot(root))
        #expect(store.rootSizeNote(root) == "정리 가능 \(SpaceMapText.size(usage.purgeable)) 포함")
        // The scan's ring measures toward the same base the root reads.
        #expect(store.scanTotalBytes == usage.used + usage.purgeable)
        #expect(store.rootSizeNote(try #require(row(store, "Users"))) == nil)
        #expect(SpaceMapText.purgeableNote(0) == nil)

        let (folderStore, _) = await scannedStore(folder: true)
        let folderRoot = try #require(folderStore.rootNode)
        #expect(!folderStore.isVolumeRoot(folderRoot))
        #expect(folderStore.rootSizeNote(folderRoot) == nil)
        #expect(folderStore.scanTotalBytes == nil)
    }

    @Test func bubblesWriteTheMapsOwnNamesShortWhenTheyWouldBeCut() {
        let width: (String) -> Double = { Double($0.count) * 10 }
        let small = SpaceMapText.smallItemsForms(count: 2)
        #expect(small == ["작은 항목 2개", "작은 항목"])
        #expect(SpaceMapText.longestFitting(small, width: 100, measure: width) == "작은 항목 2개")
        #expect(SpaceMapText.longestFitting(small, width: 60, measure: width) == "작은 항목")
        // Nothing fits: the shortest, which the bubble then cuts.
        #expect(SpaceMapText.longestFitting(small, width: 10, measure: width) == "작은 항목")
        let unscanned = MapNode(id: 7, name: "", bytes: 1, itemCount: 0, kind: [], extra: .synthetic, synthetic: .unscanned,
                                cloud: .local)
        #expect(SpaceMapText.bubbleForms(unscanned) == ["스캔하지 못한 공간", "못 잰 공간"])
        // A real file has one form: its name, cut in the middle by the bubble.
        let file = MapNode(id: 8, name: "Docker.dmg", bytes: 1, itemCount: 1, kind: [], extra: [], cloud: .local)
        #expect(SpaceMapText.bubbleForms(file).isEmpty)
    }

    @MainActor @Test func theStartScreenKeepsItsPanelBesideTheColumnUntilItCannot() {
        let arrangement = SpaceMapIdleArrangement.standard
        // The default window (1200 pt, 228 pt sidebar): the column keeps its hero row with the full keycap hint
        // (508 pt), the panel 336, 64 apart.
        #expect(arrangement.plan(width: 908) == .init(sideBySide: true, column: 508, panel: 336))
        // Narrower: the panel gives way first, to 280.
        let middle = arrangement.plan(width: 780)
        #expect(middle.sideBySide && middle.panel == 280 && middle.column == 436)
        // The minimum window (900 pt, 240 pt sidebar): the panel under the column, at its width.
        #expect(arrangement.plan(width: 608) == .init(sideBySide: false, column: 560, panel: 560))
        #expect(arrangement.plan(width: 500) == .init(sideBySide: false, column: 500, panel: 500))
    }

    @MainActor @Test func theMapSharesANarrowDetailWithoutAFixedWidthItCannotGiveUp() {
        let wide = SpaceMapMapLayout(width: 908)
        #expect(!wide.stacksStrip && wide.listWidth == 300 && !wide.compactPanel && !wide.stacksInspector)
        // The minimum window (900 pt, 228 pt sidebar): the strip under the title, a 240 pt list, the panel header's
        // controls closer together, the inspector's labelled actions on a line of their own.
        let narrow = SpaceMapMapLayout(width: 608)
        #expect(narrow.stacksStrip && narrow.listWidth == 240 && narrow.compactPanel && narrow.stacksInspector)
        #expect(narrow.bubblePanelWidth >= 330)
        // Just under the default window the inspector is still one line.
        #expect(!SpaceMapMapLayout(width: 820).stacksInspector)
        #expect(SpaceMapMapLayout(width: 780).stacksInspector)
        // The sidebar dragged to its widest at the minimum window as well.
        let narrowest = SpaceMapMapLayout(width: 536)
        #expect(narrowest.listWidth == 200 && narrowest.bubblePanelWidth >= 310)
        // In between the list narrows so the bubble panel keeps its labelled inspector.
        #expect(SpaceMapMapLayout(width: 850).listWidth == 270)
    }

    @Test func theSelectedRowsOnTheMapAddUpToTheSelectionTotal() async throws {
        let (store, _) = await scannedStore()
        await open(store, "Users", "jaewoo", "Downloads")
        let zip = try #require(row(store, "사진 백업 2025.zip"))
        let dmg = try #require(row(store, "Docker.dmg"))
        store.toggle(zip)
        // One row is the total itself.
        #expect(store.selectionSizeTexts().isEmpty)
        #expect(store.sizeText(zip, in: store.selectionSizeTexts()) == "6.3 GB")
        store.toggle(dmg)
        // 6.3 + 1.6 would read 7.9 beside "그중 선택 8.0 GB" and "휴지통으로 옮기기 8.0 GB".
        let texts = store.selectionSizeTexts()
        #expect(SpaceMapText.size(store.selectedBytesTotal) == "8.0 GB")
        #expect(store.sizeText(zip, in: texts) == "6.34 GB")
        #expect(store.sizeText(dmg, in: texts) == "1.62 GB")
        #expect(Self.shownSum([store.sizeText(zip, in: texts), store.sizeText(dmg, in: texts)])
            == Self.shown(SpaceMapText.size(store.selectedBytesTotal)))
        // The sheet writes them the same way.
        await store.prepareReview()
        let review = try #require(store.review)
        #expect(Set(SpaceMapText.sizes(review.admitted.map(\.bytes), addingUpTo: review.bytes)) == ["6.34 GB", "1.62 GB"])
        store.cancelReview()
        // Unselected rows keep their usual size.
        let other = try #require(store.currentRows.first { !store.isSelected($0) })
        #expect(store.sizeText(other, in: texts) == SpaceMapText.size(other.bytes))
        // A row in a smaller unit is finer already: "910 MB" stays, never "910.0 MB".
        let lecture = try #require(row(store, "강의 자료"))
        store.toggle(lecture)
        let three = store.selectionSizeTexts()
        #expect(store.sizeText(lecture, in: three) == SpaceMapText.size(lecture.bytes))
        #expect(!store.sizeText(lecture, in: three).contains(".0 MB"))
        #expect(Self.shownSum([zip, dmg, lecture].map { store.sizeText($0, in: three) })
            == Self.shown(SpaceMapText.size(store.selectedBytesTotal)))
        store.toggle(lecture)
        // On another level this level holds none (or only some) of the parts: the usual sizes.
        await store.goBackAndWait()
        #expect(store.selectionSizeTexts().isEmpty)
    }

    @MainActor @Test func thePathFoldsBeforeTheFolderOnScreenIsCut() {
        // As drawn: the root's glyph 33, "사용자" 49, "jaewoo" 57; the folder on screen "다운로드" 67.
        let ancestors: [CGFloat] = [33, 49, 57]
        func plan(_ available: CGFloat) -> SpaceMapCrumbFit {
            SpaceMapCrumbFit.plan(ancestorWidths: ancestors, currentWidth: 67, available: available)
        }
        // Room for all (33 + 49 + 57 + 67 + 3 × 12 = 242): every crumb, the current one at its own width.
        #expect(plan(400) == .init(items: [.node(0), .node(1), .node(2), .node(3)], currentWidth: 67))
        // Then the root and the last two (217), the root and the last one (148).
        #expect(plan(230).items == [.node(0), .fold(1..<2), .node(2), .node(3)])
        #expect(plan(150).items == [.node(0), .fold(1..<3), .node(3)])
        // The minimum window (about 114 pt): "…" and the folder on screen, still whole (103).
        #expect(plan(114) == .init(items: [.fold(0..<3), .node(3)], currentWidth: 67))
        // Narrower than any plan: the last one, the folder on screen cut to what is left.
        #expect(plan(80) == .init(items: [.fold(0..<3), .node(3)], currentWidth: 80 - 24 - 12))
        // A path of five keeps the root and the last two while they fit (the long-path rule).
        let five = SpaceMapCrumbFit.plan(ancestorWidths: [33, 40, 40, 40], currentWidth: 60, available: 400)
        #expect(five.items == [.node(0), .fold(1..<3), .node(3), .node(4)])
        // Measured with the crumbs' fonts: the volume root alone fits the minimum window's room, uncut.
        let root = SpaceMapCrumbFit.plan(names: ["Macintosh HD"], available: 114)
        #expect(root.items == [.node(0)] && root.currentWidth <= 114 && root.currentWidth >= 110)
        let downloads = SpaceMapCrumbFit.plan(names: ["Macintosh HD", "사용자", "jaewoo", "다운로드"], available: 114)
        #expect(downloads.items == [.fold(0..<3), .node(3)])
    }

    @MainActor @Test func aSmallItemsBubbleKeepsItsCountOnTheSizeLineWhenItFits() {
        // r = 39: "작은 항목 2개" (66 pt) does not fit the 61 pt line, "작은 항목" (45) does; "2개 · 14.6 GB" (72) not.
        #expect(SpaceMapText.longestFitting(SpaceMapText.smallItemsForms(count: 2), width: 61) { Self.measure($0, 12) }
            == "작은 항목")
        #expect(SpaceMapText.longestFitting(["2개 · 14.6 GB", "14.6 GB"], width: 61) { Self.measure($0, 11.5, digits: true) }
            == "14.6 GB")
        // A bigger bubble (r = 50, 79 pt) has room for the count on the size line.
        #expect(SpaceMapText.longestFitting(["13개 · 6.7 GB", "6.7 GB"], width: 79) { Self.measure($0, 11.5, digits: true) }
            == "13개 · 6.7 GB")
    }

    /// GlintBubble's fonts: the name in semibold, the size line in regular tabular digits.
    private static func measure(_ text: String, _ size: CGFloat, digits: Bool = false) -> Double {
        let font = digits ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: .regular)
            : NSFont.systemFont(ofSize: size, weight: .semibold)
        return Double((text as NSString).size(withAttributes: [.font: font]).width)
    }
}

extension String {
    var containsHangul: Bool { unicodeScalars.contains { (0xAC00...0xD7A3).contains($0.value) } }
}

// MARK: - Test doubles

/// Parks level reads (`children(of:limit:)`) while armed, so a navigation can be overtaken mid-refresh.
actor RefreshGate {
    private var armed = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private(set) var parked = 0
    /// Parks the review's candidate read instead of level reads (the dry run's first step).
    private var armedForCandidates = false

    func arm() { armed = true }
    func armForCandidates() { armedForCandidates = true }

    func pass() async {
        guard armed else { return }
        parked += 1
        await withCheckedContinuation { waiters.append($0) }
    }

    func passCandidates() async {
        guard armedForCandidates else { return }
        parked += 1
        await withCheckedContinuation { waiters.append($0) }
    }

    func release() {
        armed = false
        armedForCandidates = false
        let resumed = waiters
        waiters = []
        for waiter in resumed { waiter.resume() }
    }

    /// Waits (bounded) until `count` reads are parked.
    func waitForParked(_ count: Int) async {
        var tries = 0
        while parked < count, tries < 400 {
            tries += 1
            try? await Task.sleep(for: .milliseconds(5))
        }
    }
}

nonisolated struct GatedDisk: DiskScanning {
    let base: any DiskScanning
    let gate: RefreshGate

    func scan(_ request: ScanRequest) -> AsyncStream<DiskScanEvent> { base.scan(request) }

    func makeSession(_ tree: FileTree, scanRoot: AllowedRoot, ignore: IgnoreMatcher) -> any MapBrowsing {
        GatedSession(base: base.makeSession(tree, scanRoot: scanRoot, ignore: ignore), gate: gate)
    }
}

nonisolated struct GatedSession: MapBrowsing {
    let base: any MapBrowsing
    let gate: RefreshGate

    func rootNode() async -> MapNode { await base.rootNode() }
    func node(_ id: FileTree.NodeID) async -> MapNode? { await base.node(id) }
    func children(of id: FileTree.NodeID, limit: Int) async -> [MapNode] {
        await gate.pass()
        return await base.children(of: id, limit: limit)
    }
    func ancestors(of id: FileTree.NodeID) async -> [MapNode] { await base.ancestors(of: id) }
    func url(of id: FileTree.NodeID) async -> URL? { await base.url(of: id) }
    func info(of id: FileTree.NodeID) async -> ItemInfo? { await base.info(of: id) }
    func expandPackage(_ id: FileTree.NodeID) async throws(GlintError) -> [MapNode] { try await base.expandPackage(id) }
    func candidates(for ids: [FileTree.NodeID]) async -> (admitted: [Candidate], refused: [RefusedItem]) {
        await gate.passCandidates()
        return await base.candidates(for: ids)
    }
    func markRemoved(_ ids: [FileTree.NodeID]) async { await base.markRemoved(ids) }
}

/// The fake volumes, except that no volume's usage can be read.
nonisolated struct NoUsageVolumes: VolumeProviding {
    let base: FakeVolumes

    func scanTargets() async -> [ScanTarget] { await base.scanTargets() }
    func usage(for url: URL) async throws(GlintError) -> VolumeUsage {
        throw GlintError.volumeUnavailable(name: url.lastPathComponent)
    }
    func changes() -> AsyncStream<VolumeChange> { base.changes() }
}

/// Counts packer runs (the store packs on the main actor, so a plain counter is enough).
nonisolated final class PackCounter: @unchecked Sendable {
    var calls = 0
}

nonisolated struct CountingPacker: BubbleLayoutComputing {
    let base: any BubbleLayoutComputing
    let counter: PackCounter

    func layout(_ children: [BubbleInput], options: BubbleLayoutOptions) -> BubbleLayout {
        counter.calls += 1
        return base.layout(children, options: options)
    }
}
