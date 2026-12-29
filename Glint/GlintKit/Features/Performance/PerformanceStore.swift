import Foundation
import GlintCore
import Observation

/// 성능 (Performance): maintenance tasks, login / background items and the heavy processes in one scan, one review,
/// one confirmed run. idle → scanning (three stages: 유지관리 작업, 로그인 항목, 무거운 프로세스) → results → running → done.
///
/// The heavy processes are information, not work to do: they never count toward `attentionCount`. A checked app is
/// quit politely (`quit(bundle:timeout:)`), a checked helper gets SIGTERM; a force quit happens only when the sheet's
/// "강제 종료" box is on, and only for an app that did not quit in time.
///
/// Nothing is ever preselected: a snapshot is backup data and a login item is someone's choice, so the user checks
/// each row and picks its action (끄기 / 켜기 / 제거). A row the deny list protects (Apple, security, VPN, MDM), a
/// system-scope plist (v2 helper) or a System Settings item (SMAppService, classic) shows its state and a badge but
/// cannot be checked. Every number a screen shows is a property here (DESIGN.md §12.2).
@Observable
public final class PerformanceStore {
    public enum Phase: Equatable { case idle, scanning, results, running, done }

    /// One scanning stage = one ring arc = one `ScanStageRow`.
    public enum Stage: String, CaseIterable, Identifiable, Sendable {
        case maintenance, loginItems, processes
        public var id: String { rawValue }
    }

    public enum StageState: Equatable {
        case waiting
        case active
        case done(count: Int)
        case failed(String)
    }

    /// One group of a running plan = one arc of the running ring = one row of its list, in the order the run takes
    /// them (the snapshot deletions, then the login-item steps).
    public enum RunGroup: String, CaseIterable, Identifiable, Sendable {
        case snapshots, tasks, loginItems, processes
        public var id: String { rawValue }
    }

    /// The heavy-process part of a plan: the checked rows still running at the dry run, split by how they end.
    public struct ProcessPlan: Equatable, Sendable {
        /// One per bundle: quit politely, force quit only with the sheet's box on.
        public var apps: [ProcessLoad] = []
        /// SIGTERM by pid (same user only; the controller checks again).
        public var helpers: [ProcessLoad] = []
        /// Gone (or their pid reused) by the dry run, or protected: never touched.
        public var refused: [ProcessLoad] = []

        public var isEmpty: Bool { apps.isEmpty && helpers.isEmpty }
        public var stepCount: Int { apps.count + helpers.count }
    }

    /// How one checked process ended.
    public enum ProcessOutcome: String, Equatable, Sendable {
        case quit, forceQuit, signalled, vanished, timedOut, refused
        public var isDone: Bool { self == .quit || self == .forceQuit || self == .signalled }
    }

    public struct ProcessResult: Identifiable, Equatable, Sendable {
        public var process: ProcessLoad
        public var outcome: ProcessOutcome
        public var id: Int32 { process.pid }
    }

    /// The review's login-item sections, in screen order (LoginItem.kindOrder).
    public struct Section: Identifiable, Equatable {
        public var id: LoginItemKind
        public var items: [LoginItem]
        public var actionableCount: Int
        public var checkedCount: Int
    }

    /// What a whole maintenance task's row ends in (DNS, Spotlight, purgeable space): a checkbox, the helper link, or why
    /// there is nothing to check.
    public enum TaskTail: Equatable, Sendable {
        case selectable, needsHelper, reportOnly, nothingToDo, failed
    }

    /// What the confirmation sheet shows: the two engine plans and their per-kind counts.
    public struct Plan: Identifiable, Equatable {
        public var id: UUID
        public var maintenance: MaintenancePlan?
        public var loginItems: LoginItemsPlan?
        public var snapshotCount: Int
        /// The whole maintenance tasks the plan runs (DNS, Spotlight, purgeable space), in run order.
        public var tasks: [MaintenanceTaskID] = []
        public var disableCount: Int
        public var enableCount: Int
        public var trashCount: Int        // user-agent plists to the Trash
        public var unregisterCount: Int   // classic login items
        /// Refused while planning (deny list, ignore list, safety policy, snapshot gone): never touched.
        public var refusedItems: [RefusedLoginItem]
        public var refusedSnapshots: [MaintenanceRefusal]
        public var processes: ProcessPlan?
        /// The sheet's "강제 종료" box: an app that does not quit within the timeout is force quit. Off by default.
        public var forceQuitUnresponsive = false
        /// A plan built by "다시 시도" on the done screen: its results replace the rows they retry in the report.
        public var isRetry = false

        public var appQuitCount: Int { processes?.apps.count ?? 0 }
        public var helperCount: Int { processes?.helpers.count ?? 0 }
        public var processStepCount: Int { appQuitCount + helperCount }
        public var loginItemStepCount: Int { disableCount + enableCount + trashCount + unregisterCount }
        public var taskCount: Int { tasks.count }
        public var stepCount: Int { snapshotCount + taskCount + loginItemStepCount + processStepCount }
        /// The purgeable-space step's estimate (what macOS is asked to free), if the plan has one.
        public var purgeableEstimate: ByteCount? {
            maintenance?.steps.first { $0.task == .purgeableSpace }?.estimatedBytes
        }
        public var isEmpty: Bool { stepCount == 0 }
        public var refusedProcesses: [ProcessLoad] { processes?.refused ?? [] }
        public var refusedCount: Int { refusedItems.count + refusedSnapshots.count + refusedProcesses.count }
    }

