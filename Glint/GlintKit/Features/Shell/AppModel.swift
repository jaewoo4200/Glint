import Foundation
import GlintCore
import GlintAutomation
import Observation

/// App-wide state shared by every scene: the highlighted module, one store per module over one service set, and the
/// stores the shell's sheets and windows read (기록, 설정), each created once so their state outlives a sheet.
@Observable
public final class AppModel {
    public var showAutomation = false
    public var selectedModule: Module = .checkup {
        didSet { showAutomation = false; if oldValue != selectedModule { moduleDidChange(from: oldValue) } }
    }
    public let services: Services
    public let mode: AppLaunch.Mode
    let automation: AutomationModel
    private(set) var automationBusy = false
    public let cleanup: CleanupStore
    public let clutter: ClutterStore
    public let spaceMap: SpaceMapStore
    public let checkup: CheckupStore
    public let applications: ApplicationsStore
    public let performance: PerformanceStore
    public let ignoreList: IgnoreListStore
    /// 기록: one store for the app, so a Put Back done in the sheet is still known when the sheet opens again.
    public let history: HistoryStore
    public let security: SecurityStore
    public let assistant: AssistantStore
    public var utilityPanel: UtilityPanel?
    var utilityDestination: UtilityDestination?
    /// 설정 · 일반 · 알림: one store for every scene (the shell reads "영어 병기" from it, the Settings window edits it).
    public let settings: SettingsStore
    /// The menu bar window's vitals: one store for the app, sampled only while that window is on screen.
    public let menuBar: MenuBarStore
    /// Low-space and Trash-size notices, and the Trash reading the menu bar's well shows: one store for the app.
    public let alerts: AlertsStore
    /// The privileged helper's registration (설정 › 일반 › 관리자 작업): one store for the app.
    public let helper: HelperStore
    /// 설정 › 일반 › Glint 제거: one store for the app.
    public let selfRemoval: SelfRemovalStore
    /// Bumped when a tapped notice wants the main window in front (the app scene opens it; AppModel has no windows).
    public private(set) var mainWindowRequest = 0
    public private(set) var fullDiskAccess: FullDiskAccessStatus = .unknown
    public private(set) var startupDisk: ScanTarget?
    /// The volumes have been read once (whatever they said): from then on a start-up disk without usage is
    /// unavailable, not loading (the sidebar footer and the menu bar stop showing a skeleton).
    public private(set) var hasRegisteredVolumes = false
    let updates: ReleaseStore
    public var showHistory = false

    /// A window-modal sheet is attached to the main window (ShellView's sheet watch): 기록, a module's confirmation,
    /// and the alerts a screen keeps in its own state (공간 지도's "다시 계산할까요?"), which no store knows about.
    var mainWindowHasSheet = false

    /// Toolbar actions per module (ModuleToolbar.swift). The shell only ever draws the highlighted module's.
    private var toolbarSlots: [Module: [ModuleToolbarAction]] = [:]
    /// The highlighted module's toolbar offers an enabled rescan (⌘R's menu state reads this, not the slot itself: a
    /// screen republishes its actions on every table selection, and the main menu must not rebuild each time).
    private var rescanAvailable = false
    @ObservationIgnored private var launchTask: Task<Void, Never>?
    /// When this model was made: a deletion record older than this comes from an earlier process (InterruptedRuns).
    @ObservationIgnored private let createdAt = Date()
    @ObservationIgnored private var didRestoreSelection = false

