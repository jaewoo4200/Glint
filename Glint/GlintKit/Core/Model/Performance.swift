// GlintCore model · Performance: maintenance tasks and login / background items (research/DECISIONS.md D2,
// research/cmm5/SYNTHESIS.md §a.5 / §f.6).
//
// Without the administrator helper nothing here needs root. Maintenance = purgeable space (a report, or a recovery
// when PurgeableRecovering is available: DECISIONS D8-3), Time Machine local snapshot deletion (opt-in, one `tmutil
// deletelocalsnapshots <date>` per chosen snapshot) and DNS flush and Spotlight reindex, which run through the helper
// when it is registered (D8-1) and are shown as needing an administrator otherwise. Login items =
// `~/Library/LaunchAgents` (Glint can disable with `launchctl bootout` and remove by moving the plist to the Trash),
// `/Library/LaunchAgents` and `/Library/LaunchDaemons` (actionable through the helper, shown otherwise), SMAppService
// items inside app bundles and classic session login items (shown; managed in System Settings, the classic ones can
// be unregistered). A deny list in source (LoginItemRules) keeps Apple, security, VPN and MDM agents visible but never
// actionable.
import Foundation

// MARK: - Maintenance

public enum MaintenanceTaskID: String, Codable, Sendable, CaseIterable, Hashable, Identifiable {
    case purgeableSpace      // what macOS can reclaim on its own; recoverable through PurgeableRecovering (D8-3), opt-in
    case localSnapshots      // Time Machine local snapshots: one tmutil deletelocalsnapshots per chosen date
    case flushDNSCache       // through the privileged helper (D8-1)
    case reindexSpotlight    // through the privileged helper (D8-1)

    public var id: String { rawValue }

    /// Runs through the privileged helper: `.needsAdministrator` until the helper is registered and enabled.
    public var needsAdministrator: Bool { self == .flushDNSCache || self == .reindexSpotlight }
    /// A whole-task switch in MaintenanceSelection.tasks (the snapshots task picks dates instead).
    public var isWholeTask: Bool { self != .localSnapshots }
}

public enum MaintenanceAvailability: Codable, Sendable, Hashable {
    case ready                      // the task can run now (the user still opts in)
    case nothingToDo                // nothing to act on (no local snapshots, nothing purgeable)
    case reportOnly                 // information only (purgeable space when recovery is unavailable on this macOS)
    case needsAdministrator         // the privileged helper is not enabled (Settings › 일반 registers it)
    case failed(GlintError)         // the listing behind the task failed
}

public struct LocalSnapshot: Codable, Sendable, Identifiable, Hashable {
    public var id: String        // "2026-10-21-093012" (the `tmutil deletelocalsnapshots` argument)
    public var name: String      // com.apple.TimeMachine.<date>.local
    public var takenAt: Date?    // parsed from the date, local time zone

    public init(id: String, name: String, takenAt: Date? = nil) {
        self.id = id
        self.name = name
        self.takenAt = takenAt
    }

    /// `takenAt` from a "YYYY-MM-DD-HHMMSS" snapshot date.
    public static func date(fromSnapshotDate s: String) -> Date? {
        let digits = s.filter(\.isNumber)
        guard digits.count == 14, let year = Int(digits.prefix(4)), let month = Int(digits.dropFirst(4).prefix(2)),
              let day = Int(digits.dropFirst(6).prefix(2)), let hour = Int(digits.dropFirst(8).prefix(2)),
              let minute = Int(digits.dropFirst(10).prefix(2)), let second = Int(digits.dropFirst(12).prefix(2)) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        return calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second))
    }
}

/// The volume's own reclaim estimate: purgeable = "available for important usage" − "available". Never a Glint
/// action; macOS frees it under pressure.
public struct PurgeableSpaceReport: Codable, Sendable, Hashable {
    public var volumePath: String
    public var available: ByteCount
    public var availableImportant: ByteCount

    public init(volumePath: String, available: ByteCount, availableImportant: ByteCount) {
        self.volumePath = volumePath
        self.available = available
        self.availableImportant = availableImportant
    }