    /// What "적용" plans, as one copy taken at a single moment: the snapshot dates opted into and the checked rows with
    /// their actions. Both engines plan from the same copy, so a sheet never mixes two moments of the review.
    public struct Selection: Equatable, Sendable {
        public var snapshots: Set<String>
        public var chosen: [LoginItem.ID: LoginItemAction]
        public var processes: Set<Int32> = []
        public var tasks: Set<MaintenanceTaskID> = []
        public var isEmpty: Bool { snapshots.isEmpty && chosen.isEmpty && processes.isEmpty && tasks.isEmpty }
    }

    /// The done screen: one row per step that ran, failures named with their reason.
    public struct Report: Equatable {
        public var maintenance: [MaintenanceStepResult]
        public var items: [LoginItemResult]
        public var processes: [ProcessResult] = []
        public var duration: TimeInterval
        public var finishedAt: Date

        public var doneCount: Int {
            maintenance.filter { $0.outcome == .done }.count + items.filter { $0.outcome == .done }.count
                + processes.filter(\.outcome.isDone).count
        }
        public var notDoneCount: Int { maintenance.count + items.count + processes.count - doneCount }
        /// Rows "다시 시도" can plan again: snapshots and login items. A process that did not quit is not retried here
        /// (a quit that timed out is the user's call in Activity Monitor), so it never counts toward "모두 다시 시도".
        public var retryableCount: Int { failedItems.count + failedSteps.count }
        public var quitAppCount: Int { processes.filter { $0.process.isApp && $0.outcome.isDone }.count }
        public var forceQuitCount: Int { processes.filter { $0.outcome == .forceQuit }.count }
        public var signalledHelperCount: Int { processes.filter { $0.outcome == .signalled }.count }
        public var timedOutCount: Int { processes.filter { $0.outcome == .timedOut }.count }
        public var trashedCount: Int { items.filter { $0.outcome == .done && $0.disposal != nil }.count }
        /// The whole maintenance tasks of the run (DNS, Spotlight, purgeable space), in run order.
        public var taskResults: [MaintenanceStepResult] { maintenance.filter { $0.step.task.isWholeTask } }
        public var doneTaskCount: Int { taskResults.filter { $0.outcome == .done }.count }
        /// Measured, not estimated: what the purgeable-space step really freed (available after minus before).
        public var freedBytes: ByteCount { taskResults.filter { $0.outcome == .done }.reduce(0) { $0 + $1.freedBytes } }
        public var disabledCount: Int { items.filter { $0.outcome == .done && $0.step.action == .disable }.count }
        public var enabledCount: Int { items.filter { $0.outcome == .done && $0.step.action == .enable }.count }
        public var unregisteredCount: Int { items.filter { $0.outcome == .done && $0.step.item.kind == .classicLoginItem }.count }
        public var snapshotCount: Int { maintenance.filter { $0.outcome == .done && $0.step.task == .localSnapshots }.count }
        public var restoredCount: Int { items.filter(\.jobRestored).count }
        public var failedItems: [LoginItemResult] { items.filter { $0.outcome != .done } }
        public var failedSteps: [MaintenanceStepResult] { maintenance.filter { $0.outcome != .done } }

        /// This report with the rows of a retry run replaced by their new outcome (the list keeps its order).
        func merging(_ retry: Report) -> Report {
            var maintenance = maintenance
            for r in retry.maintenance {
                if let i = maintenance.firstIndex(where: { $0.step.id == r.step.id }) { maintenance[i] = r } else { maintenance.append(r) }
            }
            var items = items
            for r in retry.items {
                if let i = items.firstIndex(where: { $0.step.id == r.step.id }) { items[i] = r } else { items.append(r) }
            }
            var processes = processes
            for r in retry.processes {
                if let i = processes.firstIndex(where: { $0.id == r.id }) { processes[i] = r } else { processes.append(r) }
            }
            return Report(maintenance: maintenance, items: items, processes: processes, duration: duration + retry.duration,
                          finishedAt: retry.finishedAt)
        }
    }

    /// What the idle screen remembers of the last scan in this session ("지난번 살펴본 결과").
    public struct ScanSummary: Equatable {
        public var scannedAt: Date
        public var itemCount: Int
        public var actionableCount: Int
        public var snapshotCount: Int
        /// Steps the last run after that scan finished (nil when nothing ran).
        public var appliedCount: Int?
    }

    // MARK: State

