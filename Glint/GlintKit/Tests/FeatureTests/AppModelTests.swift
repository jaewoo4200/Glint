import Foundation
import GlintCore
import GlintFakes
@testable import GlintFeatures
import Testing

@Suite struct AppModelTests {
    @Test func defaultsToCheckupAndFakesInTests() {
        let model = AppModel()
        #expect(model.mode == .fake)      // a test process never gets the live set
        #expect(model.selectedModule == .checkup)
        #expect(model.windowTitle.hasPrefix("Glint"))
    }

    @Test func launchModeFromArguments() {
        #expect(AppLaunch.mode(arguments: ["Glint"], isTestProcess: false) == .live)
        #expect(AppLaunch.mode(arguments: ["Glint", "-GlintFakeData", "YES"], isTestProcess: false) == .fake)
        #expect(AppLaunch.mode(arguments: ["Glint"], isTestProcess: true) == .fake)
    }

    @Test func everyModuleHasPresentation() {
        for module in Module.allCases {
            #expect(!module.symbol.isEmpty)
            #expect(!module.plainTitle.isEmpty)
        }
    }

    @Test("capture overrides: forced accessibility branches and a preview focus id")
    func captureOverrides() {
        #expect(AppLaunch.forcing(arguments: ["Glint"]) == GlintAccessibility())
        let forced = AppLaunch.forcing(arguments: ["Glint", "-GlintForceReduceMotion", "YES", "-GlintForceIncreaseContrast", "1",
                                                   "-GlintForceReduceTransparency", "NO"])
        #expect(forced.reduceMotion && forced.increaseContrast && !forced.reduceTransparency)
        #expect(AppLaunch.previewFocus(arguments: ["Glint", "-GlintPreviewFocus", "bar.primary"]) == "bar.primary")
        #expect(AppLaunch.previewFocus(arguments: ["Glint", "-GlintPreviewFocus", "-GlintModule"]) == nil)
        #expect(AppLaunch.previewFocus(arguments: ["Glint"]) == nil)
        #expect(AppLaunch.launchModule(arguments: ["Glint", "-GlintModule", "cleanup"]) == .cleanup)
    }

    @Test("one 기록 store and one 설정 store per app, mirroring into the running module stores")
    func ownsHistoryAndSettings() {
        let model = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        #expect(model.history === model.history)
        #expect(!model.settings.showEnglishLabels)   // 영어 병기 is off by default (DESIGN.md §5)
        model.settings.alwaysTrash = true
        model.settings.largeFileThresholdMB = 500
        #expect(model.cleanup.alwaysTrash)
        #expect(model.clutter.largeThresholdMB == 500)
    }

    @Test("stages: every module idle at launch; the backdrop is vivid and nothing drifts")
    func stagesAtLaunch() {
        let model = AppModel()
        for module in Module.allCases {
            #expect(model.stage(of: module) == .idle)
            #expect(!model.isScanning(module))
        }
        #expect(!model.isScanning && model.scanningModule == nil)
        #expect(model.backdropIntensity == .vivid)
    }

    @Test("VoiceOver hears when a scan or a run ends, never on a module switch or a start")
    func announcements() {
        // The shell speaks for 정리's scan, 앱, 잡동사니 and 공간 지도.
        #expect(AppModel.announcement(module: .cleanup, from: .scanning, to: .results, badge: "12.4 GB")
                == "정리 스캔을 마쳤어요 · 12.4 GB 찾음")
        #expect(AppModel.announcement(module: .spaceMap, from: .scanning, to: .results, badge: nil) == "공간 지도 스캔을 마쳤어요")
        #expect(AppModel.announcement(module: .applications, from: .running, to: .done, badge: nil) == "앱 작업을 마쳤어요")
        #expect(AppModel.announcement(module: .clutter, from: .running, to: .done, badge: nil) == "잡동사니 작업을 마쳤어요")
        #expect(AppModel.announcement(module: .cleanup, from: .idle, to: .scanning, badge: nil) == nil)
        #expect(AppModel.announcement(module: .clutter, from: .results, to: .results, badge: nil) == nil)
        #expect(AppModel.announcement(module: .clutter, from: .results, to: .idle, badge: nil) == nil)