    /// Every store disposes and uninstalls through the shell's wrappers (RunRecorder.swift): 기록 learns which module
    /// started a run and what a tool removed, and the shell hears when a run ends.
    public init(services: Services, mode: AppLaunch.Mode, defaults: UserDefaults = .standard) {
        let runs = RunObserverBox()
        var services = services
        services.disposal = RecordingDisposal(engine: services.disposal, log: services.deletionLog, shell: runs)
        services.uninstaller = RecordingUninstaller(engine: services.uninstaller, shell: runs)
        self.services = services
        self.mode = mode
        let exclusions = services.ignoreList
        automation = AutomationModel(defaults: defaults, loadExclusions: { try await exclusions.load() })
        updates = ReleaseStore(defaults: defaults, enabled: mode == .live)
        cleanup = CleanupStore(services: services, defaults: defaults)
        clutter = ClutterStore(services: services, defaults: defaults)
        spaceMap = SpaceMapStore(services: services, defaults: defaults)
        applications = ApplicationsStore(services: services, defaults: defaults)
        performance = PerformanceStore(services: services)
        checkup = CheckupStore(services: services, cleanup: cleanup, clutter: clutter, applications: applications, performance: performance)
        ignoreList = IgnoreListStore(services: services)
        history = HistoryStore(services: services, defaults: defaults)
        security = SecurityStore(service: services.security)
        assistant = AssistantStore(advisor: services.advisor, keys: services.assistantKeys, defaults: defaults)
        settings = SettingsStore(services: services, defaults: defaults, cleanup: cleanup, clutter: clutter,
                                 applications: applications)
        menuBar = MenuBarStore(vitals: services.vitals, devices: services.connectedDevices)
        alerts = AlertsStore(services: services, settings: settings)
        helper = HelperStore(services: services)
        selfRemoval = SelfRemovalStore(services: services)
        alerts.onActivation = { [weak self] kind in self?.openNotice(kind) }
        history.onTrashChanged = { [weak self] in self?.trashDidChange() }
        if mode == .live {
            let sample: () async -> ByteCount? = { [weak self] in await self?.sampleStartupDisk() }
            cleanup.sampleFree = sample
            checkup.sampleFree = sample
            cleanup.didMeasure = { [weak history] in history?.observeSpace($0, $1) }
            checkup.didMeasure = cleanup.didMeasure
        }
        if mode == .live && !EngineEnvironment.isRunningTests {
            automation.installRecovery(at: AppPaths.supportDirectory.appending(path: "automation-undo.json"))
        }
        automation.deletionLog = services.deletionLog
        automation.onTrashChanged = { [weak self] in self?.trashDidChange() }
        automation.canStart = { [weak self] in
            guard let self, self.mode == .live else { return false }
            return !self.moduleRunning && self.scanningModule == nil && !self.mainWindowHasSheet && !self.showHistory
        }
        automation.onBusy = { [weak self] busy in self?.automationBusy = busy }
        runs.observer = self
    }

    // MARK: Runs (RunRecorder)

    /// The Trash just changed under a reading that may be up to 5 minutes old (a run moved items there or emptied it, a
    /// Put Back took one out): size it again now, so the menu bar's Trash well and 설정 › 알림's 지금 값 agree with what
    /// the done screen just said (§12.2). Opening the menu bar window keeps the 5-minute throttle.
    func trashDidChange() {
        Task { await alerts.trashChanged() }
    }

    // MARK: Notices

    /// A tapped notice: 휴지통 크기 opens 정리 on the Trash, 여유 공간 opens 점검; the main window comes forward. A sheet up
    /// there holds the module where it is (as the menu bar's actions do).
    func openNotice(_ kind: UserNoticeKind) {
        switch kind {
        case .trashSize: showTrashReview()
        case .lowDiskSpace: if !isShowingSheet { select(.checkup) }
        }
        mainWindowRequest += 1
    }

    /// 정리, with the review on its Trash category when the scan has results (nothing is selected or deleted).
    func showTrashReview() {
        guard !isShowingSheet else { return }
        select(.cleanup)
        if cleanup.phase == .results || cleanup.phase == .done {
            cleanup.reviewRemaining(category: Self.trashCategoryID)
        }
    }

    /// The user's Trash in the junk catalog.
    static let trashCategoryID = "userTrash"