    public private(set) var phase: Phase = .idle
    public private(set) var stageStates: [Stage: StageState] = [:]
    public private(set) var scannedAt: Date?
    public private(set) var scanDuration: TimeInterval?
    /// When the current scan started (the bar's elapsed time reads it); nil before the first scan and after 완료.
    public private(set) var scanStartedAt: Date?
    /// 중지 cut the scan short before the login items came back: the review shows what was found up to then, and
    /// says so (VoiceOver announcement, the login-items panel's empty state).
    public private(set) var scanStopped = false
    public private(set) var maintenance: MaintenanceScan?
    public private(set) var loginItems: LoginItemsScan?
    /// The heavy-process scan (every visible process; `processes` is the part worth showing).
    public private(set) var processScan: ProcessScan?
    /// Checked heavy processes, by pid.
    public private(set) var chosenProcesses: Set<Int32> = []
    /// Snapshot dates the user opted into.
    public private(set) var selectedSnapshots: Set<String> = []
    /// Whole maintenance tasks the user opted into (never preselected).
    public private(set) var chosenTasks: Set<MaintenanceTaskID> = []
    /// The privileged helper as the last scan read it (the system-scope rows and the admin tasks follow it).
    public private(set) var helperStatus: HelperStatus = .notRegistered
    /// Checked login items and the action each will get.
    public private(set) var chosen: [LoginItem.ID: LoginItemAction] = [:]
    /// Rows the ignore list covers (their plist or their owner app), as the scan read the list: shown with a
    /// "무시 목록" badge and never checkable, so the sheet is not the first place that says so. The engine's dry run
    /// still checks the list again (the backstop for a rule added after the scan).
    public private(set) var ignoredItemIDs: Set<LoginItem.ID> = []
    /// A search that hides the highlighted row takes the highlight with it: the Table's keyboard row and the toolbar's
    /// Finder target are always a row on screen, and rows that come back after a search that matched nothing start at
    /// the top, never scrolled to an old highlight under the column header.
    public var searchText = "" {
        didSet {
            if let item = highlightedItem, !visibleItems(of: item.kind).contains(where: { $0.id == item.id }) {
                highlightedItemID = nil
            }
        }
    }
    public var highlightedItemID: LoginItem.ID?
    public private(set) var activePlan: Plan?
    public private(set) var runStartedAt: Date?
    public private(set) var runCompleted = 0
    public private(set) var runTotal = 0
    /// Steps of the running plan per group, and how many of them have reported.
    public private(set) var runGroupTotals: [RunGroup: Int] = [:]
    public private(set) var runGroupCompleted: [RunGroup: Int] = [:]
    /// The group whose engine is running right now.
    public private(set) var runActiveGroup: RunGroup?
    public private(set) var currentStep: String?
    public private(set) var report: Report?
    public private(set) var failure: String?
    /// A dry run for the sheet is in flight ("적용" / "다시 시도" ignore taps until it lands).
    public private(set) var isPlanning = false
    public private(set) var lastSummary: ScanSummary?
    /// How long a finished scan or run keeps its closed ring on screen before the next phase replaces it (the last
    /// arc visibly fills, "다 찾았어요" reads). Zero by default (tests, headless use); the screen asks for 450 ms
    /// unless Reduce Motion is on (DESIGN.md §7: the final state at once).
    public var finishHold: Duration = .zero

    private let services: Services
    private var task: Task<Void, Never>?
    /// The dry run behind "적용" / "다시 시도". Kept so a rescan, 처음으로 or leaving the module can drop it: a plan made
    /// from choices a new scan has since replaced must never reach the sheet, even when the new scan is back on the
    /// review before it lands, and a plan must never open a sheet over another module or greet the user on return.
    private var planTask: Task<Void, Never>?

    public init(services: Services) {
        self.services = services
    }

    /// Waits for the running scan or run (tests, and screens that chain work after it).
    public func awaitTask() async { await task?.value }

    // MARK: Scan

    public func startScan() {
        task?.cancel()
        phase = .scanning
        failure = nil
        scanStopped = false
        report = nil
        activePlan = nil
        maintenance = nil
        loginItems = nil
        processScan = nil
        selectedSnapshots = []
        chosenTasks = []
        chosen = [:]
        chosenProcesses = []
        ignoredItemIDs = []
        highlightedItemID = nil
        abandonPlanning()
        stageStates = Dictionary(uniqueKeysWithValues: Stage.allCases.map { ($0, StageState.waiting) })
        stageStates[.maintenance] = .active   // the ring shows the first stage running before the task starts
        let started = Date()
        scanStartedAt = started
        scannedAt = nil
        scanDuration = nil
        task = Task { [weak self] in
            guard let self else { return }
            let helper = await services.privileged.status()
            let m = await services.maintenance.scan()
            guard !Task.isCancelled else { return }
            helperStatus = helper
            maintenance = m
            stageStates[.maintenance] = .done(count: m.runnableTasks.reduce(0) { $0 + max(1, $1.snapshots.count) })
            stageStates[.loginItems] = .active
            let l = await services.loginItems.scan()
            // A list that cannot be read marks nothing here: the dry run fails closed on it anyway.
            let ignore = try? await services.ignoreList.load()
            guard !Task.isCancelled else { return }
            ignoredItemIDs = ignore.map { Self.ignored(l.items, by: $0) } ?? []
            loginItems = l
            stageStates[.loginItems] = .done(count: l.items.count)
            stageStates[.processes] = .active
            let p = await services.processMonitor.scan(interval: PerformanceProcessRules.scanInterval)
            guard !Task.isCancelled else { return }
            processScan = p
            stageStates[.processes] = .done(count: processes.count)
            let end = Date()
            scannedAt = end
            scanDuration = end.timeIntervalSince(started)
            lastSummary = ScanSummary(scannedAt: end, itemCount: l.items.count, actionableCount: actionableItemCount,
                                      snapshotCount: m.task(.localSnapshots)?.snapshots.count ?? 0, appliedCount: nil)
            // The closed ring and "다 찾았어요" stay for a beat; 중지 in that beat lands on the same results.
            if finishHold > .zero {
                try? await Task.sleep(for: finishHold)
                guard !Task.isCancelled, phase == .scanning else { return }
            }
            phase = .results
        }
    }

