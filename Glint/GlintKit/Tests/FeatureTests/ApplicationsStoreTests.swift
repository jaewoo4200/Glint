import AppKit
import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import SwiftUI
import Synchronization
import Testing

/// ApplicationsStore over the fake world: groups and counts, Slack's preselected resources, the uninstall flow end to
/// end (plan → execute → gone from the list, one number from the bar to the done hero), the will-not-quit skip and
/// its force-quit retry, leftovers (regenerable kinds only) and the installer Trash plan.
@Suite struct ApplicationsStoreTests {
    private func makeStore(_ world: FakeWorld = FakeWorld(sample: .standard)) -> ApplicationsStore {
        let defaults = TestDefaults.suite("apps")
        return ApplicationsStore(services: .fake(timing: .instant, world: world), defaults: defaults)
    }

    private func scanned(_ world: FakeWorld = FakeWorld(sample: .standard)) async -> ApplicationsStore {
        let store = makeStore(world)
        store.scan()
        await store.awaitTask()
        return store
    }

    private func app(_ store: ApplicationsStore, _ bundleID: String) throws -> InstalledApp {
        try #require(store.apps.first { $0.bundleID == bundleID })
    }

    @Test func groupsAndCountsOnTheFakeWorld() async throws {
        let store = await scanned()
        #expect(store.phase == .browsing)
        #expect(store.catalogFinished && store.overview?.isComplete == true)
        #expect(store.count(for: .all) == 11)   // 12 apps, the system app only under 출처별 › 시스템
        #expect(store.unusedApps.map(\.name) == ["IntelliJ IDEA"])          // Spotify is on the ignore list
        #expect(store.count(for: .unused) == 1)
        #expect(store.count(for: .leftovers) == 4)
        #expect(store.count(for: .installers) == 8)
        #expect(store.count(for: .selected) == 0)
        #expect(store.sourceGroups == [.appStore, .direct, .system])
        #expect(store.count(for: .store(.appStore)) == 2)
        #expect(store.count(for: .store(.direct)) == 9)
        #expect(store.count(for: .store(.system)) == 1)
        #expect(store.topVendors.first == "Apple" && store.count(for: .vendor("Apple")) == 2)
        #expect(store.reclaimableBytes == store.leftoversBytes + store.installersBytes)

        // Size order by default; search narrows the list, not the counts.
        let sizes = store.visibleAppRows.compactMap(\.totalBytes)
        #expect(sizes == sizes.sorted(by: >))
        store.searchText = "slack"
        #expect(store.visibleAppRows.map(\.name) == ["Slack"])
        #expect(store.count(for: .all) == 11)   // 12 apps, the system app only under 출처별 › 시스템
        store.searchText = ""
        store.sortKey = .name
        let names = store.visibleAppRows.map(\.name)
        #expect(zip(names, names.dropFirst()).allSatisfy { $0.localizedStandardCompare($1) != .orderedDescending })

        // System apps and Glint are listed but never selectable.
        let calculator = try app(store, "com.apple.calculator")
        let glint = try #require(store.apps.first { $0.removability == .glintItself })
        store.toggle(calculator)
        store.toggle(glint)
        #expect(store.checkedApps.isEmpty)
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.toggle(slack)
        #expect(store.apps(in: .selected).map(\.id) == [slack.id] && store.barCount == 1)
        store.clearSelection()
        #expect(store.barCount == 0)

        // A summary for the idle panel and the history.
        let summary = try #require(store.lastScan)
        #expect(summary.module == .applications && summary.totalBytes == store.reclaimableBytes)
        #expect(summary.itemCount == 12)
    }

    @Test func slackResourcesPreselectTheConfidentUnsharedKinds() async throws {
        let store = await scanned()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        await store.loadResources(for: slack)
        let resources = store.resourceList(for: slack.id)
        #expect(resources.first?.kind == .bundle)
        let checked = resources.filter { store.isChecked($0, appID: slack.id) }
        #expect(Set(checked.map(\.kind)).isSuperset(of: [.bundle, .caches, .applicationSupport, .httpStorage]))
        #expect(checked.allSatisfy { $0.score >= 80 && $0.sharedWith.isEmpty && !$0.tccProtected && $0.refusal == nil })
        #expect(resources.filter { !store.isChecked($0, appID: slack.id) }.allSatisfy { !$0.isPreselected(mode: .uninstall) })
        #expect(resources.allSatisfy { $0.tccProtected || $0.bytes != nil })    // sized after loading
        // Until a checkbox changes, the app counts with the catalog's total (the row's number).
        store.toggle(slack)
        #expect(store.selectedAppsBytes == slack.totalBytes)
        #expect(store.checkedResourceSummary(for: slack.id).bytes == slack.totalBytes)

        // Unchecking a resource changes the bar; unchecking everything unchecks the app.
        let cache = try #require(resources.first { $0.kind == .caches })
        store.toggle(cache, of: slack)
        #expect(store.selectedAppsBytes == (slack.totalBytes ?? 0) - (cache.bytes ?? 0))
        for r in resources where store.isChecked(r, appID: slack.id) { store.toggle(r, of: slack) }
        #expect(!store.isChecked(slack))

        // A system app yields only its refused, locked bundle.
        let calculator = try app(store, "com.apple.calculator")
        await store.loadResources(for: calculator)
        let calc = store.resourceList(for: calculator.id)
        #expect(calc.map(\.kind) == [.bundle] && calc.allSatisfy(store.isLocked) && calc.first?.refusal == .systemApp)
    }

    @Test func uninstallFlowEndToEnd() async throws {
        let store = await scanned()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.toggle(slack)
        let barBytes = store.selectedAppsBytes
        let plan = await store.planUninstall()
        #expect(plan.mode == .uninstall && plan.selections.count == 1)
        #expect(plan.toQuit.map(\.id) == [slack.id])
        #expect(plan.userDisposal.items.contains { $0.id == slack.id })
        #expect(plan.userDisposal.items.allSatisfy { $0.method == .moveToTrash })   // Put Back restores the whole app
        #expect(plan.estimatedBytes == barBytes)                                     // bar == sheet

        store.execute(plan)
        await store.awaitTask()
        #expect(store.phase == .done && store.doneMode == .uninstall)
        #expect(store.report?.completedApps == [slack.id])
        #expect(!store.apps.contains { $0.id == slack.id })
        #expect(store.checkedApps.isEmpty)
        #expect(store.outcomes.count == 1 && store.outcomes.first?.state == .done)
        #expect(store.outcomes.first?.movedCount == plan.userDisposal.items.count)
        #expect(store.doneBytes == plan.estimatedBytes)                              // sheet == done hero
        #expect(store.doneSubjectCount == 1 && store.doneSkipped.isEmpty && store.failedItems.isEmpty)
        #expect(store.notes.isEmpty || store.notes.allSatisfy { !$0.isEmpty })
        #expect(store.overview?.appCount == 11)
        // The done screen's audit panel names this month's log of the shared engine, and the hero its run time.
        #expect(store.runFinishedAt != nil && store.doneDuration >= 0)
        #expect(store.deletionLogURL.path(percentEncoded: false).hasPrefix(AppPaths.deletionLogDirectory.path(percentEncoded: false)))
        #expect(store.deletionLogURL.lastPathComponent.hasPrefix("deletions-") && store.deletionLogURL.pathExtension == "jsonl")
        #expect(AppsCopy.duration(0.2) == "1초" && AppsCopy.duration(14) == "14초")
        #expect(AppsCopy.duration(65) == "1분 5초" && AppsCopy.duration(120) == "2분")
        // The hero's facts (§10.11): the count line with the run time, the free space before → after only when it
        // really moved (to the Trash frees nothing yet), and the Trash sentence every done screen says.
        let facts = AppsDoneView.facts(store)
        #expect(facts.first?.hasPrefix("앱 1개 삭제 · 항목 ") == true && facts.first?.hasSuffix("초") == true)
        let before = try #require(store.doneFreeBefore)
        let after = try #require(store.doneFreeAfter)
        #expect(facts.contains { $0.hasPrefix("여유 공간 ") } == (AppsCopy.bytes(before) != AppsCopy.bytes(after)))
        #expect(facts.last == SpaceReading.trash(store.doneTrashedBytes))
        store.backToBrowsing()
        #expect(store.phase == .browsing && store.count(for: .all) == 10)
    }