    public convenience init() {
        let mode = AppLaunch.mode()
        self.init(services: AppLaunch.makeServices(mode: mode), mode: mode)
    }

    public var windowTitle: String {
        if showAutomation { return L("Glint · 자동화", "Glint · Automation") }
        let focused = clutter.lastScanFocused && (selectedModule == .clutter && clutter.phase != .idle ||
            selectedModule == .checkup && checkup.phase != .idle)
        return "Glint · \(selectedModule.plainTitle)" + (focused ? L(" · 빠른 검사", " · Quick scan") : "")
    }

    // MARK: Module stages

    /// What a module's screen is doing, in the shell's terms (each store has its own phase enum).
    enum Stage: Equatable {
        case idle, scanning, results, running, done
    }

    func stage(of module: Module) -> Stage {
        switch module {
        case .checkup:
            switch checkup.phase {
            case .idle: .idle
            case .scanning: .scanning
            case .results: .results
            case .running: .running
            case .done: .done
            }
        case .cleanup:
            switch cleanup.phase {
            case .idle: .idle
            case .scanning: .scanning
            case .results: .results
            case .cleaning: .running
            case .done: .done
            }
        case .clutter:
            switch clutter.phase {
            case .idle: .idle
            case .scanning: .scanning
            case .results: .results
            case .removing: .running
            case .done: .done
            }
        case .spaceMap:
            switch spaceMap.phase {
            case .idle: .idle
            case .scanning: .scanning
            case .map: .results
            case .removing: .running
            case .done: .done
            }
        case .applications:
            switch applications.phase {
            case .idle: .idle
            case .scanning: .scanning
            case .browsing: .results
            case .removing: .running
            case .done: .done
            }
        case .performance:
            switch performance.phase {
            case .idle: .idle
            case .scanning: .scanning
            case .results: .results
            case .running: .running
            case .done: .done
            }
        }
    }

    /// Hero screens (idle, scanning, done) show the vivid aurora; data screens the calm wash (DESIGN.md §2).
    var backdropIntensity: GlintBackdropIntensity {
        switch stage(of: selectedModule) {
        case .idle, .scanning, .done: .vivid
        case .results, .running: .calm
        }
    }

    /// The module's own scan: the backdrop drifts only behind the screen whose scan is running (DESIGN.md §7: idle
    /// screens are still, even while another module scans in the background).
    func isScanning(_ module: Module) -> Bool { stage(of: module) == .scanning }

    /// Any module scanning.
    public var isScanning: Bool { Module.allCases.contains { isScanning($0) } }

    /// The module whose scan is running, if any.
    var scanningModule: Module? { Module.allCases.first { isScanning($0) } }

    /// A module that is scanning or running, as the menu bar's busy title names it.
    struct Busy: Equatable {
        var module: Module
        /// A run (it cannot stop half way), not a scan.
        var isRunning: Bool
    }

    /// What holds a checkup back: any module scanning or running, a run first (it cannot stop half way). The checkup
    /// restarts 정리's and 잡동사니's stores, whose one task is also their disposal, so starting it during their run
    /// would cut the batch short; it waits for any scan as well, like the menu bar's 점검 시작 always has.
    var checkupBlocker: Busy? {
        if automationBusy { return Busy(module: .cleanup, isRunning: true) }
        if let running = Module.allCases.first(where: { stage(of: $0) == .running }) {
            return Busy(module: running, isRunning: true)
        }
        return scanningModule.map { Busy(module: $0, isRunning: false) }
    }

    /// Another module's work keeps this module's scan from starting (its own scan or run is the stage's business):
    /// 점검 waits for every module (`checkupBlocker`), and 정리 and 잡동사니 wait while the checkup that drives their
    /// stores scans or runs (a rescan there would replace what the checkup is reading, or the report of its run).
    func scanBlocked(_ module: Module) -> Bool {
        switch module {
        case .checkup: return checkupBlocker != nil
        case .cleanup, .clutter: return [.scanning, .running].contains(stage(of: .checkup))
        case .applications, .spaceMap, .performance: return false
        }
    }