    public var purgeable: ByteCount { max(0, availableImportant - available) }
}

public struct MaintenanceTask: Codable, Sendable, Identifiable, Hashable {
    public var id: MaintenanceTaskID
    public var availability: MaintenanceAvailability
    public var purgeable: PurgeableSpaceReport?     // purgeableSpace
    public var snapshots: [LocalSnapshot]           // localSnapshots, oldest first

    public init(id: MaintenanceTaskID, availability: MaintenanceAvailability, purgeable: PurgeableSpaceReport? = nil,
                snapshots: [LocalSnapshot] = []) {
        self.id = id
        self.availability = availability
        self.purgeable = purgeable
        self.snapshots = snapshots
    }

    public var isRunnable: Bool { availability == .ready }
}

public struct MaintenanceScan: Codable, Sendable, Hashable {
    public var scannedAt: Date
    public var tasks: [MaintenanceTask]     // MaintenanceTaskID.allCases order

    public init(scannedAt: Date, tasks: [MaintenanceTask]) {
        self.scannedAt = scannedAt
        self.tasks = tasks
    }

    public func task(_ id: MaintenanceTaskID) -> MaintenanceTask? { tasks.first { $0.id == id } }
    public var runnableTasks: [MaintenanceTask] { tasks.filter(\.isRunnable) }
}

/// What the user opted into: snapshot dates from `MaintenanceTask.snapshots` and whole tasks (DNS, Spotlight,
/// purgeable space). Nothing is ever preselected.
public struct MaintenanceSelection: Codable, Sendable, Hashable {
    public var snapshotDates: [String]
    public var tasks: Set<MaintenanceTaskID>

    public init(snapshotDates: [String] = [], tasks: Set<MaintenanceTaskID> = []) {
        self.snapshotDates = snapshotDates
        self.tasks = tasks.filter(\.isWholeTask)
    }

    public var isEmpty: Bool { snapshotDates.isEmpty && tasks.isEmpty }
}

public struct MaintenanceStep: Codable, Sendable, Identifiable, Hashable {
    public var id: String            // "<task>.<item>"
    public var task: MaintenanceTaskID
    public var action: MaintenanceAction
    public var affectedItems: [String]
    public var estimatedBytes: ByteCount?

    public init(id: String, task: MaintenanceTaskID, action: MaintenanceAction, affectedItems: [String],
                estimatedBytes: ByteCount? = nil) {
        self.id = id
        self.task = task
        self.action = action
        self.affectedItems = affectedItems
        self.estimatedBytes = estimatedBytes
    }

    public init(id: String, task: MaintenanceTaskID, command: ToolCommand, affectedItems: [String],
                estimatedBytes: ByteCount? = nil) {
        self.init(id: id, task: task, action: .tool(command), affectedItems: affectedItems, estimatedBytes: estimatedBytes)
    }

    /// The tool command behind a `.tool` step; nil for helper and recovery steps.
    public var command: ToolCommand? {
        if case .tool(let c) = action { c } else { nil }
    }
}

public struct MaintenanceRefusal: Codable, Sendable, Hashable {
    public var task: MaintenanceTaskID
    public var item: String
    public var reason: String

    public init(task: MaintenanceTaskID, item: String, reason: String) {
        self.task = task
        self.item = item
        self.reason = reason
    }
}

/// Dry run for the confirmation sheet: every step names the command and the items it touches.
public struct MaintenancePlan: Codable, Sendable, Hashable {
    public var runID: UUID
    public var createdAt: Date
    public var steps: [MaintenanceStep]
    public var refused: [MaintenanceRefusal]

    public init(runID: UUID, createdAt: Date, steps: [MaintenanceStep], refused: [MaintenanceRefusal]) {
        self.runID = runID
        self.createdAt = createdAt
        self.steps = steps
        self.refused = refused
    }

    public var isEmpty: Bool { steps.isEmpty }
}

public enum MaintenanceOutcome: String, Codable, Sendable, Hashable { case done, skipped, failed }