    @Test func rootOwnedAppGoesThroughThePrivilegedRouteAndResetKeepsTheBundle() async throws {
        let store = await scanned()
        let kakao = try app(store, "com.kakao.kakaotalkmac")
        let plan = await store.plan(for: kakao, mode: .uninstall)
        #expect(plan.privileged.map(\.kind) == [.appBundle] && plan.privilegedRoute == .finderAppleEvent)

        let chrome = try app(store, "com.google.chrome")
        let reset = await store.plan(for: chrome, mode: .reset)
        #expect(reset.mode == .reset && !reset.userDisposal.items.contains { $0.id == chrome.id })
        store.execute(reset)
        await store.awaitTask()
        #expect(store.doneMode == .reset && store.apps.contains { $0.id == chrome.id })   // reset keeps the app
    }

    @Test func anAppThatWillNotQuitIsSkippedThenRetriedWithForceQuit() async throws {
        let store = await scanned(FakeWorld(failures: .appWillNotQuit))
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.toggle(slack)
        store.execute(await store.planUninstall())
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.skipped.map(\.reason) == [UninstallToken.quitTimedOut])
        #expect(store.outcomes.first?.state == .skipped(UninstallToken.quitTimedOut))
        #expect(store.doneBytes == 0 && store.doneSkipped.count == 1)
        #expect(store.apps.contains { $0.id == slack.id })                          // nothing of it was touched