    public func cancelScan() {
        guard phase == .scanning else { return }
        task?.cancel()
        task = nil
        if maintenance != nil || loginItems != nil {
            for stage in [Stage.loginItems, .processes] where stageStates[stage] == .active {
                stageStates[stage] = .failed(L("멈춤", "Stopped"))
                scanStopped = true
            }
            if scannedAt == nil { scannedAt = Date() }
            phase = .results
        } else {
            stageStates = [:]
            phase = .idle
        }
    }

    public func startOver() {
        task?.cancel()
        task = nil
        phase = .idle
        maintenance = nil
        loginItems = nil
        processScan = nil
        selectedSnapshots = []
        chosenTasks = []
        chosen = [:]
        chosenProcesses = []
        ignoredItemIDs = []
        activePlan = nil
        report = nil
        failure = nil
        scanStartedAt = nil
        scanStopped = false
        highlightedItemID = nil
        abandonPlanning()
        stageStates = [:]
        runGroupTotals = [:]
        runGroupCompleted = [:]
        runActiveGroup = nil
    }

    /// Arc fill of a stage, 0 or 1: the engines report no sub-progress, so a stage that is still looking fills nothing
    /// (the screen's ring draws it as an indeterminate arc, the comet looping it) and a finished one fills its arc.
    public func progress(of stage: Stage) -> Double {
        switch stageStates[stage] ?? .waiting {
        case .waiting, .active: 0
        case .done, .failed: 1
        }
    }

    public var scanFraction: Double {
        Stage.allCases.map(progress(of:)).reduce(0, +) / Double(Stage.allCases.count)
    }

    public var finishedStageCount: Int {
        Stage.allCases.filter { if case .done = stageStates[$0] { true } else { false } }.count
    }

    /// The stage being looked at right now, if any.
    public var activeStage: Stage? { Stage.allCases.first { stageStates[$0] == .active } }

    /// How long the scan has been looking at `now`, or how long it took once every stage is in (the closed-ring
    /// hold); nil outside the scanning phase.
    public func scanElapsed(now: Date) -> TimeInterval? {
        guard phase == .scanning, let start = scanStartedAt else { return nil }
        return scanDuration ?? max(now.timeIntervalSince(start), 0)
    }

    // MARK: Maintenance

    public var tasks: [MaintenanceTask] { maintenance?.tasks ?? [] }
    public var purgeable: PurgeableSpaceReport? { maintenance?.task(.purgeableSpace)?.purgeable }
    public var snapshots: [LocalSnapshot] { maintenance?.task(.localSnapshots)?.snapshots ?? [] }
    public var snapshotsTask: MaintenanceTask? { maintenance?.task(.localSnapshots) }
    /// Tasks still waiting for the administrator helper (DNS, Spotlight while it is not enabled).
    public var adminTasks: [MaintenanceTask] { tasks.filter { $0.availability == .needsAdministrator } }

    /// The whole-task rows (purgeable space, DNS, Spotlight), in MaintenanceTaskID order.
    public var wholeTasks: [MaintenanceTask] { tasks.filter { $0.id.isWholeTask } }

    public func tail(of task: MaintenanceTask) -> TaskTail {
        switch task.availability {
        case .ready: .selectable
        case .needsAdministrator: .needsHelper
        case .reportOnly: .reportOnly
        case .nothingToDo: .nothingToDo
        case .failed: .failed
        }
    }

    public func isChosen(_ task: MaintenanceTaskID) -> Bool { chosenTasks.contains(task) }

    /// Checks or unchecks a whole task; only a task that can run now can be checked.
    public func toggle(_ id: MaintenanceTaskID) {
        if chosenTasks.contains(id) {
            chosenTasks.remove(id)
        } else if id.isWholeTask, maintenance?.task(id)?.isRunnable == true {
            chosenTasks.insert(id)
        }
    }

    public var chosenTaskCount: Int { chosenTasks.count }

    public func isSelected(_ snapshot: LocalSnapshot) -> Bool { selectedSnapshots.contains(snapshot.id) }

    public func toggle(_ snapshot: LocalSnapshot) {
        guard snapshotsTask?.isRunnable == true else { return }
        if selectedSnapshots.contains(snapshot.id) { selectedSnapshots.remove(snapshot.id) } else { selectedSnapshots.insert(snapshot.id) }
    }

    public func selectAllSnapshots(_ on: Bool) {
        selectedSnapshots = on && snapshotsTask?.isRunnable == true ? Set(snapshots.map(\.id)) : []
    }

    public var selectedSnapshotCount: Int { selectedSnapshots.count }

    /// The review's choices right now (what a dry run started now would plan).
    public var selection: Selection {
        Selection(snapshots: selectedSnapshots, chosen: chosen, processes: chosenProcesses, tasks: chosenTasks)
    }

    // MARK: Heavy processes (information, never in attentionCount)

    /// The rows worth showing (PerformanceProcessRules.heavy), busiest first, protected ones included.
    public var processes: [ProcessLoad] { processScan.map { PerformanceProcessRules.heavy($0) } ?? [] }

    public func canSelect(_ process: ProcessLoad) -> Bool { PerformanceProcessRules.canSelect(process) }
    public func isChecked(_ process: ProcessLoad) -> Bool { chosenProcesses.contains(process.pid) }

    public func toggle(_ process: ProcessLoad) {
        if chosenProcesses.contains(process.pid) {
            chosenProcesses.remove(process.pid)
        } else if canSelect(process), processes.contains(where: { $0.pid == process.pid }) {
            chosenProcesses.insert(process.pid)
        }
    }