public struct MaintenanceStepResult: Codable, Sendable, Identifiable, Hashable {
    public var step: MaintenanceStep
    public var outcome: MaintenanceOutcome
    public var tool: ToolResult?
    public var note: String?
    /// Measured, not estimated: the volume's available bytes after minus before (purgeable recovery), else 0.
    public var freedBytes: ByteCount

    public init(step: MaintenanceStep, outcome: MaintenanceOutcome, tool: ToolResult? = nil, note: String? = nil,
                freedBytes: ByteCount = 0) {
        self.step = step
        self.outcome = outcome
        self.tool = tool
        self.note = note
        self.freedBytes = freedBytes
    }

    public var id: String { step.id }
}

public struct MaintenanceReport: Codable, Sendable, Hashable {
    public var runID: UUID
    public var startedAt: Date
    public var finishedAt: Date
    public var results: [MaintenanceStepResult]

    public init(runID: UUID, startedAt: Date, finishedAt: Date, results: [MaintenanceStepResult]) {
        self.runID = runID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.results = results
    }

    public var doneCount: Int { results.filter { $0.outcome == .done }.count }
    public var notDoneCount: Int { results.count - doneCount }
}

public enum MaintenanceEvent: Sendable {
    case started(total: Int)
    case step(MaintenanceStepResult)
    case finished(MaintenanceReport)
}

public protocol MaintenanceScanning: Sendable {
    /// Never throws: a task whose listing failed carries `.failed` in its availability.
    func scan() async -> MaintenanceScan
    /// Dry run: re-lists, drops what is no longer there (`refused`).
    func plan(_ selection: MaintenanceSelection) async -> MaintenancePlan
    /// Runs the steps in order; a plan older than `DisposalPlan.maxAge` fails every step.
    func execute(_ plan: MaintenancePlan) -> AsyncStream<MaintenanceEvent>
}

// MARK: - Login and background items

public enum LoginItemKind: String, Codable, Sendable, CaseIterable, Hashable {
    case userLaunchAgent     // ~/Library/LaunchAgents: disable (bootout) and remove (plist to the Trash)
    case localLaunchAgent    // /Library/LaunchAgents: actionable through the privileged helper (D8-1), else shown only
    case localLaunchDaemon   // /Library/LaunchDaemons: actionable through the privileged helper (D8-1), else shown only
    case appService          // SMAppService agent / daemon / login-item helper inside an app bundle: System Settings
    case classicLoginItem    // LSSharedFileList session login item: System Settings (Glint can unregister it)

    /// Needs the v2 privileged helper.
    public var isSystemScope: Bool { self == .localLaunchAgent || self == .localLaunchDaemon }
    /// macOS owns the switch (System Settings › General › Login Items).
    public var managedInSystemSettings: Bool { self == .appService || self == .classicLoginItem }
}

public enum LoginItemState: String, Codable, Sendable, Hashable {
    case running      // loaded with a live process
    case loaded       // registered with launchd (or set to open at login), not running right now
    case notLoaded    // the plist or helper exists, launchd does not know it
    case disabled     // on launchd's disabled list (the System Settings toggle is off)
    case unknown      // not readable (another user's domain, a broken classic item)
}

/// Why an item is shown but never actionable. Explicit and shipped in source (SYNTHESIS §7: no hidden rule DB).
public enum LoginItemProtection: String, Codable, Sendable, Hashable {
    case apple, security, vpn, mdm, ownApp
}

public enum LoginItemAction: String, Codable, Sendable, Hashable, CaseIterable {
    case disable   // launchctl bootout gui/<uid>/<label>; reversible with `enable`
    case enable    // launchctl bootstrap gui/<uid> <plist>
    case remove    // bootout (if loaded from this plist) + plist to the Trash; classic item: unregister
}

