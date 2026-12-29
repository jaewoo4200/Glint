// GlintCore model · Uninstall: running apps, uninstall plans, events and reports.
import Foundation

public struct RunningAppInfo: Sendable, Hashable {
    public var pid: Int32
    public var bundleID: BundleID?
    public var localizedName: String?
    public var bundleURL: URL?
    public var executableName: String?

    public init(pid: Int32, bundleID: BundleID? = nil, localizedName: String? = nil, bundleURL: URL? = nil,
                executableName: String? = nil) {
        self.pid = pid
        self.bundleID = bundleID
        self.localizedName = localizedName
        self.bundleURL = bundleURL
        self.executableName = executableName
    }
}

public struct RunningProcess: Sendable, Hashable {
    public var pid: Int32
    public var executablePath: String
    public var uid: UInt32

    public init(pid: Int32, executablePath: String, uid: UInt32) {
        self.pid = pid
        self.executablePath = executablePath
        self.uid = uid
    }
}

public enum QuitOutcome: String, Codable, Sendable, Hashable { case quit, notRunning, timedOut, refused }

/// Process control for the uninstaller (quit before removal). `RunningAppsProviding` (owner checks) stays separate.
public protocol AppProcessControlling: Sendable {
    func runningApps() async -> [RunningAppInfo]                    // NSWorkspace.runningApplications
    func processes(inside bundle: URL) async -> [RunningProcess]    // proc_listallpids + proc_pidpath prefix
    func quit(bundle: URL, timeout: Duration) async -> QuitOutcome  // terminate(), await isTerminated
    func forceQuit(bundle: URL) async -> QuitOutcome
    func terminateHelpers(_ pids: [Int32]) async                    // SIGTERM, same uid only
}

public enum UninstallMode: String, Codable, Sendable, Hashable {
    case uninstall      // bundle + checked resources
    case reset          // everything except bundle, launchd jobs, helpers, receipts (F07)
    case leftovers      // no bundle (F06)
}

public enum UninstallSubject: Sendable, Hashable {
    case app(InstalledApp)
    case leftover(LeftoverGroup)
}

public struct UninstallSelection: Sendable, Hashable {
    public var subject: UninstallSubject
    public var resources: [AppResource]       // checked rows only

    public init(subject: UninstallSubject, resources: [AppResource]) {
        self.subject = subject
        self.resources = resources
    }
}

/// How root-owned items get removed (v2). Every route works on paths as root without Glint's fd checks, so
/// targets are limited to PrivilegedTargetKind.
public enum PrivilegedRoute: String, Codable, Sendable, Hashable {
    case workspaceRecycle      // NSWorkspace.recycle; admin prompt for root-owned items unverified
    case finderAppleEvent      // preferred: Finder `delete` moves to Trash and handles authorization;
                               // NSAppleEventsUsageDescription + apple-events entitlement (Hardened Runtime)
    case adminShell            // last resort: a FIXED script reading NUL-separated paths from a root-checked
                               // file; never a path interpolated into a shell string
    case helper                // Glint's privileged helper (SMAppService.daemon, D8-1): `.trash` as root, HelperRules
                               // checked in the app and again in the daemon
}

/// The only things the privileged step may touch. Anything else -> Refusal.privilegedTargetNotAllowed.
public enum PrivilegedTargetKind: String, Codable, Sendable, Hashable {
    case appBundle             // .app at depth <= 2 under /Applications
    case launchdPlist          // exact file in /Library/LaunchDaemons or /Library/LaunchAgents, Label matches plan
    case privilegedHelper      // exact file in /Library/PrivilegedHelperTools named by a matching plist's Program
}

public struct PrivilegedItem: Sendable, Hashable {
    public var appID: String
    public var candidate: Candidate
    public var kind: PrivilegedTargetKind

    public init(appID: String, candidate: Candidate, kind: PrivilegedTargetKind) {
        self.appID = appID
        self.candidate = candidate
        self.kind = kind
    }
}

public struct UninstallPlan: Sendable, Hashable {
    public var runID: UUID
    public var mode: UninstallMode
    public var selections: [UninstallSelection]
    public var toQuit: [InstalledApp]
    public var bootouts: [LaunchdJob]
    public var privileged: [PrivilegedItem]   // runs BEFORE userDisposal, per app
    public var userDisposal: DisposalPlan     // user-writable items -> Trash
    public var privilegedRoute: PrivilegedRoute?
    public var receiptsToForget: [String]
    public var estimatedBytes: ByteCount
    /// Classic "open at login" entries that open an app being uninstalled: unregistered once its bundle is in the
    /// Trash (the registration only; no file is touched).
    public var loginItems: [UninstallLoginItem]
    /// The classic login-item list could not be read when the plan was made: the plan holds no entries, any entry
    /// of these apps stays registered, and the run tells the user to look in the Login Items settings.
    public var loginItemsUnknown: Bool