    /// A sheet is up on the main window: 기록, the highlighted module's confirmation (its plan, the Disk Map review), or
    /// any other sheet or alert attached to the window (`mainWindowHasSheet`). Module switches and ⌘R wait for it
    /// (⌘1–⌘6, the menu bar's 점검 시작), so the screen never changes behind a sheet. Only the highlighted module's
    /// store sheet counts: no other module's screen exists to present one.
    public var isShowingSheet: Bool {
        if updates.showGuide || showHistory || utilityPanel != nil || mainWindowHasSheet { return true }
        return switch selectedModule {
        case .checkup: checkup.pendingPlan != nil
        case .cleanup: cleanup.pending != nil
        case .applications: applications.pending != nil
        case .clutter: clutter.pending != nil
        case .spaceMap: spaceMap.review != nil
        case .performance: performance.pending != nil
        }
    }

    /// What the sidebar footer and the menu bar window can say about the start-up disk.
    enum DiskStatus: Equatable {
        /// The volumes have not been read yet.
        case loading
        case ready(name: String, usage: VolumeUsage)
        /// Read, but no usage came back (no start-up volume, or its capacity could not be read).
        case unavailable(name: String)
    }

    var diskStatus: DiskStatus {
        if let disk = startupDisk, let usage = disk.usage { return .ready(name: disk.name, usage: usage) }
        return hasRegisteredVolumes ? .unavailable(name: startupDisk?.name ?? L("시동 디스크", "Startup disk")) : .loading
    }

    /// Sidebar badge: the module's reclaimable bytes once it has results (성능: rows worth a look).
    public func badge(for module: Module) -> String? {
        if module == .performance {
            let count = performance.attentionCount
            return count > 0 ? L("\(count)개", "\(count)") : nil
        }
        let bytes: ByteCount? = switch module {
        case .checkup:
            // The included areas' selections: the results hero, the 실행 pill and the projection read the same number
            // (§12.2), so excluding a tile or picking 잡동사니 moves all four together. The done screen shows what the
            // run freed, not what is left, so no badge there (as 정리).
            checkup.phase == .results ? checkup.runnableBytes : nil
        case .cleanup:
            // The results tiles include and exclude by selection, so the badge follows the selection everywhere in
            // results (it agrees with the results hero and the review header, §12.2).
            cleanup.phase == .results ? cleanup.selectedBytes : nil
        case .clutter: clutter.result.map(\.foundBytes)
        case .applications: applications.overview?.isComplete == true ? applications.reclaimableBytes : nil
        default: nil
        }
        guard let bytes, bytes > 0 else { return nil }
        let parts = ByteCountText.split(bytes)
        return "\(parts.value) \(parts.unit)"
    }

    /// How the highlighted module's scan ended, read from its store at the moment the shell sees the change.
    enum ScanEnd: Equatable {
        case finished
        /// 중지 cut it short (what it found so far, or the previous map, is on screen; or the screen went back to idle).
        case stopped
        /// It ended without a result and the store does not say why (잡동사니: a stop or a stream that failed).
        case noResult
        /// It could not run; the reason is the screen's own words.
        case failed(reason: String)
        /// It ran to the end but could not read everything (앱: the catalog failed part way, and the browse screen
        /// shows what was listed under a warning); the reason is the screen's own words.
        case incomplete(reason: String)
    }

    /// The 앱 browse screen's warning when the catalog could not be read to the end (AppsBrowseView).
    static let appsCatalogFailure = L("앱 목록을 끝까지 읽지 못했어요", "Couldn’t read the full app list")