public struct LoginItem: Codable, Sendable, Identifiable, Hashable {
    public var id: String                 // plist path, "app:<label>" or "classic:<name>:<url>"
    public var kind: LoginItemKind
    public var label: String              // launchd label (classic items: the display name)
    public var name: String               // what the row shows: the owning app, else the label
    public var plistURL: URL?
    public var program: String?           // Program / ProgramArguments[0] / BundleProgram, as written
    public var ownerAppName: String?
    public var ownerBundleID: BundleID?
    public var ownerAppURL: URL?
    public var domain: LaunchdDomain?
    public var state: LoginItemState
    /// `launchctl print` path of the loaded job; a disable only runs when it is this item's plist.
    public var loadedFrom: String?
    public var isPlaceholder: Bool        // "{}" plist (vendors park one to block an old updater)
    public var programExists: Bool?
    public var protection: LoginItemProtection?
    public var modified: Date?
    /// A system-scope item scanned while the privileged helper was enabled: Glint may act on it through the helper.
    public var viaHelper: Bool

    public init(id: String, kind: LoginItemKind, label: String, name: String, plistURL: URL? = nil, program: String? = nil,
                ownerAppName: String? = nil, ownerBundleID: BundleID? = nil, ownerAppURL: URL? = nil,
                domain: LaunchdDomain? = nil, state: LoginItemState, loadedFrom: String? = nil, isPlaceholder: Bool = false,
                programExists: Bool? = nil, protection: LoginItemProtection? = nil, modified: Date? = nil,
                viaHelper: Bool = false) {
        self.id = id
        self.kind = kind
        self.label = label
        self.name = name
        self.plistURL = plistURL
        self.program = program
        self.ownerAppName = ownerAppName
        self.ownerBundleID = ownerBundleID
        self.ownerAppURL = ownerAppURL
        self.domain = domain
        self.state = state
        self.loadedFrom = loadedFrom
        self.isPlaceholder = isPlaceholder
        self.programExists = programExists
        self.protection = protection
        self.modified = modified
        self.viaHelper = viaHelper && kind.isSystemScope
    }

    /// The loaded job really comes from this plist (so a bootout stops exactly this item).
    public var isLoadedFromOwnPlist: Bool {
        guard let loadedFrom, let plistURL else { return false }
        return EngineEnvironment.normalized(loadedFrom) == EngineEnvironment.normalized(plistURL.path(percentEncoded: false))
    }

    /// Actions Glint may offer. Empty for protected and SMAppService items, and for system-scope items while the
    /// privileged helper is not enabled (`viaHelper`).
    public var availableActions: [LoginItemAction] {
        guard protection == nil else { return [] }
        switch kind {
        case .userLaunchAgent, .localLaunchAgent, .localLaunchDaemon:
            if kind.isSystemScope, !viaHelper { return [] }
            if isPlaceholder { return [.remove] }
            switch state {
            case .running, .loaded: return isLoadedFromOwnPlist ? [.disable, .remove] : [.remove]
            case .notLoaded, .disabled: return [.enable, .remove]
            case .unknown: return [.remove]
            }
        case .classicLoginItem: return [.remove]
        case .appService: return []
        }
    }

    public func allows(_ action: LoginItemAction) -> Bool { availableActions.contains(action) }

    /// Screen order: the user's agents, app services, classic items, then the two system-scope folders; by name
    /// within a kind.
    public static let kindOrder: [LoginItemKind] = [.userLaunchAgent, .appService, .classicLoginItem, .localLaunchAgent, .localLaunchDaemon]

    public static func displayOrder(_ a: LoginItem, _ b: LoginItem) -> Bool {
        let ka = kindOrder.firstIndex(of: a.kind) ?? 0
        let kb = kindOrder.firstIndex(of: b.kind) ?? 0
        if ka != kb { return ka < kb }
        let n = a.name.localizedStandardCompare(b.name)
        if n != .orderedSame { return n == .orderedAscending }
        return a.label < b.label
    }
}

public struct LoginItemsScan: Codable, Sendable, Hashable {
    public var scannedAt: Date
    public var items: [LoginItem]
    public var access: [LoginItemKind: RootAccess]
    /// The classic login-item list could be read (LSSharedFileList still answers on this macOS).
    public var classicListAvailable: Bool

    public init(scannedAt: Date, items: [LoginItem], access: [LoginItemKind: RootAccess], classicListAvailable: Bool) {
        self.scannedAt = scannedAt
        self.items = items
        self.access = access
        self.classicListAvailable = classicListAvailable
    }