    public init(runID: UUID, mode: UninstallMode, selections: [UninstallSelection], toQuit: [InstalledApp],
                bootouts: [LaunchdJob], privileged: [PrivilegedItem], userDisposal: DisposalPlan,
                privilegedRoute: PrivilegedRoute? = nil, receiptsToForget: [String], estimatedBytes: ByteCount,
                loginItems: [UninstallLoginItem] = [], loginItemsUnknown: Bool = false) {
        self.loginItems = loginItems
        self.loginItemsUnknown = loginItemsUnknown
        self.runID = runID
        self.mode = mode
        self.selections = selections
        self.toQuit = toQuit
        self.bootouts = bootouts
        self.privileged = privileged
        self.userDisposal = userDisposal
        self.privilegedRoute = privilegedRoute
        self.receiptsToForget = receiptsToForget
        self.estimatedBytes = estimatedBytes
    }
}

public enum UninstallStage: String, Sendable, Hashable {
    case revalidating, bootingOut, quitting, trashing, privileged, forgettingReceipts, rescanning
}

public struct SkippedApp: Codable, Sendable, Hashable {
    public var appID: String
    public var reason: String

    public init(appID: String, reason: String) {
        self.appID = appID
        self.reason = reason
    }
}

public struct UninstallReport: Sendable, Hashable {
    public var runID: UUID
    public var mode: UninstallMode
    public var completedApps: [String]
    public var skippedApps: [SkippedApp]
    public var disposal: DisposalReport
    public var privilegedResults: [DisposalItemResult]
    public var toolResults: [ToolResult]
    public var notes: [String]                 // e.g. "remove remaining login items in System Settings"
    /// One result per planned classic login item, in plan order.
    public var loginItemResults: [UninstallLoginItemResult]

    public init(runID: UUID, mode: UninstallMode, completedApps: [String], skippedApps: [SkippedApp],
                disposal: DisposalReport, privilegedResults: [DisposalItemResult], toolResults: [ToolResult],
                notes: [String], loginItemResults: [UninstallLoginItemResult] = []) {
        self.loginItemResults = loginItemResults
        self.runID = runID
        self.mode = mode
        self.completedApps = completedApps
        self.skippedApps = skippedApps
        self.disposal = disposal
        self.privilegedResults = privilegedResults
        self.toolResults = toolResults
        self.notes = notes
    }
}

/// .unbounded (appSkipped and every disposal item must arrive).
public enum UninstallEvent: Sendable {
    case stage(UninstallStage)
    case appSkipped(SkippedApp)         // quit timed out / admin cancelled -> UI may offer force quit and re-run
    case disposal(DisposalEvent)
    case finished(UninstallReport)
}

/// The privileged step of an uninstall: root-owned, allow-listed items (PrivilegedTargetKind) moved to the Trash by
/// a route that authorises itself (Finder's own dialog in v1). Without a route the plan reports those apps skipped.
public protocol PrivilegedRemoving: Sendable {
    var route: PrivilegedRoute { get }
    /// One result per item, in order; an item that is gone afterwards is `.trashed`.
    func trash(_ items: [PrivilegedItem]) async -> [DisposalItemResult]
}

/// `SkippedApp.reason` and `UninstallReport.notes` carry these tokens, not copy (GlintFeatures translates them).
public enum UninstallToken {
    public static let quitTimedOut = "quitTimedOut"
    public static let quitRefused = "quitRefused"
    public static let bootoutFailed = "bootoutFailed"
    public static let privilegedUnavailable = "privilegedUnavailable"
    public static let historyUnavailable = "historyUnavailable"
    public static let privilegedFailed = "privilegedFailed"
    public static let openLoginItemsSettings = "openLoginItemsSettings"
    public static let daemonStillLoadedUntilRestart = "daemonStillLoadedUntilRestart"
    public static let receiptNeedsAdmin = "receiptNeedsAdmin"
    /// A classic login item of a removed app could not be unregistered (the note offers the Login Items settings).
    public static let loginItemNotUnregistered = "loginItemNotUnregistered"
}

/// A classic session login item that opens an app of the plan (ClassicLoginItemTarget.points).
public struct UninstallLoginItem: Codable, Sendable, Hashable {
    public var appID: String
    public var item: ClassicLoginItem

    public init(appID: String, item: ClassicLoginItem) {
        self.appID = appID
        self.item = item
    }
}

public struct UninstallLoginItemResult: Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable, Hashable {
        case unregistered
        /// Left registered, and not a failure: the app was skipped, its bundle did not go to the Trash in this run,
        /// or by then the entry was no longer listed or opened something else.
        case kept
        case failed
    }

    public var planned: UninstallLoginItem
    public var outcome: Outcome
    public var error: GlintError?

    public init(planned: UninstallLoginItem, outcome: Outcome, error: GlintError? = nil) {
        self.planned = planned
        self.outcome = outcome
        self.error = error
    }
}

public protocol Uninstalling: Sendable {
    func makePlan(_ selections: [UninstallSelection], mode: UninstallMode) async -> UninstallPlan
    /// Per app: revalidate -> bootout user jobs (same-plist check) -> quit (+ helpers) -> privileged bundle step
    /// FIRST if needsAdmin -> trash user items -> optional pkgutil --forget -> rescan. If the privileged step fails
    /// or is cancelled, nothing else of that app is disposed: booted-out jobs are re-bootstrapped
    /// (launchctl bootstrap gui/<uid> <plist>) and the app is reported skipped. ENOENT counts as removed.
    func execute(_ plan: UninstallPlan) -> AsyncStream<UninstallEvent>
}