    public var checkedProcessCount: Int { chosenProcesses.count }
    public var protectedProcessCount: Int { processes.filter { !$0.isActionable }.count }

    // MARK: Login items

    public var items: [LoginItem] { loginItems?.items ?? [] }

    public func items(of kind: LoginItemKind) -> [LoginItem] { loginItems?.items(of: kind) ?? [] }

    /// What the search looks for: the field's text without its leading and trailing spaces.
    public var searchNeedle: String { searchText.trimmingCharacters(in: .whitespaces) }

    public var isSearching: Bool { !searchNeedle.isEmpty }

    /// Rows matching the search (name, label, program path), in display order.
    public func visibleItems(of kind: LoginItemKind) -> [LoginItem] {
        let rows = items(of: kind)
        guard isSearching else { return rows }
        let needle = searchNeedle
        return rows.filter {
            $0.name.localizedCaseInsensitiveContains(needle) || $0.label.localizedCaseInsensitiveContains(needle)
                || ($0.program?.localizedCaseInsensitiveContains(needle) ?? false)
        }
    }

    public var sections: [Section] {
        LoginItem.kindOrder.compactMap { kind in
            let rows = visibleItems(of: kind)
            guard !rows.isEmpty || !items(of: kind).isEmpty else { return nil }
            return Section(id: kind, items: rows, actionableCount: rows.filter(canSelect).count,
                           checkedCount: rows.filter { chosen[$0.id] != nil }.count)
        }
    }

    public func item(id: LoginItem.ID) -> LoginItem? { items.first { $0.id == id } }
    public var highlightedItem: LoginItem? { highlightedItemID.flatMap(item(id:)) }

    /// A row can be checked when it allows an action and the ignore list does not cover it.
    public func canSelect(_ item: LoginItem) -> Bool { !item.availableActions.isEmpty && !isIgnored(item) }
    public func isIgnored(_ item: LoginItem) -> Bool { ignoredItemIDs.contains(item.id) }

    /// The same test the login-items engine runs at the dry run: the normalized plist path, then the owner's bundle id.
    static func ignored(_ items: [LoginItem], by ignore: IgnoreMatcher) -> Set<LoginItem.ID> {
        Set(items.filter { item in
            if let plist = item.plistURL, ignore.isIgnored(path: EngineEnvironment.normalized(plist.path(percentEncoded: false))) {
                return true
            }
            return item.ownerBundleID.map { ignore.isIgnored(bundleID: $0) } ?? false
        }.map(\.id))
    }
    public func isChecked(_ item: LoginItem) -> Bool { chosen[item.id] != nil }
    public func action(for item: LoginItem) -> LoginItemAction? { chosen[item.id] }

    /// The action a freshly checked row gets: 끄기 for a loaded job, 켜기 for a stopped one, 제거 otherwise.
    public static func defaultAction(for item: LoginItem) -> LoginItemAction? {
        let actions = item.availableActions
        if actions.contains(.disable) { return .disable }
        if actions.contains(.enable) { return .enable }
        return actions.first
    }

    public func toggle(_ item: LoginItem) {
        if chosen[item.id] != nil {
            chosen[item.id] = nil
        } else if canSelect(item), let action = Self.defaultAction(for: item) {
            chosen[item.id] = action
        }
    }

    public func setChecked(_ item: LoginItem, _ on: Bool) {
        if on != isChecked(item) { toggle(item) }
    }

    /// Picks the action of a row (checks it when needed). Ignored for an action the row does not allow.
    public func setAction(_ item: LoginItem, _ action: LoginItemAction) {
        guard canSelect(item), item.allows(action) else { return }
        chosen[item.id] = action
    }

    public func clearSelection() {
        chosen = [:]
        selectedSnapshots = []
        chosenProcesses = []
        chosenTasks = []
    }

    public func highlight(_ item: LoginItem?) { highlightedItemID = item?.id }

    // MARK: Totals (the bar, the badge, the sheet: one source)

    public var checkedItemCount: Int { chosen.count }
    public var selectedCount: Int { chosen.count + selectedSnapshots.count + chosenProcesses.count + chosenTasks.count }
    public func count(_ action: LoginItemAction) -> Int { chosen.values.filter { $0 == action }.count }
    /// Rows the user can check (an ignored row is not one).
    public var actionableItemCount: Int { (loginItems?.actionableItems ?? []).filter { !isIgnored($0) }.count }
    public var protectedItemCount: Int { items.filter { $0.protection != nil }.count }
    public var systemSettingsItemCount: Int { items.filter { $0.kind.managedInSystemSettings }.count }
    public var systemScopeItemCount: Int { items.filter { $0.kind.isSystemScope }.count }

    /// User agents whose program is gone or whose plist is a placeholder.
    public var brokenItems: [LoginItem] {
        items(of: .userLaunchAgent).filter { $0.programExists == false || $0.isPlaceholder }
    }

    /// The broken agents the user can actually remove (a protected one stays, so it never counts as work to do).
    public var removableBrokenItems: [LoginItem] { brokenItems.filter { $0.allows(.remove) && !isIgnored($0) } }

    /// Removable broken agents not yet chosen for 제거: what "깨진 항목 선택" would still pick (the button shows only
    /// while there are some, and counts them).
    public var unpickedBrokenItems: [LoginItem] { removableBrokenItems.filter { chosen[$0.id] != .remove } }