    func scanEnd(of module: Module) -> ScanEnd {
        switch module {
        case .spaceMap:
            if let f = spaceMap.failure { return .failed(reason: SpaceMapText.scanFailure(f)) }
            // A map computed after this scan started is this scan's; otherwise the map on screen (if any) is the old one.
            if let scanned = spaceMap.scannedAt, let started = spaceMap.scanStartedAt, scanned >= started { return .finished }
            return .stopped
        case .cleanup:
            // A finished scan reports every enabled category (each one ends with categoryFinished before `finished`).
            let categories = cleanup.enabledCategories
            return !categories.isEmpty && categories.allSatisfy { cleanup.results[$0.id] != nil } ? .finished : .stopped
        case .clutter:
            return clutter.result != nil ? .finished : .noResult
        case .applications:
            // A catalog that failed part way still browses what was listed, under a warning: never "마쳤어요".
            let a = applications
            if a.failure != nil { return .incomplete(reason: Self.appsCatalogFailure) }
            // The stream's end always marks the catalog finished; a stop before it, or before the last overview, does not.
            return a.catalogFinished && (a.overview?.isComplete ?? true) ? .finished : .stopped
        case .checkup:
            return checkup.phase == .idle || checkup.tiles.contains { $0.state == .stopped } ? .stopped : .finished
        case .performance:
            // Neither store fails a scan out to idle: back there means 중지 came before anything was found.
            return performance.phase == .idle || performance.scanStopped ? .stopped : .finished
        }
    }

    /// What VoiceOver hears when the highlighted module's scan or run ends (the screen changes without focus moving,
    /// DESIGN.md §9). One owner per event: 점검 and 성능 announce their own scan results and runs, 정리 its run (their
    /// lines carry the amounts and the stopped wording), so the shell stays silent there and speaks for the rest.
    /// nil for every other change, including a module switch and a start.
    static func announcement(module: Module, from old: Stage, to new: Stage, badge: String?,
                             scanEnd: ScanEnd = .finished) -> String? {
        guard old != new else { return nil }
        let title = module.plainTitle
        switch (old, new) {
        case (.scanning, .results):
            guard !module.announcesOwnScanResults else { return nil }
            let found: String? = badge.map { module == .performance ? L("살펴볼 항목 \($0)", "\($0) to review") : L("\($0) 찾음", "\($0) found") }
            return switch scanEnd {
            case .finished: [L("\(title) 스캔을 마쳤어요", "\(title) scan complete"), found].compactMap { $0 }.joined(separator: " · ")
            case .stopped, .noResult: [L("\(title) 스캔을 멈췄어요", "\(title) scan stopped"), found].compactMap { $0 }.joined(separator: " · ")
            case .failed(let reason): L("\(title) 스캔을 하지 못했어요 · \(reason)", "\(title) scan failed · \(reason)")
            case .incomplete(let reason):
                [L("\(title) 스캔이 일부만 끝났어요", "\(title) scan partially complete"), reason, found].compactMap { $0 }.joined(separator: " · ")
            }
        case (.scanning, .idle):
            // Back on the idle screen without results: say why, so a failed scan is not silence.
            return switch scanEnd {
            case .failed(let reason), .incomplete(let reason): L("\(title) 스캔을 하지 못했어요 · \(reason)", "\(title) scan failed · \(reason)")
            case .stopped: L("\(title) 스캔을 멈췄어요", "\(title) scan stopped")
            case .finished, .noResult: L("\(title) 스캔이 결과 없이 끝났어요", "\(title) scan finished without results")
            }
        case (.running, .done):
            return module.announcesOwnRunEnd ? nil : L("\(title) 작업을 마쳤어요", "\(title) complete")
        default:
            return nil
        }
    }

    // MARK: Toolbar slot

    /// The highlighted module's toolbar actions as its screen published them (ModuleToolbar.swift). Screens write
    /// through `setToolbarActions(_:for:)`, naming their module.
    var toolbarActions: [ModuleToolbarAction] { toolbarSlots[selectedModule] ?? [] }