    public func items(of kind: LoginItemKind) -> [LoginItem] { items.filter { $0.kind == kind } }
    public var actionableItems: [LoginItem] { items.filter { !$0.availableActions.isEmpty } }
}

public struct LoginItemRequest: Codable, Sendable, Hashable {
    public var item: LoginItem
    public var action: LoginItemAction

    public init(item: LoginItem, action: LoginItemAction) {
        self.item = item
        self.action = action
    }
}

public struct LoginItemStep: Codable, Sendable, Identifiable, Hashable {
    public var item: LoginItem
    public var action: LoginItemAction
    /// A `launchctl bootout` runs first (the job is loaded from this very plist).
    public var bootsOut: Bool
    /// The plist admitted by the safety policy for the Trash (remove of a user agent).
    public var candidate: Candidate?
    /// What the privileged helper does for a system-scope item, in order (daemon bootout / enable / bootstrap, the
    /// plist to the Trash). Empty for the user's own items; a `/Library/LaunchAgents` job is booted out by the app.
    public var helperRequests: [HelperRequest]

    public init(item: LoginItem, action: LoginItemAction, bootsOut: Bool, candidate: Candidate? = nil,
                helperRequests: [HelperRequest] = []) {
        self.item = item
        self.action = action
        self.bootsOut = bootsOut
        self.candidate = candidate
        self.helperRequests = helperRequests
    }

    public var id: String { item.id }

    /// The helper's Trash request of this step, if any.
    public var helperTrash: HelperRequest? {
        helperRequests.first { if case .trash = $0 { true } else { false } }
    }

    /// A remove whose plist goes to the Trash (through the disposal engine or the helper), not a classic unregister.
    public var movesPlistToTrash: Bool { action == .remove && (candidate != nil || helperTrash != nil) }
}

public struct RefusedLoginItem: Codable, Sendable, Hashable {
    public var item: LoginItem
    public var action: LoginItemAction
    public var refusal: Refusal

    public init(item: LoginItem, action: LoginItemAction, refusal: Refusal) {
        self.item = item
        self.action = action
        self.refusal = refusal
    }
}

/// Dry run for the confirmation sheet. `disposal` is the Trash plan for the remove steps' plists (same runID).
public struct LoginItemsPlan: Codable, Sendable, Hashable {
    public var runID: UUID
    public var createdAt: Date
    public var steps: [LoginItemStep]
    public var refused: [RefusedLoginItem]
    public var disposal: DisposalPlan?

    public init(runID: UUID, createdAt: Date, steps: [LoginItemStep], refused: [RefusedLoginItem], disposal: DisposalPlan? = nil) {
        self.runID = runID
        self.createdAt = createdAt
        self.steps = steps
        self.refused = refused
        self.disposal = disposal
    }

    public var isEmpty: Bool { steps.isEmpty }
    public func steps(_ action: LoginItemAction) -> [LoginItemStep] { steps.filter { $0.action == action } }
}

public enum LoginItemOutcome: String, Codable, Sendable, Hashable {
    case done
    case skipped      // changed since the plan (loaded from elsewhere, vanished) or refused at execute
    case failed
}

public struct LoginItemResult: Codable, Sendable, Identifiable, Hashable {
    public var step: LoginItemStep
    public var outcome: LoginItemOutcome
    public var toolResults: [ToolResult]
    public var disposal: DisposalItemResult?
    /// A remove whose Trash step failed after the bootout: the job was bootstrapped back.
    public var jobRestored: Bool
    public var failure: DisposalFailure?
    public var note: String?

    public init(step: LoginItemStep, outcome: LoginItemOutcome, toolResults: [ToolResult] = [],
                disposal: DisposalItemResult? = nil, jobRestored: Bool = false, failure: DisposalFailure? = nil,
                note: String? = nil) {
        self.step = step
        self.outcome = outcome
        self.toolResults = toolResults
        self.disposal = disposal
        self.jobRestored = jobRestored
        self.failure = failure
        self.note = note
    }

    public var id: String { step.id }
}

