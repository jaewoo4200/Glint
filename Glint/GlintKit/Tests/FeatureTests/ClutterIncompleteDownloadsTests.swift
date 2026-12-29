import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

/// The downloads tab's unfinished downloads: the 미완료 filter, the row badge, and rows that may still be arriving.
@Suite struct ClutterIncompleteDownloadsTests {
    private func scanned(_ world: FakeWorld = FakeWorld(sample: .standard)) async -> ClutterStore {
        let store = ClutterStore(services: .fake(timing: .instant, world: world),
                                 defaults: TestDefaults.suite("clutter.incomplete"))
        store.startScan()
        await store.awaitTask()
        return store
    }

    private func download(_ store: ClutterStore, _ name: String) throws -> ClutterFile {
        try #require(store.files(for: .downloads).first { $0.candidate.name == name })
    }

    @Test func theIncompleteFilterListsOnlyUnfinishedDownloads() async throws {
        let store = await scanned()
        #expect(store.incompleteDownloadCount == 3)
        #expect(store.visibleFiles(.downloads).count == 20)

        store.incompleteOnly = true

        let rows = store.visibleFiles(.downloads)
        #expect(rows.count == 3)
        #expect(rows.allSatisfy { $0.kinds.contains(.incompleteDownload) })
        // The age chips count within the filter in force: the .crdownload arrived today, the others days ago.
        #expect(store.downloads(olderThan: nil).count == 3)
        #expect(store.downloads(olderThan: .week).isEmpty)
        // The tab's totals still list every item (the filter only narrows the list).
        #expect(store.count(for: .downloads) == 20)
        store.startOver()
        #expect(!store.incompleteOnly)
    }

    @Test func aDownloadThatMayStillBeArrivingCannotBePicked() async throws {
        let store = await scanned()
        let chrome = try download(store, "ubuntu-25.10-desktop-arm64.iso.crdownload")
        let safari = try download(store, "Xcode_26.2.xip.download")
        let firefox = try download(store, "dataset-2026.tar.gz.part")

        store.setSelected(chrome, true)
        store.toggle(safari)
        store.setSelected(firefox, true)

        #expect(!store.canSelect(chrome) && !store.isSelected(chrome))
        #expect(!store.canSelect(safari) && !store.isSelected(safari))
        #expect(store.isSelected(firefox))
        #expect(store.lockReason(chrome) == "받는 중일 수 있어요")
        #expect(store.lockReason(firefox) == nil)
        #expect(ClutterCopy.lockedReason(lastCopy: false, cloud: false, arriving: true) == "받는 중일 수 있어요")
        let plan = await store.plan()
        #expect(plan.items.map(\.id) == [firefox.id])
    }

    @Test func aLargeFileInsideAnArrivingBundleCannotBePickedFromAnotherTab() async throws {
        var sample = SampleData.standard
        let bundle = sample.home + "/Downloads/Xcode_26.2.xip.download"
        let owner = try #require(sample.items.first { $0.path == bundle })
        sample.items.append(SampleItem(path: bundle + "/Xcode_26.2.xip", kind: .file, bytes: 2_700_000_000, files: 1,
                                       modified: owner.modified, ownerUID: owner.ownerUID))
        let store = await scanned(FakeWorld(sample: sample))
        let inner = try #require(store.largeFiles.first { $0.candidate.name == "Xcode_26.2.xip" })

        store.setSelected(inner, true)

        #expect(store.isArriving(inner) && !store.isSelected(inner))
        #expect(store.lockReason(inner) == ClutterCopy.arrivingReason)
    }

    @Test func aQuitBrowserLetsItsDownloadBePickedAfterANewScan() async throws {
        let world = FakeWorld(sample: .standard)
        world.quit(bundleID: "com.google.Chrome")
        world.advance(by: .seconds(3600))

        let store = await scanned(world)
        let chrome = try download(store, "ubuntu-25.10-desktop-arm64.iso.crdownload")
        store.setSelected(chrome, true)

        #expect(store.isSelected(chrome))
        #expect(store.lockReason(chrome) == nil)
    }

    @Test func theRowBadgeSaysHowFarAndWhichBrowser() async throws {
        let store = await scanned()
        let chromeRow = try download(store, "ubuntu-25.10-desktop-arm64.iso.crdownload")
        let firefoxRow = try download(store, "dataset-2026.tar.gz.part")
        let chrome = try #require(chromeRow.download)
        let firefox = try #require(firefoxRow.download)

        #expect(ClutterCopy.incompleteBadge(chrome) == "미완료 · 41 % · Chrome")
        #expect(ClutterCopy.incompleteBadge(firefox) == "미완료 · Firefox")
        #expect(ClutterCopy.browserName(.chromiumFamily) == "Chromium 계열")
        #expect(DownloadBrowser.allCases.allSatisfy { !ClutterCopy.browserName($0).isEmpty })
        #expect(ClutterCopy.incompleteFilterTitle == "미완료")
    }

    @Test func pickingUnfinishedDownloadsLeavesTheFoundTotalsAlone() async throws {
        let store = await scanned()
        let result = try #require(store.result)
        let found = (result.foundBytes, result.foundCount)
        let firefox = try download(store, "dataset-2026.tar.gz.part")

        store.setSelected(firefox, true)

        #expect(store.result?.foundBytes == found.0 && store.result?.foundCount == found.1)
        #expect(store.selectedBytes <= store.listedBytes)
    }
}