    /// What the shell draws ahead of [기록][설정]: the published actions, with the rescan held off while another module's
    /// work blocks this module's scan (`scanBlocked`): 점검's 다시 스캔 during 정리's run would cancel that run's
    /// batch, the same press ⌘R waits on.
    var shownToolbarActions: [ModuleToolbarAction] {
        let actions = toolbarActions
        guard scanBlocked(selectedModule) else { return actions }
        return actions.map { action in
            guard action.symbol == Self.rescanSymbol, action.isEnabled else { return action }
            var held = action
            held.isEnabled = false
            held.help = Self.rescanBlockedHelp
            return held
        }
    }

    /// The held rescan's tooltip.
    static let rescanBlockedHelp = L("다른 스캔이나 정리가 끝나면 다시 스캔할 수 있어요", "Wait for the current scan or cleanup to finish before scanning again.")

    /// Writes one module's actions. Only the highlighted module's screen exists to write, so a write that names another
    /// module comes from a screen that is leaving (a late onChange or Task during the switch transition, its
    /// onDisappear): its actions are dropped, never stored for a later visit and never shown in the new module's slot.
    func setToolbarActions(_ actions: [ModuleToolbarAction], for module: Module) {
        guard module == selectedModule else {
            toolbarSlots[module] = nil
            return
        }
        toolbarSlots[module] = actions.isEmpty ? nil : actions
        updateRescanAvailability()
    }

    /// The module just left keeps nothing: its screen publishes again when it comes back.
    private func moduleDidChange(from old: Module) {
        toolbarSlots[old] = nil
        updateRescanAvailability()
    }

    private func updateRescanAvailability() {
        let available = rescanAction != nil
        if available != rescanAvailable { rescanAvailable = available }
    }

    /// The highlighted module's enabled rescan toolbar action (다시 스캔, 다시 계산).
    private var rescanAction: (() -> Void)? {
        toolbarActions.first { $0.symbol == Self.rescanSymbol && $0.isEnabled }?.action
    }

    // MARK: Commands

    public var canOpenUtility: Bool {
        !automationBusy && !isShowingSheet && !checkup.isPlanning && !cleanup.isPlanning && !clutter.isPlanning
            && !applications.isPlanning && !performance.isPlanning
    }

    public func openUtility(_ panel: UtilityPanel) {
        guard canOpenUtility else { return }
        utilityDestination = nil
        utilityPanel = panel
    }

    func utilityDidDismiss() {
        assistant.cancel()
        guard let destination = utilityDestination else { return }
        utilityDestination = nil
        switch destination {
        case .module(let module): select(module)
        case .history: showHistory = true
        case .security, .assistant: break
        }
    }

    var cleanupDigest: CleanupDigest {
        CleanupDigest(categories: cleanup.results.values.filter { !$0.items.isEmpty }.sorted { $0.id < $1.id }.map {
            CleanupDigest.Category(name: CleanupCopy.categoryTitle($0.id), count: $0.items.count, bytes: $0.totalBytes)
        })
    }

    /// ⌘R 스캔 (DESIGN.md §10.2): what the highlighted module's own scan control does right now, so the shortcut never
    /// does more than a click would. The hero on the idle screen (and from the done screen, a new scan as the hero would
    /// start it), the toolbar's 다시 스캔 / 다시 계산 on results (공간 지도 asks first when something is selected).
    /// nil while it scans or runs, while a sheet is up, while another module's work blocks it (`scanBlocked`: on every
    /// screen, results included, since 점검's rescan restarts the stores a running 정리 or 잡동사니 disposes through), and
    /// on screens that offer no rescan (a review, 잡동사니's results).
    var scanCommand: (() -> Void)? {
        guard canScan else { return nil }
        return stage(of: selectedModule) == .results ? rescanAction : heroScan(selectedModule)
    }