public struct LoginItemsReport: Codable, Sendable, Hashable {
    public var runID: UUID
    public var startedAt: Date
    public var finishedAt: Date
    public var results: [LoginItemResult]

    public init(runID: UUID, startedAt: Date, finishedAt: Date, results: [LoginItemResult]) {
        self.runID = runID
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.results = results
    }

    public var doneCount: Int { results.filter { $0.outcome == .done }.count }
    public var notDoneCount: Int { results.count - doneCount }
}

public enum LoginItemsEvent: Sendable {
    case started(total: Int)
    case item(LoginItemResult)
    case finished(LoginItemsReport)
}

public protocol LoginItemsManaging: Sendable {
    /// Every kind, every state; never throws (unreadable roots show in `access`).
    func scan() async -> LoginItemsScan
    /// Dry run: deny list, ignore list and the safety policy decide what becomes a step; the rest is `refused`.
    func plan(_ requests: [LoginItemRequest]) async -> LoginItemsPlan
    /// bootouts → enables → the Trash (user agents) → classic unregisters, each step re-checked right before it runs.
    func execute(_ plan: LoginItemsPlan) -> AsyncStream<LoginItemsEvent>
}

/// One row of the classic (LSSharedFileList) session login-item list.
public struct ClassicLoginItem: Codable, Sendable, Hashable {
    public var itemID: UInt32
    public var name: String
    public var url: URL?        // nil: the item points at nothing any more

    public init(itemID: UInt32, name: String, url: URL?) {
        self.itemID = itemID
        self.name = name
        self.url = url
    }
}

/// The classic login-item list behind `LoginItemKind.classicLoginItem`: the live service (Platform) reads
/// LaunchServices through dlsym; tests and the fake world inject their own list.
public protocol ClassicLoginItemAccess: Sendable {
    /// nil when the API is unavailable on this macOS or the list could not be read (never an empty list for that).
    func list() -> [ClassicLoginItem]?
    /// Unregisters the entry with `item.itemID` (the app stays where it is) when the URL it resolves to on a fresh
    /// snapshot passes `accepting`. No such entry, or a URL that is not accepted, is `.notFound`: a list that changed
    /// since the scan cannot unregister a different entry.
    func remove(_ item: ClassicLoginItem, accepting: (URL?) -> Bool) -> Result<Void, GlintError>
}

public extension ClassicLoginItemAccess {
    /// Unregisters the item when it still has the very URL it had at the scan (matched again right before).
    func remove(_ item: ClassicLoginItem) -> Result<Void, GlintError> {
        remove(item) { $0 == item.url }
    }
}

// MARK: - launchd domain state (ToolRunning)

public struct LaunchdServiceEntry: Codable, Sendable, Hashable {
    public var label: String
    public var pid: Int32?            // nil: not running
    public var lastExitStatus: Int32?

    public init(label: String, pid: Int32? = nil, lastExitStatus: Int32? = nil) {
        self.label = label
        self.pid = pid
        self.lastExitStatus = lastExitStatus
    }
}

/// `launchctl print <domain>` services block plus `launchctl print-disabled <domain>`: one snapshot per domain so a
/// scan spawns two processes, not one per item.
public struct LaunchdDomainState: Codable, Sendable, Hashable {
    public var services: [String: LaunchdServiceEntry]
    public var disabled: Set<String>
    public var enabled: Set<String>     // explicitly enabled (registered background items, SMAppService)
    public var isReadable: Bool

    public init(services: [String: LaunchdServiceEntry] = [:], disabled: Set<String> = [], enabled: Set<String> = [],
                isReadable: Bool = true) {
        self.services = services
        self.disabled = disabled
        self.enabled = enabled
        self.isReadable = isReadable
    }

    public static let unreadable = LaunchdDomainState(isReadable: false)

    /// The state of one label as this domain knows it (`.unknown` when the domain was not readable).
    public func state(of label: String) -> LoginItemState {
        guard isReadable else { return .unknown }
        if disabled.contains(label) { return .disabled }
        if let entry = services[label] { return entry.pid != nil ? .running : .loaded }
        return .notLoaded
    }
}