    /// Removable broken agents the last run did not remove (the done screen keeps the scan's lists until a rescan).
    public var remainingBrokenItems: [LoginItem] {
        let removed = Set((report?.items ?? []).filter { $0.outcome == .done && $0.step.action == .remove }.map(\.step.id))
        return removableBrokenItems.filter { !removed.contains($0.id) }
    }

    /// Local snapshots the last run did not delete.
    public var remainingSnapshots: [LocalSnapshot] {
        let deleted = (report?.maintenance ?? []).filter { $0.outcome == .done }.compactMap(\.step.command)
        return snapshots.filter { !deleted.contains(.tmutilDeleteLocalSnapshot(date: $0.id)) }
    }

    /// The sidebar badge and the results hero once there are results: removable broken agents + local snapshots,
    /// minus what the last run already dealt with.
    public var attentionCount: Int {
        guard phase == .results || phase == .running || phase == .done else { return 0 }
        return remainingBrokenItems.count + remainingSnapshots.count
    }

    /// Checks every removable broken user agent for removal (the one "recommended" set; still the user's click).
    public func selectBrokenItems() {
        for item in removableBrokenItems { chosen[item.id] = .remove }
    }

    /// Items switched on (running or loaded), as scanned.
    public var switchedOnCount: Int { items.filter(Self.isSwitchedOn).count }

    /// The same count after the last run: every finished 끄기 / 제거 / 등록 해제 of a switched-on item takes one
    /// away, every finished 켜기 of a switched-off one adds one (done screen's before → after line, DESIGN.md §10.11).
    public var switchedOnAfterRun: Int? {
        guard let report else { return nil }
        var count = switchedOnCount
        for r in report.items where r.outcome == .done {
            let on = Self.isSwitchedOn(r.step.item)
            switch r.step.action {
            case .disable, .remove: if on { count -= 1 }
            case .enable: if !on { count += 1 }
            }
        }
        return max(count, 0)
    }

    private static func isSwitchedOn(_ item: LoginItem) -> Bool { item.state == .running || item.state == .loaded }

    // MARK: Plan → sheet → run

    /// The plan waiting in the confirmation sheet; the screen presents it, nothing changes until the user confirms.
    public var pending: Plan?

    /// "적용": the dry run first, into the sheet. Taps while a dry run is in flight are ignored. The review stays live
    /// meanwhile (only 적용 shows busy): a selection changed while the dry run works (a checkbox, an action, 선택 해제)
    /// is planned again, so the sheet always lists exactly what is chosen when it opens, never a snapshot unchecked
    /// while it planned (its deletion cannot be undone), and a selection emptied meanwhile opens no sheet.
    public func requestPlan() {
        guard selectedCount > 0, !isPlanning, pending == nil else { return }
        isPlanning = true
        let first = selection
        planTask = Task { [weak self] in
            guard let self else { return }
            var asked = first
            var latest = await plan(for: asked)
            while !Task.isCancelled, selection != asked, !selection.isEmpty {
                asked = selection
                latest = await plan(for: asked)
            }
            // A rescan, 처음으로 or a module switch dropped this dry run while it was in flight (and reset isPlanning).
            guard !Task.isCancelled else { return }
            isPlanning = false
            planTask = nil
            guard phase == .results, !selection.isEmpty else { return }
            pending = latest
        }
    }

    /// Drops the dry run in flight, if any, and the plan waiting for the sheet: the choices it was made from were
    /// replaced (a new scan, 처음으로), or the screen went away (another module) or gave the window to 기록. Nothing
    /// runs without a confirm, so nothing is lost; pressing 적용 / 다시 시도 again plans afresh.
    public func abandonPlanning() {
        planTask?.cancel()
        planTask = nil
        isPlanning = false
        pending = nil
    }

    /// The sheet's confirm: runs exactly the plan it showed.
    public func confirm(_ plan: Plan) {
        pending = nil
        run(plan)
    }

    /// Dry run for the confirmation sheet: both engines re-check what is chosen now.
    public func plan() async -> Plan { await plan(for: selection) }

    /// Dry run of `selection` (one copy of the review's choices): both engines plan from it, never from the live
    /// state, which may change while the first engine works.
    func plan(for selection: Selection) async -> Plan {
        var maintenancePlan: MaintenancePlan?
        if !selection.snapshots.isEmpty || !selection.tasks.isEmpty {
            maintenancePlan = await services.maintenance.plan(MaintenanceSelection(snapshotDates: selection.snapshots.sorted(),
                                                                                   tasks: selection.tasks))
        }
        var itemsPlan: LoginItemsPlan?
        let requests = items.compactMap { item in selection.chosen[item.id].map { LoginItemRequest(item: item, action: $0) } }
        if !requests.isEmpty {
            itemsPlan = await services.loginItems.plan(requests)
        }
        var processPlan: ProcessPlan?
        let picked = processes.filter { selection.processes.contains($0.pid) }
        if !picked.isEmpty {
            // A fresh scan: a process that ended since the review (or whose pid now runs another program) is refused.
            let current = await services.processMonitor.scan(interval: PerformanceProcessRules.scanInterval)
            processPlan = PerformanceProcessRules.plan(chosen: picked, current: current)
        }
        return Self.makePlan(maintenance: maintenancePlan, loginItems: itemsPlan, processes: processPlan)
    }