        let retry = try #require(await store.retryPlan(for: slack.id))
        #expect(retry.toQuit.map(\.id) == [slack.id])
        store.execute(retry, forceQuitFirst: true)
        await store.awaitTask()
        #expect(store.phase == .done)
        #expect(store.forceQuitApps == [slack.id])
        #expect(store.outcomes.count == 1 && store.outcomes.first?.state == .done)
        #expect(store.doneSkipped.isEmpty && store.doneBytes == retry.estimatedBytes)
        #expect(!store.apps.contains { $0.id == slack.id })
    }

    @Test func leftoversPreselectOnlyRegenerableKindsAndShrinkAfterRemoval() async throws {
        let store = await scanned()
        store.group = .leftovers
        #expect(store.selectionKind == .leftovers)
        let editor = try #require(store.leftovers.first { $0.id == "com.example.oldeditor" })
        let checked = editor.resources.filter { store.isChecked($0, leftover: editor) }
        #expect(checked.map(\.kind) == [.caches])
        #expect(store.leftovers.allSatisfy { g in g.resources.filter { store.isChecked($0, leftover: g) }.allSatisfy(\.kind.isRegenerable) })
        let retired = try #require(store.leftovers.first { $0.id == "com.example.retired" })
        #expect(store.leftoverCheckCounts(retired).checked == 0)

        let before = store.reclaimableBytes
        let selected = store.selectedLeftoverBytes
        #expect(store.barBytes == selected && store.barCount == store.selectedLeftoverItemCount)
        let plan = await store.planLeftovers()
        #expect(plan.mode == .leftovers && plan.toQuit.isEmpty)
        #expect(plan.selections.allSatisfy { $0.resources.allSatisfy(\.kind.isRegenerable) })
        #expect(plan.estimatedBytes == selected)
        store.execute(plan)
        await store.awaitTask()
        #expect(store.phase == .done && store.doneMode == .leftovers)
        #expect(store.doneBytes == selected)
        let after = try #require(store.leftovers.first { $0.id == "com.example.oldeditor" })
        #expect(!after.resources.contains { $0.kind == .caches } && after.totalBytes == 310_000_000 + 14_000)
        #expect(store.reclaimableBytes == before - selected)
        #expect(store.selectedLeftoverItemCount == 0)                               // nothing regenerable left

        // The group checkbox takes every selectable file.
        store.backToBrowsing()
        store.toggle(leftover: after)
        #expect(store.leftoverCheckCounts(after).checked == after.resources.count)
    }

    @Test func installersAreNeverPreselectedAndGoToTheTrash() async throws {
        let store = await scanned()
        store.group = .installers
        #expect(store.barCount == 0 && store.checkedInstallers.isEmpty)
        let dmg = try #require(store.installers.first { $0.url.lastPathComponent == "Slack-4.46.101-macOS.dmg" })
        #expect(dmg.matchingAppName == "Slack")
        store.toggle(dmg)
        #expect(store.barCount == 1 && store.barBytes == 192_000_000)
        let plan = await store.planInstallers()
        #expect(plan.module == .applications && plan.items.map(\.id) == [dmg.id])
        #expect(plan.items.allSatisfy { $0.method == .moveToTrash } && plan.estimatedBytes == 192_000_000)
        store.trashInstallers(plan)
        await store.awaitTask()
        #expect(store.phase == .done && store.doneMode == .installers)
        #expect(store.doneBytes == 192_000_000 && store.doneItemCount == 1)
        #expect(store.installers.count == 7 && !store.installers.contains { $0.id == dmg.id })
        #expect(store.checkedInstallers.isEmpty)
    }

    @Test func catalogFailureStillBrowsesWithTheListedApps() async throws {
        let store = await scanned(FakeWorld(failures: .appCatalogFails))
        #expect(store.phase == .browsing && store.failure != nil && store.catalogFailed)
        #expect(store.count(for: .all) == 11 && store.apps.allSatisfy(\.totalBytesIsProvisional))
        #expect(store.overview?.isComplete == true && store.leftovers.isEmpty)
        #expect(AppsScanStage.doneCount(store) == AppsScanStage.all.count)   // the failed catalog ends the scan
        // No app was measured: 크기 재기 says so instead of summing the missing sizes to a 0-byte total.
        #expect(AppsScanStage.sizing.state(store, AppsScanProgress(store)) == .done("크기 모름"))
        // Nothing will measure an app any more: a row says "크기 모름", never a calculation that is not happening.
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        #expect(slack.totalBytes == nil && AppsCopy.appSize(slack, catalogFailed: true) == "크기 모름")
        #expect(AppsCopy.appSize(slack) == "계산 중")
        // The scan never looked for leftovers or installers: no "0 B" summary for the idle panel, and no badge.
        #expect(store.lastScan == nil)
        let model = AppModel(services: .fake(timing: .instant, world: FakeWorld(failures: .appCatalogFails)), mode: .fake)
        model.applications.scan()
        await model.applications.awaitTask()
        #expect(model.applications.catalogFailed && model.badge(for: .applications) == nil)
    }

    // MARK: - v2 screens: what the views read

    @Test func openingLeftoversHighlightsTheFirstGroupInTheSameUpdate() async throws {
        let store = await scanned()
        #expect(store.highlightedLeftoverID == nil)
        store.group = .leftovers
        // No frame with the "choose a group" note: the highlight lands with the group change.
        #expect(store.highlightedLeftoverID == store.visibleLeftovers.first?.id && store.highlightedLeftover != nil)
        store.group = .installers
        #expect(store.highlightedLeftoverID == nil)
        store.group = .leftovers
        let first = try #require(store.visibleLeftovers.first)
        #expect(store.highlightedLeftoverID == first.id)

        // After a run the list comes back with a group highlighted (the moved one may be gone).
        store.clearSelection()
        store.toggle(leftover: first)
        store.execute(await store.planLeftovers())
        await store.awaitTask()
        store.backToBrowsing()
        #expect(store.leftovers.isEmpty || store.highlightedLeftover != nil)
    }

    @Test func scanStagesFinishInOrderAndNeverCheckWorkAhead() async throws {
        func progress(listed: Bool = true, catalog: Bool = false, after: Int = 0, sized: Bool = true,
                      complete: Bool = false, measured: Int = 0, total: Int = 12) -> AppsScanProgress {
            AppsScanProgress(listed: listed, catalogFinished: catalog, stepsAfterCatalog: after, leftoversSized: sized,
                             complete: complete, measured: measured, total: total)
        }
        #expect(AppsScanStage.all.map(\.title) == ["앱 목록", "크기 재기", "안 쓰는 앱", "잔여 파일", "설치 파일"])

        // Nothing yet: the list is reading, everything else waits.
        let start = progress(listed: false, total: 0)
        #expect(AppsScanStage.active(start) == .listing && AppsScanStage.doneCount(start) == 0)

        // Listed, nothing measured yet (the live scanner's whole 크기 재기 stage: it hands the store sizes only with the
        // completed catalog): the row shows the app count, not a frozen 0/N; the arc has no fill (no fake sliver), the
        // ring is told which arc runs and that it has no fraction, so the comet loops that whole arc.
        let listed = progress()
        #expect(AppsScanStage.active(listed) == .sizing && AppsScanStage.doneCount(listed) == 1)
        #expect(AppsScanStage.segments(listed) == [1, 0, 0, 0, 0])
        #expect(AppsScanStage.activeIndex(listed) == 1 && AppsScanStage.indeterminateStages(listed) == [0, 1, 2, 3, 4])
        #expect(AppsScanStage.sizingValue(done: false, listed, totalBytes: 0) == "앱 12개")
        // Only once measured apps really reach the store does it read measured/listed and fill the arc.
        let measuring = progress(measured: 3)
        #expect(AppsScanStage.segments(measuring) == [1, 0.25, 0, 0, 0])
        #expect(!AppsScanStage.indeterminateStages(measuring).contains(1))
        #expect(AppsScanStage.sizingValue(done: false, measuring, totalBytes: 0) == "3/12")
        #expect(AppsScanStage.sizingValue(done: true, progress(catalog: true, measured: 12), totalBytes: 0) != "크기 모름")

        // A later stage's data never shows done before an earlier stage is done.
        let ahead = progress(listed: false, catalog: true, after: 2)
        #expect(AppsScanStage.doneCount(ahead) == 0 && AppsScanStage.active(ahead) == .listing)

        // The live scanner yields the leftover groups before their sizes: still active until sized.
        let unsized = progress(catalog: true, after: 2, sized: false)
        #expect(AppsScanStage.active(unsized) == .leftovers && AppsScanStage.doneCount(unsized) == 3)
        let sized = progress(catalog: true, after: 2)
        #expect(AppsScanStage.active(sized) == .installers && AppsScanStage.doneCount(sized) == 4)
        #expect(AppsScanStage.headline(sized) == "설치 파일을 찾는 중")

        // The fake world's scan ends with every stage done, in order.
        let store = await scanned()
        let final = AppsScanProgress(store)
        #expect(final.complete && AppsScanStage.active(final) == nil && AppsScanStage.activeIndex(final) == nil)
        #expect(AppsScanStage.segments(final).allSatisfy { $0 == 1 })
        #expect(store.overviewStepsAfterCatalog >= 2)
        #expect(final.measured == final.total && final.total > 0)
    }

    @Test func aRescanChecksNothingUntilItsOwnFirstOverviewLands() async throws {
        let store = await scanned()
        #expect(AppsScanStage.doneCount(store) == AppsScanStage.all.count)
        store.scan()
        // scan()'s task has not run yet: the store still holds the previous scan's apps and its complete overview
        // (cancelScan() goes back to browsing with them), but none of it is this scan's work.
        #expect(store.phase == .scanning && store.overviewsThisScan == 0)
        #expect(store.overview?.isComplete == true && !store.apps.isEmpty && store.appsThisScan.isEmpty)
        let fresh = AppsScanProgress(store)
        #expect(AppsScanStage.doneCount(fresh) == 0 && AppsScanStage.active(fresh) == .listing)
        #expect(AppsScanStage.segments(fresh) == [0, 0, 0, 0, 0] && AppsScanStage.activeIndex(fresh) == 0)
        #expect(AppsScanStage.headline(fresh) == "앱 목록을 읽는 중")
        #expect(fresh.measured == 0 && fresh.total == 0)
        #expect(AppsScanStage.listing.state(store, fresh) == .active("앱 0개"))
        #expect(AppsScanStage.sizing.state(store, fresh) == .waiting)

        // The rescan then fills the stages in order from its own overviews.
        await store.awaitTask()
        let final = AppsScanProgress(store)
        #expect(store.phase == .browsing && store.overviewsThisScan > 0)
        // The ring counts what browse's 전체 counts (the system app only under 출처별 › 시스템).
        #expect(AppsScanStage.doneCount(final) == AppsScanStage.all.count && final.total == store.count(for: .all))

        // The bar counts this scan's apps too: 0 and no stage done until the first overview.
        let model = AppModel(services: .fake(timing: .instant), mode: .fake)
        model.applications.scan()
        await model.applications.awaitTask()
        model.applications.scan()
        let bar = try #require(ShellBarState.apps(model))
        #expect(bar.lead == "앱 0개" && bar.tail == "\(AppsScanStage.all.count)단계 중 0단계 끝남")
        model.applications.cancelScan()
        #expect(model.applications.phase == .browsing && !model.applications.apps.isEmpty)
    }

    @Test func searchingInLeftoversKeepsTheDetailOnAListedGroup() async throws {
        let store = await scanned()
        store.group = .leftovers
        let first = try #require(store.visibleLeftovers.first)
        let other = try #require(store.visibleLeftovers.first { !$0.displayName.localizedStandardContains(first.displayName)
                                                                  && !first.displayName.localizedStandardContains($0.displayName) })
        #expect(store.highlightedLeftoverID == first.id)
        // A search that filters out the highlighted group moves the detail to the first group it keeps.
        store.searchText = other.displayName
        #expect(!store.visibleLeftovers.contains { $0.id == first.id })
        #expect(store.highlightedLeftoverID == store.visibleLeftovers.first?.id && store.highlightedLeftover != nil)
        // Nothing matches: no detail of a group the list does not show.
        store.searchText = "zz-no-such-leftover-zz"
        #expect(store.visibleLeftovers.isEmpty && store.highlightedLeftoverID == nil)
        store.searchText = ""
        #expect(store.highlightedLeftoverID == store.visibleLeftovers.first?.id)
    }

    @Test func listKeysMoveTheHighlightToggleTheRowAndOpenTheSheet() async throws {
        let store = await scanned()
        let rows = store.visibleAppRows
        #expect(rows.count > 2 && store.highlightedAppID == nil)
        // ↓ with nothing highlighted starts at the top; ↑ stops there; the ends clamp.
        #expect(store.moveHighlight(by: 1) == rows[0].id && store.highlightedAppID == rows[0].id)
        #expect(store.moveHighlight(by: 1) == rows[1].id)
        #expect(store.moveHighlight(by: -5) == rows[0].id)
        #expect(store.moveHighlight(by: -1) == rows[0].id)
        store.clearHighlight()
        #expect(store.moveHighlight(by: -1) == rows.last?.id)

        // Space toggles the highlighted app; a system app falls through.
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.highlight(slack)
        #expect(store.toggleHighlighted() && store.isChecked(slack))
        #expect(store.toggleHighlighted() && !store.isChecked(slack))
        store.group = .store(.system)
        _ = store.moveHighlight(by: 1)
        #expect(store.highlightedApp?.removability == .system && !store.toggleHighlighted())

        // Delete with nothing checked: the highlighted app's uninstall, into the sheet (nothing runs).
        store.group = .all
        store.highlight(slack)
        store.requestDeleteFromKeyboard()
        for _ in 0..<200 where store.pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        let pending = try #require(store.pending)
        guard case .uninstall(let plan, let forceQuit) = pending.kind else { Issue.record("not an uninstall plan"); return }
        #expect(!forceQuit && plan.mode == .uninstall && plan.selections.count == 1 && store.phase == .browsing)
        store.pending = nil

        // 잔여 파일 moves through the visible groups; 설치 파일 has no row highlight.
        store.group = .leftovers
        let groups = store.visibleLeftovers
        #expect(store.highlightedLeftoverID == groups.first?.id)
        if groups.count > 1 { #expect(store.moveHighlight(by: 1) == groups[1].id && store.highlightedLeftoverID == groups[1].id) }
        store.group = .installers
        #expect(store.moveHighlight(by: 1) == nil && !store.toggleHighlighted())
    }

    @Test func theDoneScreenSaysWhatWasDeletedForGood() async throws {
        // As the engines are wired, everything goes to the Trash: the Trash wording.
        let store = await scanned()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.toggle(slack)
        store.execute(await store.planUninstall())
        await store.awaitTask()
        #expect(store.doneRemovedCount == 0 && store.doneItemCount > 0)
        #expect(AppsDoneCopy.verb(moved: store.doneItemCount, removed: 0, nothing: false) == "휴지통으로 옮겼어요")
        #expect(AppsDoneCopy.barTail(moved: store.doneItemCount, removed: 0) == "모두 휴지통에 있어요")
        #expect(store.outcomes.allSatisfy { AppsDoneCopy.rowValue($0) == "휴지통으로 옮김" })

        // A plan with one item deleted for good: no line on the done screen calls it "in the Trash".
        let other = await scanned()
        let target = try #require(other.visibleAppRows.first { other.canSelect($0) && $0.bundleID != slack.bundleID
                                                              && $0.removability != .needsAdmin })
        other.toggle(target)
        var plan = await other.planUninstall()
        let index = try #require(plan.userDisposal.items.firstIndex { $0.id != target.id })
        plan.userDisposal.items[index].method = .removePermanently
        other.execute(plan)
        await other.awaitTask()
        let moved = other.doneItemCount
        #expect(other.doneRemovedCount == 1 && moved > 1)
        #expect(other.doneRemovedBytes == plan.userDisposal.items[index].candidate.allocatedBytes)
        #expect(other.doneTrashedBytes == other.doneBytes - other.doneRemovedBytes)
        #expect(AppsDoneCopy.verb(moved: moved, removed: 1, nothing: false) == "정리했어요")
        #expect(AppsDoneCopy.barTail(moved: moved, removed: 1) == "1개는 되돌릴 수 없어요")
        #expect(AppsDoneCopy.barLead(other.doneBytes, moved: moved, removed: 1).hasSuffix("정리함"))
        let fact = AppsDoneCopy.undoFact(moved: moved, removed: 1, trashedBytes: other.doneTrashedBytes)
        #expect(!fact.hasPrefix("휴지통을 비우면") && fact.contains("되돌릴 수 없어요"))
        // Deleting part of the plan for good frees space at once: the hero says how much, before → after.
        let freeBefore = try #require(other.doneFreeBefore)
        let freeAfter = try #require(other.doneFreeAfter)
        #expect(freeAfter > freeBefore)
        let freed = AppsDoneView.facts(other).first { $0.hasPrefix("여유 공간 ") }
        #expect(freed == "여유 공간 \(AppsCopy.bytes(freeBefore)) → \(AppsCopy.bytes(freeAfter))")
        let footer = AppsDoneCopy.resultFooter(moved: moved, removed: 1)
        #expect(!footer.hasPrefix("옮긴 항목은 휴지통에 있어요") && footer.contains("되돌릴 수 없어요"))
        let row = try #require(other.outcomes.first { $0.id == target.id })
        #expect(row.removedCount == 1 && AppsDoneCopy.rowValue(row) == "휴지통으로 옮김, 1개는 영구 삭제함")
        // Everything deleted for good.
        #expect(AppsDoneCopy.verb(moved: 2, removed: 2, nothing: false) == "영구 삭제했어요")
        #expect(AppsDoneCopy.barTail(moved: 2, removed: 2) == "되돌릴 수 없어요")
        #expect(AppsDoneCopy.removingNote(permanent: 0) == "옮긴 항목은 휴지통을 비우기 전까지 되돌릴 수 있어요.")
        #expect(AppsDoneCopy.removingNote(permanent: 1).contains("되돌릴 수 없어요"))
    }

    @Test func theSheetSaysWhenPartOfThePlanIsDeletedForGood() async throws {
        let store = await scanned()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.toggle(slack)
        var plan = await store.planUninstall()
        #expect(AppsConfirmSheet.message(plan, forceQuit: false, empty: false).contains("영구 삭제하지 않아요"))
        #expect(AppsConfirmSheet.confirmTitle(plan, forceQuit: false, empty: false) == "휴지통으로 옮기기")

        // An item already in the Trash is removed for good: the sheet must not promise otherwise.
        plan.userDisposal.items[0].method = .removePermanently
        let message = AppsConfirmSheet.message(plan, forceQuit: false, empty: false)
        #expect(!message.contains("영구 삭제하지 않아요") && message.contains("바로 지워져 되돌릴 수 없어요"))
        #expect(AppsConfirmSheet.confirmTitle(plan, forceQuit: false, empty: false) == "옮기고 1개 영구 삭제")
        // A force quit and a permanent part both show on the button.
        #expect(AppsConfirmSheet.confirmTitle(plan, forceQuit: true, empty: false) == "강제 종료 · 옮기고 1개 영구 삭제")
        #expect(AppsConfirmSheet.confirmTitle(plan, forceQuit: false, empty: true) == "닫기")
        plan.userDisposal.items[0].method = .moveToTrash
        #expect(AppsConfirmSheet.confirmTitle(plan, forceQuit: true, empty: false) == "강제 종료하고 옮기기")

        // Reset and leftovers follow the same rule (the sentence appears only when part of the plan is permanent).
        plan.mode = .reset
        #expect(!AppsConfirmSheet.message(plan, forceQuit: false, empty: false).contains("되돌릴 수 없어요"))
        plan.userDisposal.items[0].method = .removePermanently
        #expect(AppsConfirmSheet.message(plan, forceQuit: false, empty: false).contains("바로 지워져 되돌릴 수 없어요"))

        // The installers sheet too: no unconditional "영구 삭제하지 않아요".
        store.group = .installers
        let dmg = try #require(store.installers.first { $0.candidate != nil && $0.refusal == nil })
        store.toggle(dmg)
        var installers = await store.planInstallers()
        #expect(AppsConfirmSheet.installerMessage(installers, empty: false).contains("영구 삭제하지 않아요"))
        #expect(AppsConfirmSheet.installerConfirmTitle(installers, empty: false) == "휴지통으로 옮기기")
        installers.items[0].method = .removePermanently
        let installerMessage = AppsConfirmSheet.installerMessage(installers, empty: false)
        #expect(!installerMessage.contains("영구 삭제하지 않아요") && installerMessage.contains("바로 지워져 되돌릴 수 없어요"))
        #expect(AppsConfirmSheet.installerConfirmTitle(installers, empty: false) == "옮기고 1개 영구 삭제")
        #expect(AppsConfirmSheet.installerConfirmTitle(installers, empty: true) == "닫기")
    }

    // MARK: - Frost v2 phase 2

    @Test func theBarCarriesItsShortcutsAndKeepsAPrimaryAtZero() async throws {
        let model = AppModel(services: .fake(timing: .instant), mode: .fake)
        let store = model.applications
        #expect(ShellBarState.apps(model) == nil)                                    // idle: the hero instead
        store.scan()
        let scanning = try #require(ShellBarState.apps(model))
        #expect(scanning.secondary?.title == "중지" && scanning.secondary?.shortcut?.key == KeyboardShortcut.cancelAction.key)
        await store.awaitTask()

        // Nothing checked: both pills stay, disabled (the bar keeps its shape): the primary with the ⌘⌫ shortcut and
        // its amount at zero ("0 B", as 잡동사니 shows it), 선택 해제 beside it.
        let empty = try #require(ShellBarState.apps(model))
        let idlePrimary = try #require(empty.primary)
        #expect(idlePrimary.title == "삭제" && !idlePrimary.isEnabled && !idlePrimary.isBusy)
        #expect(idlePrimary.amount == AppsCopy.bytes(0) && idlePrimary.amount == "0 B")
        #expect(idlePrimary.shortcut?.key == .delete && idlePrimary.shortcut?.modifiers == .command)
        #expect(empty.secondary?.title == "선택 해제" && empty.secondary?.isEnabled == false && empty.tail == "직접 골라 주세요")
        // While the search field is editing, ⌘⌫ is the field's (delete to the start of the line), not the bar's.
        store.isEditingSearch = true
        #expect(ShellBarState.apps(model)?.primary?.shortcut == nil)
        store.isEditingSearch = false
        #expect(ShellBarState.apps(model)?.primary?.shortcut?.key == .delete)

        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.toggle(slack)
        let picked = try #require(ShellBarState.apps(model))
        #expect(picked.primary?.isEnabled == true && picked.primary?.amount == AppsCopy.bytes(store.barBytes))
        #expect(picked.secondary?.title == "선택 해제" && picked.secondary?.isEnabled == true)

        // Leftovers and installers: the Trash primary with the same shortcut.
        store.group = .installers
        let installers = try #require(ShellBarState.apps(model))
        #expect(installers.primary?.title == "휴지통으로 옮기기" && installers.primary?.isEnabled == false)
        #expect(installers.primary?.amount == "0 B" && installers.tail == "직접 골라 주세요")
        #expect(installers.primary?.shortcut?.modifiers == .command)

        // Removing: the counter leads ("항목 N개 중 M개 옮김"), the stage follows.
        store.group = .all
        store.execute(await store.planUninstall())
        let removing = try #require(ShellBarState.apps(model))
        #expect(removing.lead.hasPrefix("항목 ") && removing.lead.hasSuffix("개 옮김") && removing.secondary == nil)
        await store.awaitTask()

        // Done: Return closes it, at once (no disk read in between that a 목록으로 could race).
        let done = try #require(ShellBarState.apps(model))
        #expect(done.primary?.title == "완료" && done.primary?.shortcut?.key == KeyboardShortcut.defaultAction.key)
        #expect(done.secondary?.title == "목록으로" && done.secondary?.shortcut == nil)
        done.primary?.action()
        #expect(store.phase == .idle)
    }

    @Test func aDryRunWaitsForFilesStillBeingFound() async throws {
        let store = await scanned()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.highlight(slack)
        // The highlight's load is out and has listed nothing yet: the panel's 삭제 waits for it, never plans without
        // Slack (the sheet would say there is nothing to move).
        #expect(store.loadingResources.contains(slack.id) && store.resourceList(for: slack.id).isEmpty)
        let plan = await store.plan(for: slack, mode: .uninstall)
        let planned = try #require(plan.selections.first).resources
        #expect(plan.selections.count == 1 && !planned.isEmpty)
        #expect(planned.allSatisfy { $0.isPreselected(mode: .uninstall) })
        // It waits for the sizes too: the classifier sizes only the bundle, so a plan made from the bare list would
        // carry each folder's own entry size into the sheet and the done hero. Every planned file has its walked
        // size, and the plan's total is theirs (the bar, the sheet and the done hero say one number).
        #expect(planned.allSatisfy { $0.bytes != nil } && !store.loadingResources.contains(slack.id))
        let plannedIDs = Set(plan.userDisposal.items.map(\.id)).union(plan.privileged.map(\.candidate.id))
        #expect(plan.estimatedBytes == planned.filter { plannedIDs.contains($0.id) }.reduce(0) { $0 + ($1.bytes ?? 0) })
        #expect(plan.estimatedBytes == store.checkedResourceSummary(for: slack.id).bytes)

        // The bar's path the same way: a checkbox starts the load, 삭제 straight after it waits for the list.
        let chrome = try app(store, "com.google.chrome")
        store.toggle(chrome)
        #expect(store.loadingResources.contains(chrome.id) && store.resourceList(for: chrome.id).isEmpty)
        let checked = await store.planUninstall()
        #expect(checked.selections.map { ApplicationsStore.subjectID($0.subject) } == [chrome.id])
        #expect(checked.selections.first?.resources.isEmpty == false)
    }

    @Test func resourceLoadsStopWhenNobodyLooksAndNeverCrossAScan() async throws {
        let store = await scanned()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        let chrome = try app(store, "com.google.chrome")
        let kakao = try app(store, "com.kakao.kakaotalkmac")

        // Moving the highlight stops the load of an app nobody looks at (holding ↓ piles up no sizing walks); a
        // checked app keeps loading.
        store.highlight(slack)
        store.toggle(kakao)
        store.highlight(chrome)
        #expect(!store.loadingResources.contains(slack.id) && store.resourceList(for: slack.id).isEmpty)
        #expect(store.loadingResources.contains(chrome.id) && store.loadingResources.contains(kakao.id))
        store.highlight(kakao)
        #expect(!store.loadingResources.contains(chrome.id) && store.loadingResources.contains(kakao.id))

        // A stopped app loads again when it is highlighted again; a finished list stays after the highlight moves.
        store.highlight(slack)
        #expect(store.loadingResources.contains(slack.id))
        await store.loadResources(for: slack)
        #expect(!store.loadingResources.contains(slack.id) && !store.resourceList(for: slack.id).isEmpty)
        store.highlight(chrome)
        #expect(!store.resourceList(for: slack.id).isEmpty)

        // A load still out when a new scan starts never writes into it, and never blocks the new scan's own load.
        #expect(store.loadingResources.contains(chrome.id))
        store.scan()
        #expect(store.loadingResources.isEmpty)
        await store.awaitTask()
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.resourceList(for: chrome.id).isEmpty && store.loadingResources.isEmpty)
        let fresh = try app(store, "com.google.chrome")
        await store.loadResources(for: fresh)
        #expect(!store.resourceList(for: fresh.id).isEmpty)

        // A run drops the list of an app it completed and no sizing pass writes the old one back; the list loads
        // again when the screen returns to it (a reset keeps the app highlighted).
        store.highlight(fresh)
        store.execute(await store.plan(for: fresh, mode: .reset))
        await store.awaitTask()
        try await Task.sleep(for: .milliseconds(50))
        #expect(store.resourceList(for: fresh.id).isEmpty && !store.loadingResources.contains(fresh.id))
        store.backToBrowsing()
        #expect(store.loadingResources.contains(fresh.id))
        await store.loadResources(for: fresh)
        #expect(!store.resourceList(for: fresh.id).isEmpty)
    }

    @Test func aSelectionChangedDuringTheDryRunIsPlannedAgain() async throws {
        var services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        let planner = SlowPlanner(services.uninstaller)
        services.uninstaller = planner
        let store = ApplicationsStore(services: services, defaults: TestDefaults.suite("apps.replan"))
        store.scan()
        await store.awaitTask()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        let chrome = try app(store, "com.google.chrome")
        store.toggle(slack)
        store.toggle(chrome)
        store.requestUninstall()
        // The planner holds the dry run; the checkboxes stay live meanwhile.
        for _ in 0..<400 where planner.calls == 0 { try await Task.sleep(for: .milliseconds(5)) }
        store.toggle(chrome)
        for _ in 0..<400 where store.pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        let pending = try #require(store.pending)
        guard case .uninstall(let plan, false) = pending.kind else { Issue.record("not an uninstall plan"); return }
        #expect(plan.selections.map { ApplicationsStore.subjectID($0.subject) } == [slack.id])   // made again
        #expect(planner.calls == 2 && !store.isPlanning)

        // A selection emptied meanwhile: no sheet at all.
        store.pending = nil
        let before = planner.calls
        store.requestUninstall()
        for _ in 0..<400 where planner.calls == before { try await Task.sleep(for: .milliseconds(5)) }
        store.toggle(slack)
        for _ in 0..<400 where store.isPlanning { try await Task.sleep(for: .milliseconds(10)) }
        #expect(store.pending == nil && !store.isPlanning && planner.calls == before + 1)
    }

    @Test func stoppingARescanBrowsesTheLastFinishedScan() async throws {
        var services = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        services.apps = StallingRescanner(services.apps)
        let model = AppModel(services: services, mode: .fake, defaults: TestDefaults.suite("apps.rescan.stop"))
        let store = model.applications
        store.scan()
        await store.awaitTask()
        let leftovers = store.leftovers.count
        let installers = store.installers.count
        let apps = store.apps.count
        #expect(leftovers > 0 && installers > 0 && store.overview?.isComplete == true)

        // The rescan's first overview lands (apps listed, no leftovers or installers yet), then it is stopped.
        store.scan()
        for _ in 0..<400 where store.overviewsThisScan == 0 { try await Task.sleep(for: .milliseconds(5)) }
        #expect(store.phase == .scanning && store.leftovers.isEmpty && store.overview?.isComplete == false)
        store.cancelScan()
        #expect(store.phase == .browsing && store.failure == nil)
        #expect(store.leftovers.count == leftovers && store.installers.count == installers && store.apps.count == apps)
        #expect(store.overview?.isComplete == true && model.badge(for: .applications) != nil)
    }

    @Test func oneDryRunAtATimeAndNoneForAScreenThatWentAway() async throws {
        let store = await scanned()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.toggle(slack)
        store.requestUninstall()
        #expect(store.isPlanning && !store.showsPlanning)    // the notice waits, so a quick dry run never flickers
        store.requestUninstall()                              // ignored while the first runs
        for _ in 0..<200 where store.pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        let pending = try #require(store.pending)
        guard case .uninstall(let plan, false) = pending.kind else { Issue.record("not an uninstall plan"); return }
        #expect(plan.selections.count == 1 && !store.isPlanning && !store.showsPlanning)
        store.requestLeftovers()                              // a sheet is up: nothing else is planned
        #expect(!store.isPlanning)
        store.pending = nil

        // Leaving the screen (or a new scan) drops the dry run: no sheet greets the user later.
        store.requestUninstall()
        store.abandonPlanning()
        #expect(!store.isPlanning)
        try await Task.sleep(for: .milliseconds(400))
        #expect(store.pending == nil && !store.showsPlanning)

        // 설치 파일 answers Delete like the lists: the checked files, into the sheet.
        store.group = .installers
        let dmg = try #require(store.installers.first { $0.candidate != nil && $0.refusal == nil })
        store.toggle(dmg)
        store.requestDeleteFromKeyboard()
        for _ in 0..<200 where store.pending == nil { try await Task.sleep(for: .milliseconds(10)) }
        guard case .installers(let installers)? = store.pending?.kind else { Issue.record("not an installer plan"); return }
        #expect(installers.items.map(\.id) == [dmg.id] && store.phase == .browsing)
    }

    @Test func aRescanShowsOnlyItsOwnFindings() async throws {
        // The badge reads `reclaimableBytes` behind `overview?.isComplete`, which still holds the previous scan's
        // overview until the new stream's first one: while a scan runs it reads 0, so no stale badge.
        let model = AppModel(services: .fake(timing: .instant), mode: .fake)
        let store = model.applications
        store.scan()
        await store.awaitTask()
        #expect(store.reclaimableBytes > 0 && model.badge(for: .applications) != nil)
        store.scan()
        #expect(store.overview?.isComplete == true && store.reclaimableBytes == 0 && model.badge(for: .applications) == nil)
        await store.awaitTask()
        #expect(store.reclaimableBytes == store.leftoversBytes + store.installersBytes && model.badge(for: .applications) != nil)

        // A rescan whose catalog fails before its first listing browses no apps, not the previous scan's.
        let world = FakeWorld(sample: .standard)
        var services = Services.fake(timing: .instant, world: world)
        services.apps = FirstPassOnlyScanner(services.apps)
        let other = ApplicationsStore(services: services, defaults: TestDefaults.suite("apps.rescan"))
        other.scan()
        await other.awaitTask()
        #expect(!other.apps.isEmpty)
        other.scan()
        await other.awaitTask()
        #expect(other.phase == .browsing && other.failure != nil && other.apps.isEmpty && other.visibleAppRows.isEmpty)
        #expect(AppsScanStage.sizing.state(other, AppsScanProgress(other)) == .done("앱 없음"))

        // A rescan whose stream ends without a single overview keeps nothing of the previous scan: no leftovers, no
        // installers, no complete overview behind the badge.
        var silentServices = Services.fake(timing: .instant, world: FakeWorld(sample: .standard))
        silentServices.apps = FirstPassOnlyScanner(silentServices.apps, later: .nothing)
        let silent = ApplicationsStore(services: silentServices, defaults: TestDefaults.suite("apps.rescan.silent"))
        silent.scan()
        await silent.awaitTask()
        #expect(!silent.leftovers.isEmpty && !silent.installers.isEmpty && silent.overview?.isComplete == true)
        silent.scan()
        await silent.awaitTask()
        #expect(silent.phase == .browsing && silent.overview == nil && silent.apps.isEmpty)
        #expect(silent.leftovers.isEmpty && silent.installers.isEmpty && silent.reclaimableBytes == 0)
    }

    @Test func revealTokensAreOnePerResultSetAndOnePerRun() async throws {
        let store = await scanned()
        let first = AppsRevealTokens.results(store)
        #expect(AppsRevealTokens.part(store, "kind.apps").hasPrefix(first))
        store.scan()
        await store.awaitTask()
        #expect(AppsRevealTokens.results(store) != first)                            // a new scan plays again

        // The entrance slot while the result set enters, the later slot once it played. GlintRevealLedger is shared by
        // every test; the result-set token carries this scan's own UUID, so no other test (in parallel or not) can hold
        // it, and the ledger needs no reset.
        let resultSetID = try #require(store.resultSetID)
        #expect(AppsRevealTokens.results(store).hasSuffix(resultSetID.uuidString))
        #expect(AppsRevealTokens.slot(2, later: 1, of: store) == 2)
        GlintRevealLedger.claim(AppsRevealTokens.results(store), now: Date().addingTimeInterval(-1))
        #expect(AppsRevealTokens.slot(2, later: 1, of: store) == 1)

        // The done screen: one token per run, a retry is a run of its own.
        let retrying = await scanned(FakeWorld(failures: .appWillNotQuit))
        let slack = try app(retrying, "com.tinyspeck.slackmacgap")
        retrying.toggle(slack)
        let plan = await retrying.planUninstall()
        retrying.execute(plan)
        await retrying.awaitTask()
        #expect(retrying.lastRunID == plan.runID)
        let firstRun = AppsRevealTokens.done(retrying)
        let retry = try #require(await retrying.retryPlan(for: slack.id))
        retrying.execute(retry, forceQuitFirst: true)
        await retrying.awaitTask()
        #expect(retrying.lastRunID == retry.runID && AppsRevealTokens.done(retrying) != firstRun)
    }

    @Test func theRunRingFillsOnlyWhatIsMeasured() {
        let stages: [UninstallStage] = [.revalidating, .quitting, .trashing, .rescanning]
        // A stage that reports nothing: no fill, the comet loops its arc (indeterminate), never a fake sliver.
        #expect(AppsRunStages.segments(stages, current: 1, progress: nil) == [1, 0, 0, 0])
        #expect(AppsRunStages.indeterminateStages(stages, progress: nil) == [0, 1, 2, 3])
        // The Trash stage fills with the engine's progress once it reports some.
        let progress = DisposalProgress(completed: 3, total: 12, freedBytes: 0, trashedBytes: 0)
        #expect(AppsRunStages.segments(stages, current: 2, progress: progress) == [1, 1, 0.25, 0])
        #expect(AppsRunStages.indeterminateStages(stages, progress: progress) == [0, 1, 3])
        #expect(AppsRunStages.state(0, current: 2, value: "앱 1개") == .done("앱 1개"))
        #expect(AppsRunStages.state(2, current: 2, value: "3/12") == .active("3/12"))
        #expect(AppsRunStages.state(3, current: 2, value: "앱 1개") == .waiting)
    }

    @Test func lockedRowsSayWhyAndPermanentPlansAskInRed() async throws {
        let store = await scanned()
        // A system app's files are locked, with the app's reason as the checkbox tooltip.
        let calculator = try app(store, "com.apple.calculator")
        await store.loadResources(for: calculator)
        let bundle = try #require(store.resourceList(for: calculator.id).first)
        let row = AppResourceRow.make(bundle, checked: false, locked: true, date: nil,
                                      appLock: AppsCopy.appLockReason(calculator.removability))
        #expect(row.locked && row.lockedReason == AppsCopy.appLockReason(.system) && row.lockedReason != nil)
        #expect(AppsCopy.appLockReason(.removable) == nil)
        let open = AppResourceRow.make(bundle, checked: true, locked: false, date: nil)
        #expect(open.lockedReason == nil)

        // The sheet's confirm turns destructive only when part of the plan is deleted for good.
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        store.toggle(slack)
        var plan = await store.planUninstall()
        #expect(!AppsConfirmSheet.isDestructive(plan.userDisposal.items, empty: false))
        plan.userDisposal.items[0].method = .removePermanently
        #expect(AppsConfirmSheet.isDestructive(plan.userDisposal.items, empty: false))
        #expect(!AppsConfirmSheet.isDestructive(plan.userDisposal.items, empty: true))   // "닫기" never is
    }

    @Test func theScanCountsTheAppsBrowseCounts() async throws {
        // 12 apps in the fake world, one of them the system app: the ring, the 앱 목록 row and the bar say 11, as the
        // browse header and 전체 do next (§12.2).
        let model = AppModel(services: .fake(timing: .instant), mode: .fake)
        let store = model.applications
        store.scan()
        await store.awaitTask()
        #expect(store.apps.count == 12 && store.count(for: .all) == 11)
        #expect(store.countedAppsThisScan.count == 11 && AppsScanProgress(store).total == 11)
        #expect(AppsScanStage.listing.value(store, AppsScanProgress(store)) == "앱 11개")
    }

    @Test func theRemovingBarCountsEveryItemTheSheetPromised() async throws {
        let store = await scanned()
        let kakao = try app(store, "com.kakao.kakaotalkmac")
        let plan = await store.plan(for: kakao, mode: .uninstall)
        let trash = plan.userDisposal.items.count
        #expect(plan.privileged.count == 1 && trash > 0)
        func counts(_ stage: UninstallStage?, done: Int, skipped: [SkippedApp] = []) -> (Int, Int) {
            let progress = DisposalProgress(completed: done, total: trash, freedBytes: 0, trashedBytes: 0)
            let c = ApplicationsStore.removingItemCounts(plan: plan, installerPlan: nil, progress: progress, stage: stage,
                                                         skipped: skipped)
            return (c.completed, c.total)
        }
        // The total is the sheet's (administrator items included); they count as moved once their stage is behind.
        #expect(counts(.privileged, done: 0) == (0, trash + 1))
        #expect(counts(.trashing, done: 1) == (2, trash + 1))
        #expect(counts(.rescanning, done: trash) == (trash + 1, trash + 1))
        // An app the run skipped moved none of its administrator items.
        #expect(counts(.trashing, done: 0, skipped: [SkippedApp(appID: kakao.id, reason: "x")]) == (0, trash + 1))
        // A finished run's bar reaches the sheet's number.
        store.execute(plan)
        await store.awaitTask()
        #expect(store.removingItemCounts.total == trash + 1)
    }

    @Test func narrowWindowsFoldTheGroupColumnAndKeepTheDetailUsable() {
        // The default window: three columns, the list at 270.
        #expect(AppsColumnLayout(width: 924) == AppsColumnLayout(showsGroupColumn: true, listWidth: 270))
        #expect(AppsColumnLayout(width: 0).showsGroupColumn)   // before the first measurement
        // The 900 pt minimum window (a ~606 pt row): the groups move into the list's header menu, the list takes its
        // narrowest and the detail keeps the related-files table's own minimum.
        let narrow = AppsColumnLayout(width: 606.5)
        #expect(!narrow.showsGroupColumn && narrow.listWidth == AppsColumnLayout.narrowestList)
        #expect(606.5 - narrow.listWidth - AppsBrowseView.columnGap >= AppsColumnLayout.detailMinimum)
        // Between that and three columns, the list takes back what the detail does not need, up to its 270 pt.
        #expect(AppsColumnLayout(width: 640).listWidth == 640 - AppsBrowseView.columnGap - AppsColumnLayout.detailMinimum)
        #expect(AppsColumnLayout(width: 560).listWidth == AppsColumnLayout.narrowestList)
        #expect(AppsColumnLayout(width: 724) == AppsColumnLayout(showsGroupColumn: false, listWidth: 270))
        // Idle: the side panel stays beside the hero only while the hero keeps its width; the hint drops under the
        // capsule before the capsule could shrink.
        #expect(AppsIdleView.sideBySide(980) && !AppsIdleView.sideBySide(680) && AppsIdleView.sideBySide(0))
        #expect(AppsIdleView.heroWidth(980) == AppsIdleView.heroMaxWidth)
        #expect(AppsIdleView.heroWidth(680) == 680 - 2 * GlintTheme.Space.contentInset)
        // The done panel is never probed below a width its rows need.
        #expect(AppsResultPanel.minWidth + GlintTheme.Space.gridGap + AppsDoneView.notesWidth(600) <= 616)
    }

    @Test func tableRowsKeepTheNameBeforeTheirBadges() async throws {
        let store = await scanned()
        let slack = try app(store, "com.tinyspeck.slackmacgap")
        await store.loadResources(for: slack)
        let resource = try #require(store.resourceList(for: slack.id).first { $0.kind != .bundle })
        let all = AppResourceRow.make(resource, checked: true, locked: false, date: nil)
        #expect(all.badges.count >= 2)                                    // not measured yet: every badge
        #expect(AppResourceRow.make(resource, checked: true, locked: false, date: nil, panelWidth: 900).badges == all.badges)

        let kind = GlintBadgeSpec(text: "캐시"), confidence = GlintBadgeSpec(text: "낮음", symbol: "link")
        let admin = GlintBadgeSpec(text: "관리자 필요", symbol: "lock.shield")
        let long = "com.microsoft.autoupdate.helper"
        func fit(_ name: String, _ width: CGFloat, locked: Bool = false, status: Bool = true) -> [GlintBadgeSpec] {
            AppsBadgeFit.fit(status ? [kind, confidence, admin] : [kind, confidence], name: name,
                             status: status ? AppsBadgeFit.Status(index: 2) : nil, order: [0, 1], panelWidth: width,
                             locked: locked)
        }
        func nameLeft(_ shown: [GlintBadgeSpec], _ width: CGFloat) -> CGFloat {
            width - AppsBadgeFit.otherColumns - shown.reduce(0) { $0 + AppsBadgeFit.width($1) + AppsBadgeFit.gap }
        }
        // The default window's 447 pt panel: a short name keeps every badge that fits beside it, as before any fitting.
        #expect(fit("us.zoom.xos", 447, status: false) == [kind, confidence])
        // A long name keeps the status in its words (never dropped for a kind or a confidence) and its own room.
        let atDefault = fit(long, 447)
        #expect(atDefault.contains(admin) && nameLeft(atDefault, 447) >= AppsBadgeFit.statusNameRoom)
        // Narrower, the status keeps its symbol and the name keeps the rest; a locked row's status gives way to the
        // row's lock glyph and its checkbox's tooltip.
        let narrow = fit(long, 340)
        #expect(narrow == [GlintBadgeSpec(text: "", symbol: "lock.shield")])
        #expect(fit(long, 340, locked: true).isEmpty)
        // Long words shorten before they give up for the symbol.
        let shared = GlintBadgeSpec(text: "다른 앱과 공유 1개", symbol: "person.2")
        let sharedFit = AppsBadgeFit.fit([kind, confidence, shared], name: "com.tinyspeck.slackmacgap",
                                         status: AppsBadgeFit.Status(index: 2, short: "공유 1개"), order: [0, 1],
                                         panelWidth: 447, locked: false)
        #expect(sharedFit == [GlintBadgeSpec(text: "공유 1개", symbol: "person.2")])
        // A column never shows the confidence on a row that dropped the kind.
        for width in stride(from: CGFloat(300), through: 700, by: 5) {
            for name in ["Slack", "zoom.us.app", long] {
                let shown = fit(name, width)
                #expect(!shown.contains(confidence) || shown.contains(kind))
                #expect(shown.contains { $0.symbol == "lock.shield" })
            }
        }
        // A file the size walk did not reach: "계산 중" while it runs, "크기 모름" after.
        var unsized = resource
        unsized.bytes = nil
        #expect(AppResourceRow.make(unsized, checked: false, locked: false, date: nil, sizing: true).sizeText == "계산 중")
        #expect(AppResourceRow.make(unsized, checked: false, locked: false, date: nil).sizeText == "크기 모름")
    }

    @Test func installerCopyAndTheFinderButtonFollowTheList() async throws {
        let store = await scanned()
        store.group = .installers
        #expect(AppsCopy.installersDescription([.dmg, .pkg, .zip]) == "다운로드와 데스크탑에서 찾은 디스크 이미지 · 설치 패키지 · 압축 파일이에요.")
        #expect(AppsCopy.installersDescription([.dmg]) == "다운로드와 데스크탑에서 찾은 디스크 이미지예요.")
        #expect(AppsCopy.copula(after: "설치 패키지") == "예요" && AppsCopy.copula(after: "압축 파일") == "이에요")
        // "Finder에서 보기": the table's selected rows, else the checked files, never nothing to reveal by design.
        #expect(store.installerURLsToReveal.isEmpty)
        let dmg = try #require(store.installers.first { $0.url.lastPathComponent == "Slack-4.46.101-macOS.dmg" })
        let other = try #require(store.installers.first { $0.id != dmg.id && $0.candidate != nil })
        store.toggle(dmg)
        #expect(store.installerURLsToReveal == [dmg.url])
        store.selectedInstallerRowIDs = [other.id]
        #expect(store.installerURLsToReveal == [other.url])
        // The removing eyebrow names the run, never the stage the title names.
        #expect(AppsCopy.runEyebrow(.uninstall) == "앱 삭제" && AppsCopy.runEyebrow(.installers) == "설치 파일 정리")
        #expect(AppsCopy.runEyebrow(nil) == "앱 삭제")
    }

    /// The window's minimum-size pass proposes the done screen a zero size: its height must not depend on a width
    /// near zero (the result footer once reported one glyph per line, ~1,450 pt, and the split view outgrew the window,
    /// hiding the hero and the bar), and both its minimums fit the 900 × 600 window's detail column.
    @MainActor @Test func theDoneScreenFitsTheMinimumWindow() async throws {
        let model = AppModel(services: .fake(timing: .instant), mode: .fake)
        let store = model.applications
        store.scan()
        await store.awaitTask()
        for id in ["com.tinyspeck.slackmacgap", "com.kakao.kakaotalkmac", "com.docker.docker"] {
            if let app = store.apps.first(where: { $0.bundleID == id }) { store.toggle(app) }
        }
        store.execute(await store.planUninstall())
        await store.awaitTask()
        #expect(store.phase == .done)
        let host = NSHostingController(rootView: AppsDoneView(onRetry: { _ in }).environment(model))
        let minimum = host.sizeThatFits(in: .zero)
        #expect(minimum.height < 520 && minimum.width < 680)
        #expect(abs(host.sizeThatFits(in: CGSize(width: 300, height: 0)).height - minimum.height) < 40)
        let panel = NSHostingController(rootView: AppsResultPanel(onRetry: { _ in }).environment(model))
        #expect(panel.sizeThatFits(in: .zero).height < 200)
    }

    @MainActor @Test func theKeyRingFollowsWhereTheKeysGo() {
        let keys = AppsListKeys()
        // A click alone draws no ring; a key the list handled does, while the keys still reach the list.
        #expect(!keys.showsRing(focus: nil, list: .apps, windowActive: true))
        keys.keyboardDriven = true
        #expect(keys.showsRing(focus: nil, list: .apps, windowActive: true))     // keyboard navigation off: no focus
        #expect(keys.showsRing(focus: .apps, list: .apps, windowActive: true))
        #expect(!keys.showsRing(focus: .leftovers, list: .apps, windowActive: true))
        #expect(!keys.showsRing(focus: .apps, list: .apps, windowActive: false))  // inactive window
        keys.keysReachList = false                                                 // a table or the search field has them
        #expect(!keys.showsRing(focus: nil, list: .apps, windowActive: true))
        // Which first responders leave the keys with the window's SwiftUI content.
        #expect(AppsKeyResponderReader.keysReachContent(NSView()))
        #expect(!AppsKeyResponderReader.keysReachContent(NSTableView()))
        #expect(!AppsKeyResponderReader.keysReachContent(NSOutlineView()))
        #expect(!AppsKeyResponderReader.keysReachContent(NSTextView()))
        #expect(!AppsKeyResponderReader.keysReachContent(nil))
    }

    @Test func anAppWhoseBundleIsNotOnThisDiskHasNoIcon() async throws {
        let store = await scanned()
        var missing = try app(store, "com.tinyspeck.slackmacgap")
        missing.url = URL(fileURLWithPath: "/nonexistent-glint-test/Slack.app")
        #expect(store.icon(for: missing) == nil)          // the screens draw the app.dashed placeholder
        #expect(store.icon(for: missing) == nil)          // cached as missing
        var present = try app(store, "com.apple.calculator")
        present.url = URL(fileURLWithPath: "/System/Applications/Calculator.app")
        #expect(store.icon(for: present) != nil)
    }
}