    /// Whether ⌘R does anything right now (the menu item's enabled state).
    var canScan: Bool {
        guard !showAutomation, !automationBusy, !isShowingSheet, !scanBlocked(selectedModule) else { return false }
        switch stage(of: selectedModule) {
        case .scanning, .running: return false
        case .results: return rescanAvailable
        case .idle, .done: return heroScan(selectedModule) != nil
        }
    }

    /// The symbol every module's rescan toolbar action carries (다시 스캔, 다시 계산).
    static let rescanSymbol = "arrow.clockwise"

    private func heroScan(_ module: Module) -> (() -> Void)? {
        switch module {
        // Whether another module's work holds the scan back is `scanBlocked`, checked by `canScan` before this.
        case .checkup: return { [checkup] in checkup.scan() }
        case .cleanup: return { [cleanup] in cleanup.startScan() }
        case .applications: return { [applications] in applications.scan() }
        case .clutter: return { [clutter] in clutter.startScan() }
        case .spaceMap:
            // 지도 그리기 needs a place to draw (the hero is disabled without one).
            guard spaceMap.chosenTarget != nil else { return nil }
            return { [spaceMap] in spaceMap.startScan() }
        case .performance: return { [performance] in performance.startScan() }
        }
    }

    // MARK: Runs and the ignore list

    /// A run is moving or deleting files somewhere (it cannot stop half way): quitting waits for it. A Glint removal
    /// counts until its report arrives (the engine's own quit request comes after it).
    public var isRunningAnything: Bool { automationBusy || moduleRunning }

    private var moduleRunning: Bool {
        Module.allCases.contains { stage(of: $0) == .running } || selfRemoval.isRunning
    }