    static func makePlan(maintenance: MaintenancePlan?, loginItems: LoginItemsPlan?, processes: ProcessPlan? = nil) -> Plan {
        let steps = loginItems?.steps ?? []
        let maintenanceSteps = maintenance?.steps ?? []
        return Plan(id: loginItems?.runID ?? maintenance?.runID ?? UUID(),
                    maintenance: maintenance, loginItems: loginItems,
                    snapshotCount: maintenanceSteps.filter { $0.task == .localSnapshots }.count,
                    tasks: maintenanceSteps.filter { $0.task.isWholeTask }.map(\.task),
                    disableCount: steps.filter { $0.action == .disable }.count,
                    enableCount: steps.filter { $0.action == .enable }.count,
                    trashCount: steps.filter(\.movesPlistToTrash).count,
                    unregisterCount: steps.filter { $0.action == .remove && $0.item.kind == .classicLoginItem }.count,
                    refusedItems: loginItems?.refused ?? [], refusedSnapshots: maintenance?.refused ?? [],
                    processes: processes)
    }

    /// The done screen's "다시 시도": a fresh dry run of the rows that did not finish (all of them, or the one row
    /// `stepID` names), into the same confirmation sheet. Its run replaces those rows of the report.
    public func requestRetry(_ stepID: String? = nil) {
        guard phase == .done, let report, !isPlanning, pending == nil else { return }
        isPlanning = true
        planTask = Task { [weak self] in
            guard let self else { return }
            let plan = await retryPlan(report, only: stepID)
            guard !Task.isCancelled else { return }
            isPlanning = false
            planTask = nil
            guard phase == .done else { return }
            pending = plan
        }
    }

    /// Dry run of the failed and skipped rows of `report` (both engines re-check them).
    public func retryPlan(_ report: Report, only stepID: String? = nil) async -> Plan {
        let failed = report.failedSteps.filter { stepID == nil || $0.step.id == stepID }
        let dates = failed.compactMap { r -> String? in
            if case .tmutilDeleteLocalSnapshot(let date)? = r.step.command { return date }
            return nil
        }
        let wholeTasks = Set(failed.map(\.step.task).filter(\.isWholeTask))
        let requests = report.failedItems.filter { stepID == nil || $0.step.id == stepID }
            .map { LoginItemRequest(item: $0.step.item, action: $0.step.action) }
        var maintenancePlan: MaintenancePlan?
        if !dates.isEmpty || !wholeTasks.isEmpty {
            maintenancePlan = await services.maintenance.plan(MaintenanceSelection(snapshotDates: dates, tasks: wholeTasks))
        }
        var itemsPlan: LoginItemsPlan?
        if !requests.isEmpty {
            itemsPlan = await services.loginItems.plan(requests)
        }
        var plan = Self.makePlan(maintenance: maintenancePlan, loginItems: itemsPlan)
        plan.isRetry = true
        return plan
    }

    /// Runs exactly the plan the sheet showed: maintenance first, then the login items.
    public func run(_ plan: Plan) {
        guard !plan.isEmpty else { return }
        task?.cancel()
        let previous = plan.isRetry ? report : nil
        activePlan = plan
        runStartedAt = Date()
        runCompleted = 0
        runTotal = plan.stepCount
        runGroupTotals = [.snapshots: plan.snapshotCount, .tasks: plan.taskCount, .loginItems: plan.loginItemStepCount,
                          .processes: plan.processStepCount]
        runGroupCompleted = [:]
        runActiveGroup = nil
        currentStep = nil
        // A retry keeps the first run's report until the merged one lands, so the sidebar badge and the remaining
        // counts never forget what the first run already did while the retry is in flight.
        if !plan.isRetry { report = nil }
        phase = .running
        task = Task { [weak self] in
            guard let self else { return }
            var maintenanceResults: [MaintenanceStepResult] = []
            var itemResults: [LoginItemResult] = []
            if let m = plan.maintenance, !m.isEmpty {
                // One engine run, two groups: the snapshot deletions first, then the whole tasks (the plan's order).
                runActiveGroup = plan.snapshotCount > 0 ? .snapshots : .tasks
                for await event in services.maintenance.execute(m) {
                    switch event {
                    case .started: break
                    case .step(let r):
                        maintenanceResults.append(r)
                        let group: RunGroup = r.step.task == .localSnapshots ? .snapshots : .tasks
                        advance(group)
                        if group == .snapshots, runState(of: .snapshots) == .done(count: plan.snapshotCount), plan.taskCount > 0 {
                            runActiveGroup = .tasks
                        }
                        currentStep = r.step.task.isWholeTask ? PerformanceCopy.taskTitle(r.step.task) : (r.step.affectedItems.first ?? r.step.id)
                    case .finished(let report): maintenanceResults = report.results
                    }
                }
                finish(.snapshots)
                finish(.tasks)
            }
            if let l = plan.loginItems, !l.isEmpty {
                runActiveGroup = .loginItems
                for await event in services.loginItems.execute(l) {
                    switch event {
                    case .started: break
                    case .item(let r):
                        itemResults.append(r)
                        advance(.loginItems)
                        currentStep = r.step.item.name
                    case .finished(let report): itemResults = report.results
                    }
                }
                finish(.loginItems)
            }
            var processResults: [ProcessResult] = []
            if let p = plan.processes, !p.isEmpty {
                runActiveGroup = .processes
                processResults = await quit(p, forceUnresponsive: plan.forceQuitUnresponsive)
                finish(.processes)
            }
            runActiveGroup = nil
            let end = Date()
            var finished = Report(maintenance: maintenanceResults, items: itemResults, processes: processResults,
                                  duration: end.timeIntervalSince(runStartedAt ?? end), finishedAt: end)
            if let previous { finished = previous.merging(finished) }
            report = finished
            lastSummary?.appliedCount = finished.doneCount
            currentStep = nil
            // The full ring stays for a beat before the completion hero takes over.
            if finishHold > .zero {
                try? await Task.sleep(for: finishHold)
                guard !Task.isCancelled else { return }
            }
            phase = .done
        }
    }