/// Plans through the fake uninstaller, each dry run held for a moment (a slow disk), counting the calls.
private nonisolated final class SlowPlanner: Uninstalling {
    private let base: any Uninstalling
    private let count = Mutex(0)

    init(_ base: any Uninstalling) { self.base = base }

    var calls: Int { count.withLock { $0 } }

    func makePlan(_ selections: [UninstallSelection], mode: UninstallMode) async -> UninstallPlan {
        count.withLock { $0 += 1 }
        try? await Task.sleep(for: .milliseconds(120))
        return await base.makePlan(selections, mode: mode)
    }

    func execute(_ plan: UninstallPlan) -> AsyncStream<UninstallEvent> { base.execute(plan) }
}

/// The fake world's scan on the first pass; every later pass delivers a first, partial overview (the catalog's apps,
/// no unused apps, leftovers or installers yet, not complete) and then waits until the scan is stopped.
private nonisolated final class StallingRescanner: AppsScanning {
    private let first: any AppsScanning
    private let passes = Mutex(0)

    init(_ first: any AppsScanning) { self.first = first }

    func overview(ignore: IgnoreMatcher, unusedDays: Int, fullDiskAccess: FullDiskAccessStatus) -> AsyncStream<AppsOverview> {
        let pass = passes.withLock { n in
            n += 1
            return n
        }
        let base = first.overview(ignore: ignore, unusedDays: unusedDays, fullDiskAccess: fullDiskAccess)
        if pass == 1 { return base }
        return AsyncStream { continuation in
            let task = Task {
                for await overview in base where !overview.apps.isEmpty {
                    continuation.yield(AppsOverview(appCount: overview.appCount, unusedAppIDs: [], leftovers: [], installers: [],
                                                    isComplete: false, scannedAt: Date(), apps: overview.apps))
                    break
                }
                // Never finishes: the scan has to be stopped.
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Lists the fake world's apps on its first pass only; every later pass is a catalog that fails before its first
/// listing (one complete overview, no apps, a failure), or (`.nothing`) a stream that ends without any overview.
private nonisolated final class FirstPassOnlyScanner: AppsScanning {
    enum Later { case failedCatalog, nothing }
    private let first: any AppsScanning
    private let later: Later
    private let passes = Mutex(0)

    init(_ first: any AppsScanning, later: Later = .failedCatalog) {
        self.first = first
        self.later = later
    }

    func overview(ignore: IgnoreMatcher, unusedDays: Int, fullDiskAccess: FullDiskAccessStatus) -> AsyncStream<AppsOverview> {
        let pass = passes.withLock { n in
            n += 1
            return n
        }
        if pass == 1 { return first.overview(ignore: ignore, unusedDays: unusedDays, fullDiskAccess: fullDiskAccess) }
        if later == .nothing { return AsyncStream { $0.finish() } }
        return AsyncStream { continuation in
            continuation.yield(AppsOverview(appCount: 0, unusedAppIDs: [], leftovers: [], installers: [], isComplete: true,
                                            scannedAt: Date(), catalogComplete: true,
                                            catalogFailure: .permissionDenied(path: "/Applications", posixCode: EIO)))
            continuation.finish()
        }
    }
}


extension ApplicationsStoreTests {
    @Test func externalDisposalRemovesOnlySuccessfulLeftoverResources() async throws {
        let store = await scanned()
        let group = try #require(store.leftovers.first { $0.resources.count > 1 })
        let resource = try #require(group.resources.first)
        let oldBytes = store.leftoversBytes
        let oldCount = store.leftovers.flatMap(\.resources).count
        var result = DisposalItemResult(id: resource.id, origin: .leftover(ownerID: group.id, kind: resource.kind),
            path: resource.url.path(percentEncoded: false), method: .moveToTrash, outcome: .failed, freedBytes: 0)
        store.reconcileDisposedResources([result])
        #expect(store.leftoversBytes == oldBytes)
        #expect(store.leftovers.flatMap(\.resources).count == oldCount)
        result.outcome = .trashed
        store.reconcileDisposedResources([result])
        #expect(store.leftoversBytes == oldBytes - (resource.bytes ?? 0))
        #expect(store.leftovers.flatMap(\.resources).count == oldCount - 1)
        #expect(!store.leftovers.flatMap(\.resources).contains { $0.id == resource.id })
    }

    @Test func unusedThresholdUpdatesOpenResultsWithoutRescanningAndKeepsIgnoreRules() async throws {
        let store = await scanned()
        let scan = store.scannedAt
        #expect(store.unusedApps.map(\.name) == ["IntelliJ IDEA"])
        store.unusedDays = 365
        #expect(store.unusedApps.isEmpty)
        store.unusedDays = 90
        #expect(store.unusedApps.map(\.name) == ["IntelliJ IDEA"])
        #expect(!store.unusedApps.contains { $0.name == "Spotify" })
        #expect(store.scannedAt == scan && store.phase == .browsing)
    }

    @Test func uninstallingAnAppUnregistersItsOpenAtLoginEntryAndLeavesTheOthers() async throws {
        // Arrange: the sample registers Figma and 카카오톡 to open at login, plus an entry that points nowhere
        let world = FakeWorld(sample: .standard)
        let store = await scanned(world)
        let figma = try app(store, "com.figma.desktop")   // the catalog keeps bundle ids in lower case
        store.toggle(figma)

        // Act
        let plan = await store.planUninstall()
        store.execute(plan)
        await store.awaitTask()

        // Assert: the sheet lists the one entry, the run unregisters it once the bundle is in the Trash
        #expect(plan.loginItems.map(\.item.name) == ["Figma"])
        #expect(store.report?.loginItemResults.map(\.outcome) == [.unregistered])
        #expect(Set(world.classicLoginItems.map(\.name)) == ["카카오톡", "Old Launcher"])
        let notes = store.report?.notes ?? []
        #expect(!notes.contains(UninstallToken.loginItemNotUnregistered))
    }

    @Test func anAppWithoutAnOpenAtLoginEntryPlansNone() async throws {
        // Arrange
        let store = await scanned()
        store.toggle(try app(store, "com.tinyspeck.slackmacgap"))

        // Act
        let plan = await store.planUninstall()

        // Assert
        #expect(plan.loginItems.isEmpty)
    }

    @Test func theLoginItemRowAndNoteSayOnlyTheRegistrationGoes() {
        // Act
        let row = AppsCopy.loginItemsRow(2)
        let note = AppsCopy.note(UninstallToken.loginItemNotUnregistered)

        // Assert
        #expect(row.title == "로그인 항목 등록 해제" && row.value == "2개")
        #expect(row.detail.contains("등록만 해제"))
        #expect(note.text != UninstallToken.loginItemNotUnregistered && note.text.contains("로그인 항목"))
        #expect(AppsCopy.offersLoginItemsSettings(UninstallToken.loginItemNotUnregistered))
        #expect(AppsCopy.offersLoginItemsSettings(UninstallToken.openLoginItemsSettings))
        #expect(!AppsCopy.offersLoginItemsSettings(UninstallToken.receiptNeedsAdmin))
        // Two notes that both end in "open the Login Items settings" show the button once, under the first.
        let both = [UninstallToken.receiptNeedsAdmin, UninstallToken.openLoginItemsSettings, UninstallToken.loginItemNotUnregistered]
        #expect(AppsCopy.loginItemsSettingsNote(in: both) == UninstallToken.openLoginItemsSettings)
        #expect(AppsCopy.loginItemsSettingsNote(in: [UninstallToken.receiptNeedsAdmin]) == nil)
    }

}