    /// Returns once no module is running (AppDelegate's applicationShouldTerminate waits on it).
    public func waitForRuns() async {
        while isRunningAnything {
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// The ignore list cannot be read. DisposalEngine refuses every plan meanwhile (it fails closed), so the shell
    /// disables the run pill of every module that disposes (`ShellBarState.current`) until 설정 › 무시 목록 resets it
    /// or the file is readable again.
    public var disposalLocked: Bool { ignoreList.unavailable != nil }

    // MARK: Launch

    /// `-GlintModule` or the window's stored module, applied once per process and only while nothing has chosen a
    /// module yet: reopening the window (the menu bar's 점검 시작 · Glint 열기) keeps the module the app is on, and a
    /// first appearance that a choice brought about (점검 시작, ⌘1–⌘6 before the window was open) keeps that choice.
    func restoreSelectionOnce(launch: Module?, stored: Module?) {
        guard !didRestoreSelection else { return }
        didRestoreSelection = true
        if let module = launch ?? stored { selectedModule = module }
    }

    /// Highlights a module asked for from outside the main window's own controls (the menu bar's 점검 시작, ⌘1–⌘6).
    /// It settles the selection: when the main window then appears for the first time, the stored or -GlintModule
    /// module does not override it (the checkup would otherwise scan behind another module). An explicit call, not a
    /// `selectedModule` observer, so a sidebar List echoing its binding at setup cannot cancel the restore.
    public func select(_ module: Module) {
        didRestoreSelection = true
        selectedModule = module
    }

    private var volumeWatch: Task<Void, Never>?

    /// Launch work every window waits for: permission probe, volume registration, last-scan summaries, the ignore
    /// list. Runs once per process; a later call (the window reopened) re-probes the permissions and re-reads the disk
    /// (files may have changed while the window was closed, so the sidebar footer must not show the old numbers).
    public func start() async {
        if launchTask != nil {
            await ensureStarted()
            await refreshPermissions()
            await refreshDisk()
            return
        }
        await ensureStarted()
    }

    /// The launch work if it has not run yet (the menu bar window may open before the main window); otherwise waits
    /// for it and returns.
    public func ensureStarted() async {
        if let launchTask {
            await launchTask.value
            return
        }
        let task = Task { await self.launch() }
        launchTask = task
        await task.value
    }

    private func launch() async {
        recoverInterruptedRuns()
        await refreshPermissions()
        await registerVolumes()
        checkup.loadLastScans()
        spaceMap.loadTargets()
        await ignoreList.load()
        if mode == .live { automation.start() }
        alerts.start()
        helper.start()
        if volumeWatch == nil {
            volumeWatch = Task { [weak self] in
                guard let self else { return }
                for await _ in services.volumes.changes() {
                    await registerVolumes()
                    spaceMap.loadTargets()
                }
            }
        }
    }

    /// A run an earlier process could not finish (a crash or a force quit between an item's staging rename and its
    /// Trash move): its staged items get their own names back (InterruptedRuns). Live data only, since fake data never
    /// touches the disk; not awaited, so no window waits for the log to be read. Records this process writes are never
    /// touched (`createdAt`), so a run started meanwhile is safe.
    private func recoverInterruptedRuns() {
        guard mode == .live else { return }
        let disposal = services.disposal, log = services.deletionLog, before = createdAt
        Task {
            await InterruptedRuns.recover(await disposal.reconcile(), before: before, log: log)
        }
    }

    /// Every module that may touch another volume (volume Trash, Disk Map) needs the policy to know the mounts.
    public func registerVolumes() async {
        let targets = await services.volumes.scanTargets()
        await services.rootResolver.updateVolumes(targets)
        startupDisk = targets.first { $0.isRootFileSystem } ?? targets.first
        hasRegisteredVolumes = true
    }

    /// After a cleanup: the footer and badges must change on the same screen (DESIGN.md §10.1). The footer animates
    /// the change itself (GlintDiskFooter), so this stays a plain assignment.
    public func refreshDisk() async { _ = await sampleStartupDisk() }

    private func sampleStartupDisk() async -> ByteCount? {
        guard var disk = startupDisk, disk.isRootFileSystem,
              let usage = try? await services.volumes.usage(for: disk.url),
              startupDisk?.url == disk.url else { return nil }
        disk.usage = usage
        startupDisk = disk
        return usage.free
    }

    @ObservationIgnored private var permissionRequest = 0

    /// Discard an older result if another window requested a fresh check.
    public func refreshPermissions() async {
        permissionRequest &+= 1
        let request = permissionRequest
        let result = await services.permissions.fullDiskAccess()
        guard request == permissionRequest else { return }
        fullDiskAccess = result
    }
}

extension AppModel: RunObserving {
    /// 점검 runs its areas through 정리's and 잡동사니's stores: a plan of the checkup running now is the checkup's.
    func origin(of plan: DisposalPlan) -> Module? {
        guard checkup.phase == .running, let active = checkup.activePlan else { return nil }
        return [active.cleanup?.runID, active.clutter?.runID].contains(plan.runID) ? .checkup : nil
    }

    func runDidFinish(changedFiles: Bool) {
        if changedFiles { trashDidChange() }
    }
}

/// Who says a scan or a run ended (one owner per event, so VoiceOver never hears two lines and a trackpad never taps
/// twice). These screens post their own lines and taps on the same phase change; the shell covers the rest.
extension Module {
    /// The screen announces its own scan results (점검: "스캔을 멈췄어요" on a stop; 성능: the review's counts).
    var announcesOwnScanResults: Bool { self == .checkup || self == .performance }
    /// The screen announces its own finished run (점검, 성능, and 정리's "정리 완료, … 확보했어요").
    var announcesOwnRunEnd: Bool { self == .checkup || self == .performance || self == .cleanup }
    /// The screen taps a Force Touch trackpad itself when its run ends (정리, 앱, 성능).
    var tapsOwnRunEnd: Bool { self == .cleanup || self == .applications || self == .performance }
    /// Its run disposes files (through DisposalEngine, which needs the ignore list); 성능's run changes settings.
    var disposes: Bool { self != .performance }
}