        // How it ended: stopped, failed, back to idle.
        #expect(AppModel.announcement(module: .spaceMap, from: .scanning, to: .results, badge: nil, scanEnd: .stopped)
                == "공간 지도 스캔을 멈췄어요")
        #expect(AppModel.announcement(module: .cleanup, from: .scanning, to: .results, badge: "3.1 GB", scanEnd: .stopped)
                == "정리 스캔을 멈췄어요 · 3.1 GB 찾음")
        #expect(AppModel.announcement(module: .spaceMap, from: .scanning, to: .idle, badge: nil,
                                      scanEnd: .failed(reason: "이 위치를 읽을 수 없어요."))
                == "공간 지도 스캔을 하지 못했어요 · 이 위치를 읽을 수 없어요.")
        #expect(AppModel.announcement(module: .spaceMap, from: .scanning, to: .results, badge: nil,
                                      scanEnd: .failed(reason: "이 위치를 읽을 수 없어요."))
                == "공간 지도 스캔을 하지 못했어요 · 이 위치를 읽을 수 없어요.")
        #expect(AppModel.announcement(module: .clutter, from: .scanning, to: .idle, badge: nil, scanEnd: .noResult)
                == "잡동사니 스캔이 결과 없이 끝났어요")
        #expect(AppModel.announcement(module: .performance, from: .scanning, to: .idle, badge: nil, scanEnd: .stopped)
                == "성능 스캔을 멈췄어요")
        // A scan that did not finish is never "마쳤어요".
        for module in Module.allCases {
            for end in [AppModel.ScanEnd.stopped, .noResult, .failed(reason: "읽지 못했어요"), .incomplete(reason: "읽지 못했어요")] {
                for to in [AppModel.Stage.results, .idle] {
                    let text = AppModel.announcement(module: module, from: .scanning, to: to, badge: "1 GB", scanEnd: end)
                    #expect(text?.contains("마쳤어요") != true, "\(module) \(end) → \(to): \(text ?? "")")
                }
            }
        }

        // One owner per event: 점검 and 성능 post their own results and done lines, 정리 its done line.
        for module in [Module.checkup, .performance] {
            #expect(AppModel.announcement(module: module, from: .scanning, to: .results, badge: "3개") == nil)
            #expect(AppModel.announcement(module: module, from: .scanning, to: .results, badge: nil, scanEnd: .stopped) == nil)
        }
        for module in [Module.checkup, .performance, .cleanup] {
            #expect(AppModel.announcement(module: module, from: .running, to: .done, badge: nil) == nil)
        }
    }

    @Test("a finished run taps once: the shell taps unless the screen taps itself (정리, 앱, 성능)")
    func finishedRunTaps() {
        #expect(!ShellStageKey.finishedRun(.init(module: .clutter, stage: .running), .init(module: .spaceMap, stage: .done)))
        for module in [Module.checkup, .clutter, .spaceMap] {
            #expect(ShellStageKey.finishedRun(.init(module: module, stage: .running), .init(module: module, stage: .done)))
        }
        for module in [Module.cleanup, .applications, .performance] {
            #expect(!ShellStageKey.finishedRun(.init(module: module, stage: .running), .init(module: module, stage: .done)))
        }
        #expect(!ShellStageKey.finishedRun(.init(module: .clutter, stage: .scanning), .init(module: .clutter, stage: .results)))
    }

    @Test("공간 지도: a failed first scan, a failed rescan and a stopped rescan are said as such")
    func spaceMapScanEnds() async throws {
        let world = FakeWorld(sample: .standard, failures: .diskScanFails)
        let model = AppModel(services: .fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.suite("appmodel"))
        let store = model.spaceMap
        await store.refreshTargets()
        store.startScan()
        await store.awaitTask()
        // Failed before any map: back on the idle screen with the failure label; VoiceOver hears the reason.
        #expect(model.stage(of: .spaceMap) == .idle)
        let failure = try #require(store.failure)
        #expect(model.scanEnd(of: .spaceMap) == .failed(reason: SpaceMapText.scanFailure(failure)))
        let failedText = AppModel.announcement(module: .spaceMap, from: .scanning, to: .idle, badge: nil,
                                               scanEnd: model.scanEnd(of: .spaceMap))
        #expect(failedText == "공간 지도 스캔을 하지 못했어요 · \(SpaceMapText.scanFailure(failure))")

        world.setFailures([])
        store.startScan()
        await store.awaitTask()
        #expect(model.stage(of: .spaceMap) == .results)
        #expect(model.scanEnd(of: .spaceMap) == .finished)

        // 중지 on a rescan: the old map comes back, and it is not this scan's.
        store.startScan()
        store.cancelScan()
        #expect(model.stage(of: .spaceMap) == .results)
        #expect(model.scanEnd(of: .spaceMap) == .stopped)

        // A rescan that fails also keeps the old map: "하지 못했어요", never "마쳤어요".
        world.setFailures(.diskScanFails)
        store.startScan()
        await store.awaitTask()
        #expect(model.stage(of: .spaceMap) == .results)
        guard case .failed = model.scanEnd(of: .spaceMap) else {
            Issue.record("expected a failed scan, got \(model.scanEnd(of: .spaceMap))")
            return
        }
    }

    @Test("성능 and 점검 stopped scans never announce 마쳤어요")
    func stoppedScans() {
        let model = AppModel(services: .fake(timing: .instant), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        model.performance.startScan()
        model.performance.cancelScan()   // before anything came back: the idle screen again
        #expect(model.stage(of: .performance) == .idle)
        #expect(model.scanEnd(of: .performance) == .stopped)
        #expect(AppModel.announcement(module: .performance, from: .scanning, to: .idle, badge: nil,
                                      scanEnd: model.scanEnd(of: .performance)) == "성능 스캔을 멈췄어요")

        model.checkup.scan()
        model.checkup.stop()
        let stage = model.stage(of: .checkup)
        #expect(stage == .results || stage == .idle)
        #expect(model.scanEnd(of: .checkup) == .stopped)
        let text = AppModel.announcement(module: .checkup, from: .scanning, to: stage, badge: model.badge(for: .checkup),
                                         scanEnd: model.scanEnd(of: .checkup))
        #expect(text?.contains("마쳤어요") != true)
    }

    @Test("앱: a catalog read only part way browses under a warning, and is announced as such, never 마쳤어요")
    func appsCatalogFailureIsSaid() async {
        let world = FakeWorld(sample: .standard, failures: .appCatalogFails)
        let model = AppModel(services: .fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.suite("appmodel"))
        model.select(.applications)
        model.applications.scan()
        await model.applications.awaitTask()
        #expect(model.stage(of: .applications) == .results && model.applications.failure != nil)
        let end = model.scanEnd(of: .applications)
        #expect(end == .incomplete(reason: AppModel.appsCatalogFailure))
        let text = AppModel.announcement(module: .applications, from: .scanning, to: .results,
                                         badge: model.badge(for: .applications), scanEnd: end)
        #expect(text?.hasPrefix("앱 스캔이 일부만 끝났어요 · \(AppModel.appsCatalogFailure)") == true)
        #expect(text?.contains("마쳤어요") == false)

        // The same scan without the failure is a finished one.
        world.setFailures([])
        model.applications.scan()
        await model.applications.awaitTask()
        #expect(model.scanEnd(of: .applications) == .finished)
    }

    @Test("the 점검 badge is the results hero's number: it follows inclusion, like 정리's")
    func checkupBadgeFollowsInclusion() async throws {
        let world = FakeWorld(sample: .standard)
        let model = AppModel(services: .fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.suite("appmodel"))
        let store = model.checkup
        func text(_ bytes: ByteCount) -> String {
            let parts = ByteCountText.split(bytes)
            return "\(parts.value) \(parts.unit)"
        }
        #expect(model.badge(for: .checkup) == nil)
        store.scan()
        await store.awaitTask()
        #expect(store.phase == .results)
        #expect(model.badge(for: .checkup) == text(store.runnableBytes))

        // Excluding a tile drops the hero, the 정리 badge and the 점검 badge together.
        let cleanupBefore = model.cleanup.selectedBytes
        let excluded = store.bytes(.devCaches)
        #expect(excluded > 0)
        store.setIncluded(.devCaches, false)
        #expect(store.runnableBytes < store.totalFoundBytes)
        #expect(model.badge(for: .checkup) == text(store.runnableBytes))
        #expect(model.cleanup.selectedBytes == cleanupBefore - excluded)

        // Including 잡동사니 with a pick raises the hero and the badge.
        store.setIncluded(.clutter, true)
        let file = try #require(model.clutter.result?.files.first)
        model.clutter.setSelected(file, true)
        #expect(model.badge(for: .checkup) == text(store.runnableBytes))
    }

    @Test("⌘R 스캔 does what the screen's own scan control does, and nothing behind a sheet or during a scan")
    func scanCommand() async {
        let model = AppModel(services: .fake(timing: .instant), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        #expect(model.scanCommand != nil)            // 점검's hero
        model.showHistory = true
        #expect(model.scanCommand == nil)
        model.showHistory = false
        model.mainWindowHasSheet = true               // e.g. 공간 지도's "다시 계산할까요?"
        #expect(model.scanCommand == nil)
        #expect(model.isShowingSheet)
        model.mainWindowHasSheet = false

        // 공간 지도's hero needs a place to draw.
        model.select(.spaceMap)
        #expect(model.spaceMap.chosenTarget == nil && model.scanCommand == nil)

        // 정리: the hero on idle, nothing while it scans, the toolbar's rescan on results.
        model.select(.cleanup)
        model.scanCommand?()
        #expect(model.stage(of: .cleanup) == .scanning)
        #expect(model.scanCommand == nil)
        // A checkup drives 정리's store: it waits while 정리 scans.
        model.select(.checkup)
        #expect(model.scanCommand == nil)
        model.select(.cleanup)
        await model.cleanup.awaitTask()
        #expect(model.stage(of: .cleanup) == .results)
        #expect(model.scanCommand == nil)             // no screen published a rescan (a review, an empty result)
        var rescans = 0
        model.setToolbarActions([ModuleToolbarAction(title: "다시 스캔", symbol: AppModel.rescanSymbol) { rescans += 1 }],
                                for: .cleanup)
        model.scanCommand?()
        #expect(rescans == 1)
        model.setToolbarActions([ModuleToolbarAction(title: "다시 스캔", symbol: AppModel.rescanSymbol, isEnabled: false) {}],
                                for: .cleanup)
        #expect(model.scanCommand == nil)
        #expect(!model.isRunningAnything)
    }

    @Test("⌘R and 다시 스캔 on 점검's results wait while 정리 runs: the checkup's rescan would cancel its batch")
    func checkupRescanWaitsForRuns() async throws {
        let model = AppModel(services: .fake(timing: .instant), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        model.checkup.scan()
        await model.checkup.awaitTask()
        #expect(model.stage(of: .checkup) == .results)
        // 모두 검토 › 정리 › its own run (cleaning), then back to 점검 with ⌘1.
        model.select(.cleanup)
        let plan = await model.cleanup.plan()
        try #require(!plan.items.isEmpty)
        model.cleanup.clean(plan)
        #expect(model.stage(of: .cleanup) == .running)
        model.select(.checkup)
        var rescans = 0
        model.setToolbarActions([ModuleToolbarAction(title: "다시 스캔", symbol: AppModel.rescanSymbol) { rescans += 1 }],
                                for: .checkup)
        #expect(model.checkupBlocker == AppModel.Busy(module: .cleanup, isRunning: true))
        #expect(!model.canScan && model.scanCommand == nil)
        // The toolbar's own 다시 스캔 is held too (the screen published it enabled), with a tooltip saying why.
        #expect(model.toolbarActions.first?.isEnabled == true)
        #expect(model.shownToolbarActions.first?.isEnabled == false)
        #expect(model.shownToolbarActions.first?.help == AppModel.rescanBlockedHelp)
        // The menu bar's 점검 시작 waits as well, and says what for.
        #expect(MenuBarScreen.startTitle(busy: model.checkupBlocker) == "정리 작업 중…")

        await model.cleanup.awaitTask()
        #expect(model.stage(of: .cleanup) == .done)
        #expect(model.checkupBlocker == nil)
        #expect(model.canScan)
        #expect(model.shownToolbarActions.first?.isEnabled == true)
        model.scanCommand?()
        #expect(rescans == 1)
    }

    @Test("while the checkup scans, ⌘R on 정리 and 잡동사니 waits (their stores are the checkup's); 앱 does not")
    func drivenStoresWaitForTheCheckup() {
        let model = AppModel(services: .fake(timing: .instant), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        model.checkup.scan()
        #expect(model.checkupBlocker == AppModel.Busy(module: .checkup, isRunning: false))
        model.select(.clutter)
        #expect(model.scanBlocked(.clutter) && !model.canScan)
        model.select(.cleanup)
        #expect(model.scanBlocked(.cleanup) && !model.canScan)
        model.select(.applications)
        #expect(!model.scanBlocked(.applications) && model.canScan)
        model.checkup.stop()
        #expect(!model.scanBlocked(.clutter) && !model.scanBlocked(.cleanup))
    }

    @Test("an unreadable ignore list locks every disposing run pill until it is reset")
    func ignoreListLocksRuns() async throws {
        let world = FakeWorld(sample: .standard, failures: .ignoreListUnavailable)
        let model = AppModel(services: .fake(timing: .instant, world: world), mode: .fake,
                             defaults: TestDefaults.suite("appmodel"))
        await model.ignoreList.load()
        #expect(model.disposalLocked)
        model.select(.cleanup)
        model.cleanup.startScan()
        await model.cleanup.awaitTask()
        #expect(model.cleanup.selectedCount > 0)
        let locked = try #require(ShellBarState.current(model))
        let run = try #require(locked.primary)
        #expect(run.title == "정리" && !run.isEnabled)
        #expect(locked.tail == ShellBarState.lockedTail)

        // 설정 › 무시 목록 › 초기화: the pill comes back in place.
        await model.ignoreList.reset()
        #expect(!model.disposalLocked)
        let open = try #require(ShellBarState.current(model))
        #expect(open.tail != ShellBarState.lockedTail)
        #expect(open.primary?.isEnabled == true)

        // 성능's run changes settings, not files: it is never locked.
        var performanceBar = ShellBarState(lead: "항목 2개", primary: GlintBarAction(title: "적용"))
        if Module.performance.disposes { performanceBar.lockRun() }
        #expect(performanceBar.primary?.isEnabled == true)
    }

    @Test("two modules' live bars are two morph states (switching between scans re-morphs the summary)")
    func liveBarsKeyByModule() {
        var a = ShellBarState(lead: "", live: { _ in ("약 40초 남음", nil) }, secondary: GlintBarAction(title: "중지", symbol: "stop.fill"))
        var b = a
        #expect(a.morphKey == b.morphKey)
        a.liveID = "checkup.scanning"
        b.liveID = "spaceMap.scanning"
        #expect(a.morphKey != b.morphKey)

        let model = AppModel(services: .fake(timing: .instant), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        model.checkup.scan()
        #expect(ShellBarState.current(model)?.morphKey.hasPrefix("live:checkup.") == true)
    }

    @Test("the launch module or the stored one is applied once per process")
    func restoresSelectionOnce() {
        let model = AppModel()
        model.restoreSelectionOnce(launch: nil, stored: .clutter)
        #expect(model.selectedModule == .clutter)
        model.selectedModule = .checkup   // e.g. the menu bar's 점검 시작
        model.restoreSelectionOnce(launch: .cleanup, stored: .clutter)   // the window reopens
        #expect(model.selectedModule == .checkup)

        let launched = AppModel()
        launched.restoreSelectionOnce(launch: .performance, stored: .clutter)
        #expect(launched.selectedModule == .performance)
    }

    @Test("a module chosen before the main window first appears is kept (점검 시작 or ⌘1–⌘6 with the window closed)")
    func choiceBeforeFirstAppearanceWins() {
        // The menu bar's 점검 시작 picks 점검, which is also the default: choosing it still settles the selection.
        let fromMenuBar = AppModel()
        fromMenuBar.select(.checkup)
        fromMenuBar.restoreSelectionOnce(launch: .cleanup, stored: .clutter)   // the window's first onAppear
        #expect(fromMenuBar.selectedModule == .checkup)

        let fromShortcut = AppModel()
        fromShortcut.select(.performance)                                        // ⌘6
        fromShortcut.restoreSelectionOnce(launch: nil, stored: .clutter)
        #expect(fromShortcut.selectedModule == .performance)

        // A plain assignment before the window appears (a List echoing its binding) does not cancel the restore.
        let echoed = AppModel()
        echoed.selectedModule = .checkup
        echoed.restoreSelectionOnce(launch: nil, stored: .clutter)
        #expect(echoed.selectedModule == .clutter)
    }

    @Test("launch work runs once; later calls only re-probe")
    func startIsIdempotent() async {
        let model = AppModel()
        await model.start()
        let disk = model.startupDisk
        #expect(disk != nil)
        #expect(model.fullDiskAccess != .unknown)
        await model.start()
        await model.ensureStarted()
        #expect(model.startupDisk?.id == disk?.id)
    }

    @Test("reopening the main window re-reads the disk, so the footer does not keep the old free space")
    func reopenRefreshesDisk() async throws {
        let world = FakeWorld()
        let model = AppModel(services: .fake(world: world), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        await model.start()
        let before = try #require(model.startupDisk?.usage?.free)
        // A big download lands while the window is closed.
        world.insert(SampleItem(path: world.sample.home + "/Downloads/glint-reopen-test.bin", kind: .file,
                                bytes: 3_000_000_000, modified: world.sample.daysAgo(0), ownerUID: world.sample.uid))
        await model.start()   // the window opens again
        let after = try #require(model.startupDisk?.usage?.free)
        #expect(after == before - 3_000_000_000)
    }

    @Test("the disk footer loads, then shows usage; it never stays a skeleton once the volumes were read")
    func diskStatus() async {
        let model = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        #expect(model.diskStatus == .loading)
        #expect(!model.hasRegisteredVolumes)
        await model.start()
        #expect(model.hasRegisteredVolumes)
        guard case .ready(let name, let usage) = model.diskStatus else {
            Issue.record("expected usage after launch, got \(model.diskStatus)")
            return
        }
        #expect(!name.isEmpty && usage.total > 0)
    }

    @Test("module switches wait while a sheet is up on the main window")
    func sheetBlocksModuleSwitch() {
        let model = AppModel(services: .fake(), mode: .fake, defaults: TestDefaults.suite("appmodel"))
        #expect(!model.isShowingSheet)
        model.showHistory = true
        #expect(model.isShowingSheet)
        model.showHistory = false
        #expect(!model.isShowingSheet)
        // An alert a screen keeps in its own state (공간 지도's confirmations) is attached to the window too.
        model.select(.spaceMap)
        model.mainWindowHasSheet = true
        #expect(model.isShowingSheet)
        model.mainWindowHasSheet = false
        #expect(!model.isShowingSheet)
    }
}

/// The shell's toolbar slot: one set of actions per module, so the screen that is leaving never shows or wipes the
/// next screen's actions (its onDisappear may run after the next screen appeared). Nested so `--filter AppModelTests`
/// runs it.
extension AppModelTests {
    @Suite("Toolbar slot") struct ToolbarSlot {
        private func actions(_ titles: String...) -> [ModuleToolbarAction] {
            titles.map { ModuleToolbarAction(title: $0, symbol: "circle") {} }
        }

        @Test("a module's actions disappear the moment another module is highlighted")
        func switchHidesOldActions() {
            let model = AppModel()
            model.selectedModule = .applications
            model.setToolbarActions(actions("Finder에서 보기", "다시 스캔"), for: .applications)
            #expect(model.toolbarActions.map(\.title) == ["Finder에서 보기", "다시 스캔"])
            model.selectedModule = .cleanup
            #expect(model.toolbarActions.isEmpty)
            model.selectedModule = .applications
            #expect(model.toolbarActions.isEmpty)   // the screen publishes again when it reappears
        }

        @Test("the leaving screen's late clear does not wipe the new screen's actions; the new screen's own clear works")
        func lateClearIsDropped() {
            let model = AppModel()
            model.selectedModule = .applications
            model.setToolbarActions(actions("Finder에서 보기"), for: .applications)
            model.selectedModule = .checkup
            model.setToolbarActions(actions("다시 스캔"), for: .checkup)       // the checkup results screen appears
            model.setToolbarActions([], for: .applications)                    // the apps screen's onDisappear, later
            #expect(model.toolbarActions.map(\.title) == ["다시 스캔"])
            model.setToolbarActions([], for: .checkup)                       // the checkup screen's own clear
            #expect(model.toolbarActions.isEmpty)
        }

        @Test("a clear before the new screen publishes, and clears inside the module later, behave normally")
        func clearsInsideTheModule() {
            let model = AppModel()
            model.selectedModule = .performance
            model.setToolbarActions(actions("다시 스캔"), for: .performance)
            model.selectedModule = .clutter
            model.setToolbarActions([], for: .performance)                     // the performance screen leaves first
            model.setToolbarActions(actions("Finder에서 보기"), for: .clutter)  // then the clutter review publishes
            #expect(model.toolbarActions.map(\.title) == ["Finder에서 보기"])
            model.setToolbarActions([], for: .clutter)                         // a phase change right away: a real clear
            #expect(model.toolbarActions.isEmpty)
            model.setToolbarActions(actions("Finder에서 보기"), for: .clutter)
            #expect(model.toolbarActions.map(\.title) == ["Finder에서 보기"])
        }

        @Test("keyed writes need no attribution; a write naming a module that is not highlighted is dropped")
        func keyedWrites() {
            let model = AppModel()
            model.selectedModule = .spaceMap
            model.setToolbarActions(actions("다시 계산"), for: .spaceMap)
            #expect(model.toolbarActions.map(\.title) == ["다시 계산"])
            model.setToolbarActions([], for: .spaceMap)
            #expect(model.toolbarActions.isEmpty)

            // Only the highlighted module's screen exists, so another module's write is a leaving screen's: it is never
            // stored for a later visit.
            model.setToolbarActions(actions("Finder에서 보기"), for: .applications)
            model.selectedModule = .applications
            #expect(model.toolbarActions.isEmpty)
        }

        @Test("a leaving screen's late keyed write never lands in the new module's slot, nor its keyed clear wipes it")
        func lateKeyedWritesStayOut() {
            let model = AppModel()
            model.selectedModule = .applications
            model.setToolbarActions(actions("Finder에서 보기", "다시 스캔"), for: .applications)
            model.selectedModule = .cleanup
            model.setToolbarActions(actions("검토"), for: .cleanup)                  // the new screen publishes
            model.setToolbarActions(actions("Finder에서 보기"), for: .applications)   // the apps scan finishes mid-transition
            #expect(model.toolbarActions.map(\.title) == ["검토"])
            model.setToolbarActions([], for: .applications)                          // its onDisappear
            #expect(model.toolbarActions.map(\.title) == ["검토"])
            model.setToolbarActions([], for: .cleanup)                               // the cleanup screen's own clear
            #expect(model.toolbarActions.isEmpty)
            model.selectedModule = .applications
            #expect(model.toolbarActions.isEmpty)                                    // nothing stale waits there
        }
    }

    /// The menu bar extra's switch: a plain value mirrored from UserDefaults (never @AppStorage into isInserted).
    @Suite("Menu bar preference") struct MenuBarSwitch {
        @Test("reads the preference, writes it back when the status item is removed, follows Settings")
        func mirrorsDefaults() {
            let defaults = TestDefaults.suite("menubar")
            let key = PrefKey.showMenuBarExtra.rawValue
            let pref = MenuBarPreference(defaults: defaults)
            #expect(!pref.isInserted)

            defaults.set(true, forKey: key)        // Settings › 메뉴 막대에 표시
            pref.sync()
            #expect(pref.isInserted)

            pref.isInserted = false                // ⌘-dragged off the menu bar
            #expect(!defaults.bool(forKey: key))

            let again = MenuBarPreference(defaults: defaults)
            #expect(!again.isInserted)
        }

        @Test("the menu bar's busy title names what is scanning or running")
        func startTitle() {
            #expect(MenuBarScreen.startTitle(busy: nil) == "점검 시작")
            #expect(MenuBarScreen.startTitle(busy: .init(module: .checkup, isRunning: false)) == "점검 중…")
            #expect(MenuBarScreen.startTitle(busy: .init(module: .spaceMap, isRunning: false)) == "공간 지도 스캔 중…")
            #expect(MenuBarScreen.startTitle(busy: .init(module: .clutter, isRunning: true)) == "잡동사니 작업 중…")
        }
    }
}

/// Launch-time recovery of a run an earlier process could not finish (InterruptedRuns).
extension AppModelTests {
    @Suite("Interrupted runs") struct Interrupted {
        /// A deletion log in memory.
        private actor Log: DeletionLogging {
            var records: [DeletionRecord] = []
            func append(_ record: DeletionRecord) async throws(GlintError) { records.append(record) }
            func recent(days: Int) async -> [DeletionRecord] { records }
        }

        /// A real folder (symbolic links resolved: the rename refuses to follow one, and the temporary folder is one).
        private func folder() throws -> String {
            let url = URL.temporaryDirectory.appending(path: "glint-interrupted-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            let resolved = try #require(realpath(url.path(percentEncoded: false), nil))
            defer { free(resolved) }
            return String(cString: resolved)
        }

        /// A file at `path`, renamed to a staging name as DisposalEngine does, and the intent record it wrote first.
        private func staged(_ path: String, method: DisposalMethod = .moveToTrash,
                            ts: Date = Date(timeIntervalSinceNow: -3600)) throws -> (intent: DeletionRecord, staged: String) {
            #expect(FileManager.default.createFile(atPath: path, contents: Data("glint".utf8)))
            var st = stat()
            #expect(lstat(path, &st) == 0)
            let staging = InterruptedRuns.stagingPrefix + UUID().uuidString
            let stagedPath = ((path as NSString).deletingLastPathComponent as NSString).appendingPathComponent(staging)
            #expect(rename(path, stagedPath) == 0)
            let intent = DeletionRecord(ts: ts, runID: UUID(), phase: .intent, module: .cleanup,
                                        origin: .junk(category: "userCaches"), path: path,
                                        fingerprint: Fingerprint(stat: st, fsid: 0), bytes: 5, method: method,
                                        stagingName: staging)
            return (intent, stagedPath)
        }

        @Test("an item a crash left under its staging name gets its own name back, once, and is logged as skipped")
        func restoresStagedItem() async throws {
            let root = try folder()
            defer { try? FileManager.default.removeItem(atPath: root) }
            let original = root + "/cache.db"
            let (intent, stagedPath) = try staged(original)
            let log = Log()

            let written = await InterruptedRuns.recover([intent], before: Date(), log: log)
            #expect(written.count == 1)
            #expect(written.first?.phase == .result && written.first?.outcome == .skipped && written.first?.freedBytes == 0)
            #expect(FileManager.default.fileExists(atPath: original))
            #expect(!FileManager.default.fileExists(atPath: stagedPath))
            #expect(await log.records == written)

            // The next launch: nothing staged any more, nothing written.
            #expect(await InterruptedRuns.recover([intent], before: Date(), log: log).isEmpty)
            #expect(await log.records.count == 1)
        }

        @Test("nothing else is touched: this process's own runs, a name taken since, another item, a permanent removal")
        func leavesEverythingElse() async throws {
            let root = try folder()
            defer { try? FileManager.default.removeItem(atPath: root) }
            let log = Log()

            // Written by this process (a run in flight): never "restored" under the engine's feet.
            let mine = try staged(root + "/mine.bin", ts: Date())
            #expect(await InterruptedRuns.recover([mine.intent], before: Date(timeIntervalSinceNow: -60), log: log).isEmpty)
            #expect(FileManager.default.fileExists(atPath: mine.staged))

            // The original name was taken since: the staged item stays where it is, the new one is not replaced.
            let taken = try staged(root + "/taken.bin")
            #expect(FileManager.default.createFile(atPath: root + "/taken.bin", contents: Data("new".utf8)))
            #expect(await InterruptedRuns.recover([taken.intent], before: Date(), log: log).isEmpty)
            #expect(FileManager.default.fileExists(atPath: taken.staged))
            #expect(FileManager.default.contents(atPath: root + "/taken.bin") == Data("new".utf8))

            // A different item under the staging name (another inode).
            var other = try staged(root + "/other.bin")
            other.intent.fingerprint.inode &+= 1
            #expect(await InterruptedRuns.recover([other.intent], before: Date(), log: log).isEmpty)
            #expect(FileManager.default.fileExists(atPath: other.staged))

            // A permanent removal has no staged item to give back.
            let removal = try staged(root + "/gone.bin", method: .removePermanently)
            #expect(await InterruptedRuns.recover([removal.intent], before: Date(), log: log).isEmpty)
            #expect(await log.records.isEmpty)
        }
    }
}