    /// The process steps of a confirmed plan. One more scan right before: a row that ended (or whose pid was reused)
    /// since the dry run is skipped as `.vanished`, never signalled. Apps first (a polite quit, then a force quit only
    /// when the sheet's box was on and the quit timed out), then the helpers in one SIGTERM call.
    private func quit(_ plan: ProcessPlan, forceUnresponsive: Bool) async -> [ProcessResult] {
        let current = await services.processMonitor.scan(interval: PerformanceProcessRules.scanInterval)
        func running(_ process: ProcessLoad) -> Bool {
            current.processes.contains { PerformanceProcessRules.isSameProcess($0, process) }
        }
        var results: [ProcessResult] = []
        for app in plan.apps {
            var outcome = ProcessOutcome.vanished
            if running(app), let bundle = app.bundleURL {
                let quit = await services.processes.quit(bundle: bundle, timeout: PerformanceProcessRules.quitTimeout)
                var forced: QuitOutcome?
                if quit == .timedOut, forceUnresponsive {
                    forced = await services.processes.forceQuit(bundle: bundle)
                }
                outcome = PerformanceProcessRules.outcome(quit: quit, forced: forced)
            }
            results.append(ProcessResult(process: app, outcome: outcome))
            advance(.processes)
            currentStep = app.name
        }
        let alive = plan.helpers.filter(running)
        if !alive.isEmpty {
            await services.processes.terminateHelpers(alive.map(\.pid))
        }
        for helper in plan.helpers {
            results.append(ProcessResult(process: helper, outcome: alive.contains(helper) ? .signalled : .vanished))
            advance(.processes)
            currentStep = helper.name
        }
        return results
    }

    private func advance(_ group: RunGroup) {
        runCompleted += 1
        runGroupCompleted[group] = min((runGroupCompleted[group] ?? 0) + 1, runGroupTotals[group] ?? 0)
    }

    /// An engine finished its group: every step of it has an outcome now (the list and the ring agree with the report).
    private func finish(_ group: RunGroup) {
        runGroupCompleted[group] = runGroupTotals[group] ?? 0
        runCompleted = runGroupCompleted.values.reduce(0, +)
    }

    /// Overall progress of the running plan.
    public var runFraction: Double { runTotal == 0 ? 0 : Double(runCompleted) / Double(runTotal) }

    /// The groups the running plan has, in run order (one ring arc each).
    public var runGroups: [RunGroup] { RunGroup.allCases.filter { (runGroupTotals[$0] ?? 0) > 0 } }

    /// Arc fill of a run group: its share of finished steps, nothing more. The group running right now is the ring's
    /// active arc (`runActiveIndex`): its comet loops the whole arc until the first step reports.
    public func runProgress(of group: RunGroup) -> Double {
        let total = runGroupTotals[group] ?? 0
        guard total > 0 else { return 0 }
        return Double(runGroupCompleted[group] ?? 0) / Double(total)
    }

    /// Position of the running group among `runGroups` (the running ring's active arc), nil between groups.
    public var runActiveIndex: Int? { runActiveGroup.flatMap { runGroups.firstIndex(of: $0) } }

    /// The running group's arc while none of its steps has reported (empty, or that index alone): the ring draws it as
    /// an indeterminate arc, so Reduce Motion, which has no comet, shows the still quarter arc there instead of an
    /// empty track. Once a step lands the arc fills with its share like every other (no made-up sliver either way).
    public var runUnreportedArcs: Set<Int> {
        guard let group = runActiveGroup, (runGroupCompleted[group] ?? 0) == 0,
              let index = runGroups.firstIndex(of: group) else { return [] }
        return [index]
    }

    /// waiting → active (with its finished count) → done(count: steps).
    public func runState(of group: RunGroup) -> StageState {
        let total = runGroupTotals[group] ?? 0
        let completed = runGroupCompleted[group] ?? 0
        if total > 0, completed >= total { return .done(count: total) }
        return runActiveGroup == group ? .active : .waiting
    }

    /// Back from the done screen: the review again, with a fresh scan behind it (jobs and plists changed).
    public func backToResults() {
        guard phase == .done else { return }
        startScan()
    }

    // MARK: Side effects

    public func openLoginItemsSettings() async -> Bool {
        await services.workspace.openLoginItemsSettings()
    }

    public func revealInFinder(_ item: LoginItem) async {
        let url = item.plistURL ?? item.ownerAppURL
        guard let url else { return }
        await services.workspace.revealInFinder([url])
    }

    /// This month's deletion log (every plist moved to the Trash is in it).
    public var deletionLogURL: URL {
        let c = Calendar(identifier: .gregorian).dateComponents(in: TimeZone.current, from: report?.finishedAt ?? Date())
        return AppPaths.deletionLog(year: c.year ?? 2026, month: c.month ?? 1)
    }

    public func revealDeletionLog() async {
        await services.workspace.revealInFinder([deletionLogURL])
    }
}
