// GlintCore engine · LoginItemsEngine: the live LoginItemsManaging.
//
// Scan: the three launchd folders are listed with the library indexer's bulk listing and parsed with
// `LibraryIndexer.launchdJob`; every label's state comes from ONE `launchctl print <domain>` snapshot per domain
// (`ToolRunning.launchdDomainState`, two spawns), and only a loaded user agent pays one `launchctl print gui/<uid>/
// <label>` to learn which plist it was loaded from. SMAppService items are the plists and login-item helpers inside
// the installed apps' `Contents/Library` (SMAppService.Status only answers for the calling app, measured on macOS
// 26); classic session login items come from LSSharedFileList through the injected access.
//
// Act: a disable is `launchctl bootout` and only when launchd reports the job loaded from this very plist (re-read
// right before). A remove boots out the same way and then moves the plist to the Trash through the shared disposal
// engine with a Candidate admitted under `RootKind.library(.userLaunchAgents)`; if the Trash step fails the job is
// bootstrapped back. Items on the deny list (LoginItemRules) or managed by System Settings are refused at plan time,
// never at execute.
//
// System scope (DECISIONS D8-1): while the privileged helper is enabled, `/Library/LaunchDaemons` jobs are booted
// out, enabled and bootstrapped through `HelperRequest.launchd`, and `/Library/LaunchAgents` jobs (which live in the
// user's session) are booted out by the app as before; a remove moves the plist to ~/.Trash with `HelperRequest.trash`
// (the inode seen at plan time). Every request goes through the same HelperRules preflight the daemon runs again, so
// a protected label is refused here, never at the daemon. Without the helper they stay shown only.
//
// Follow-up: the helper's Trash moves are not written to the deletion log yet (no fingerprint for a root-owned plist).
import Darwin
import Foundation

public final class LoginItemsEngine: LoginItemsManaging, Sendable {
    public typealias InstalledApps = @Sendable () async -> [LoginItemRules.AppRef]

    private let environment: EngineEnvironment
    private let policy: any SafetyChecking
    private let tools: any ToolRunning
    private let disposal: any Disposing
    private let ignoreStore: any IgnoreListStoring
    private let classic: (any ClassicLoginItemAccess)?
    private let privileged: (any PrivilegedRunning)?
    private let helperTrashPath: String?
    private let plistInode: @Sendable (String) -> UInt64?
    private let installedApps: InstalledApps
    private let settings: @Sendable () -> DisposalSettings
    private let now: @Sendable () -> Date
    private let uid: UInt32
    private let targetProbe: ClassicLoginItemTarget.Probe

    /// - Parameters:
    ///   - classic: the LSSharedFileList access (nil: no classic rows).
    ///   - privileged: the helper behind the system-scope actions (nil: those rows stay shown only).
    ///   - helperTrashPath: where the helper moves a system plist (default `<home>/.Trash`).
    ///   - plistInode: the inode of a regular file at a path, nil when it is not one (lstat; tests inject it).
    ///   - installedApps: the app catalog, for owner names and the SMAppService bundles.
    ///   - settings: read at every plan (the "always Trash" preference).
    ///   - targetProbe: how a classic item's target is looked up (ClassicLoginItemTarget, shared with 정리).
    public init(environment: EngineEnvironment, policy: any SafetyChecking, tools: any ToolRunning, disposal: any Disposing,
                ignoreStore: any IgnoreListStoring, classic: (any ClassicLoginItemAccess)? = nil,
                privileged: (any PrivilegedRunning)? = nil, helperTrashPath: String? = nil,
                plistInode: @escaping @Sendable (String) -> UInt64? = LoginItemsEngine.regularFileInode,
                installedApps: @escaping InstalledApps = { [] },
                settings: @escaping @Sendable () -> DisposalSettings = { DisposalSettings() },
                now: @escaping @Sendable () -> Date = { Date() }, uid: UInt32 = getuid(),
                targetProbe: ClassicLoginItemTarget.Probe = .live) {
        self.targetProbe = targetProbe
        self.environment = environment
        self.policy = policy
        self.tools = tools
        self.disposal = disposal
        self.ignoreStore = ignoreStore
        self.classic = classic
        self.privileged = privileged
        self.helperTrashPath = helperTrashPath
        self.plistInode = plistInode
        self.installedApps = installedApps
        self.settings = settings
        self.now = now
        self.uid = uid
    }

    // MARK: Scan

    static let plistLocations: [(LibraryLocation, LoginItemKind)] = [
        (.userLaunchAgents, .userLaunchAgent), (.localLaunchAgents, .localLaunchAgent), (.localLaunchDaemons, .localLaunchDaemon),
    ]

    @concurrent
    public func scan() async -> LoginItemsScan {
        let apps = await installedApps()
        let gui = await tools.launchdDomainState(.gui(uid: uid))
        let system = await tools.launchdDomainState(.system)
        let helperEnabled = await privileged?.status().isEnabled == true
        var items: [LoginItem] = []
        var access: [LoginItemKind: RootAccess] = [:]
        for (location, kind) in Self.plistLocations {
            let (entries, state) = listPlists(location)
            access[kind] = state
            for entry in entries {
                if Task.isCancelled { break }
                let domain: LaunchdDomain = kind == .localLaunchDaemon ? .system : .gui(uid: uid)
                let job = LibraryIndexer.launchdJob(plistURL: entry.url, domain: domain)
                items.append(await item(from: job, kind: kind, modified: entry.modified,
                                        domainState: domain == .system ? system : gui, apps: apps, viaHelper: helperEnabled))
            }
        }
        access[.appService] = apps.isEmpty ? .absent : .readable
        for app in apps {
            if Task.isCancelled { break }
            items += appServices(of: app, gui: gui, system: system)
        }
        var classicAvailable = false
        if let classic, let list = classic.list() {
            classicAvailable = true
            access[.classicLoginItem] = .readable
            items += list.map { classicItem($0, apps: apps) }
        } else {
            access[.classicLoginItem] = .absent
        }
        items.sort(by: LoginItem.displayOrder)
        Log.scan.notice("login items: \(items.count, privacy: .private) (classic \(classicAvailable, privacy: .private))")
        return LoginItemsScan(scannedAt: now(), items: items, access: access, classicListAvailable: classicAvailable)
    }

    /// The `.plist` files directly inside a launchd folder; a root outside the test fixture is never opened.
    func listPlists(_ location: LibraryLocation) -> ([IndexEntry], RootAccess) {
        guard let first = location.paths.first, let path = SafetyPolicy.expandLocation(first, environment: environment),
              environment.refusal(forRoot: path) == nil else { return ([], .absent) }
        switch LibraryIndexer.list(path, location: location) {
        case .success(let listed):
            return (listed.filter { !$0.isDirectory && $0.name.hasSuffix(".plist") }, .readable)
        case .failure(let error):
            return ([], error.code == EPERM ? .tccDenied : error.isNotFound ? .absent : .posixDenied)
        }
    }

    func item(from job: LaunchdJob, kind: LoginItemKind, modified: Date?, domainState: LaunchdDomainState,
              apps: [LoginItemRules.AppRef], viaHelper: Bool = false) async -> LoginItem {
        let state = domainState.state(of: job.label)
        var loadedFrom: String?
        if kind == .userLaunchAgent || (kind.isSystemScope && viaHelper), state == .running || state == .loaded {
            loadedFrom = await tools.launchdJobPlistPath(domain: job.domain, label: job.label)
        }
        let program = job.program ?? job.firstArgument ?? job.bundleProgram
        let owner = LoginItemRules.owner(ofLabel: job.label, program: program, associated: job.associatedBundleIDs, among: apps)
        let ids = job.associatedBundleIDs + (owner?.bundleID.map { [$0] } ?? [])
        return LoginItem(id: job.plistURL.path(percentEncoded: false), kind: kind, label: job.label,
                         name: owner?.name ?? job.label, plistURL: job.plistURL, program: program,
                         ownerAppName: owner?.name, ownerBundleID: owner?.bundleID, ownerAppURL: owner?.url,
                         domain: job.domain, state: state, loadedFrom: loadedFrom, isPlaceholder: job.isPlaceholder,
                         programExists: job.programExists,
                         protection: LoginItemRules.protection(label: job.label, bundleIDs: ids, program: program),
                         modified: modified, viaHelper: viaHelper)
    }

    /// `Contents/Library/LaunchAgents`, `LaunchDaemons` (SMAppService.agent / daemon) and `LoginItems` (login-item
    /// helpers) of one app bundle. Read-only rows: System Settings owns their switch.
    func appServices(of app: LoginItemRules.AppRef, gui: LaunchdDomainState, system: LaunchdDomainState) -> [LoginItem] {
        var out: [LoginItem] = []
        let library = app.url.appending(path: "Contents/Library", directoryHint: .isDirectory)
        let appID = app.bundleID.map { [$0] } ?? []
        for (folder, domain) in [("LaunchAgents", LaunchdDomain.gui(uid: uid)), ("LaunchDaemons", .system)] {
            for url in Self.children(of: library.appending(path: folder, directoryHint: .isDirectory)) where url.pathExtension == "plist" {
                let job = LibraryIndexer.launchdJob(plistURL: url, domain: domain)
                let program = job.bundleProgram.map { app.url.path(percentEncoded: false) + "/" + $0 } ?? job.program ?? job.firstArgument
                let state = (domain == .system ? system : gui).state(of: job.label)
                out.append(LoginItem(id: "app:" + url.path(percentEncoded: false), kind: .appService, label: job.label, name: app.name,
                                     plistURL: url, program: program, ownerAppName: app.name, ownerBundleID: app.bundleID,
                                     ownerAppURL: app.url, domain: domain, state: state, isPlaceholder: job.isPlaceholder,
                                     programExists: job.programExists,
                                     protection: LoginItemRules.protection(label: job.label, bundleIDs: appID, program: program),
                                     modified: Self.modified(url)))
            }
        }
        for url in Self.children(of: library.appending(path: "LoginItems", directoryHint: .isDirectory)) where url.pathExtension == "app" {
            guard let label = Self.bundleIdentifier(of: url) else { continue }
            var state = gui.state(of: label)
            if state == .notLoaded, gui.enabled.contains(label) { state = .loaded }   // registered, not running
            out.append(LoginItem(id: "app:" + url.path(percentEncoded: false), kind: .appService, label: label, name: app.name,
                                 program: url.path(percentEncoded: false), ownerAppName: app.name, ownerBundleID: app.bundleID,
                                 ownerAppURL: app.url, domain: .gui(uid: uid), state: state, programExists: true,
                                 protection: LoginItemRules.protection(label: label, bundleIDs: appID, program: nil),
                                 modified: Self.modified(url)))
        }
        return out
    }

    func classicItem(_ item: ClassicLoginItem, apps: [LoginItemRules.AppRef]) -> LoginItem {
        let owner = item.url.flatMap { url in
            let path = EngineEnvironment.normalized(url.path(percentEncoded: false))
            return apps.first { EngineEnvironment.normalized($0.url.path(percentEncoded: false)) == path }
        }
        let ids = owner?.bundleID.map { [$0] } ?? []
        return LoginItem(id: Self.classicID(item), kind: .classicLoginItem, label: item.name, name: owner?.name ?? item.name,
                         program: item.url?.path(percentEncoded: false), ownerAppName: owner?.name ?? item.name,
                         ownerBundleID: owner?.bundleID, ownerAppURL: item.url, state: item.url == nil ? .unknown : .loaded,
                         programExists: ClassicLoginItemTarget.programExists(item, probe: targetProbe),
                         protection: LoginItemRules.protection(label: item.name, bundleIDs: ids, program: item.url?.path(percentEncoded: false)))
    }

    public static func classicID(_ item: ClassicLoginItem) -> String {
        "classic:\(item.itemID):" + item.name
    }

    /// The classic list entry behind a `.classicLoginItem` row (id "classic:<itemID>:<name>").
    public static func classicItem(from item: LoginItem) -> ClassicLoginItem? {
        guard item.kind == .classicLoginItem, item.id.hasPrefix("classic:") else { return nil }
        let rest = item.id.dropFirst("classic:".count)
        guard let colon = rest.firstIndex(of: ":"), let id = UInt32(rest[..<colon]) else { return nil }
        return ClassicLoginItem(itemID: id, name: String(rest[rest.index(after: colon)...]), url: item.ownerAppURL)
    }

    static func children(of folder: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? [])
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func modified(_ url: URL) -> Date? {
        var st = stat()
        guard lstat(url.path(percentEncoded: false), &st) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9)
    }

    static func bundleIdentifier(of bundle: URL) -> String? {
        let info = bundle.appending(path: "Contents/Info.plist")
        guard let data = try? Data(contentsOf: info),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return plist["CFBundleIdentifier"] as? String
    }

    // MARK: Plan

    @concurrent
    public func plan(_ requests: [LoginItemRequest]) async -> LoginItemsPlan {
        let ignore = (try? await ignoreStore.load()) ?? .empty(loadedAt: now())
        var steps: [LoginItemStep] = []
        var refused: [RefusedLoginItem] = []
        var candidates: [Candidate] = []
        var root: Result<AllowedRoot, Refusal>?
        var helperEnabled: Bool?
        var seen = Set<String>()
        for request in requests {
            let item = request.item
            guard seen.insert(item.id).inserted else { continue }
            func refuse(_ r: Refusal) { refused.append(RefusedLoginItem(item: item, action: request.action, refusal: r)) }
            if item.protection != nil { refuse(.denylisted(item.label)); continue }
            if item.kind == .appService { refuse(.privilegedTargetNotAllowed); continue }
            if item.kind.isSystemScope, !item.viaHelper || privileged == nil { refuse(.privilegedTargetNotAllowed); continue }
            guard item.allows(request.action) else { refuse(.changed("state")); continue }
            if let plist = item.plistURL, ignore.isIgnored(path: EngineEnvironment.normalized(plist.path(percentEncoded: false))) {
                refuse(.ignoredByUser)
                continue
            }
            if let id = item.ownerBundleID, ignore.isIgnored(bundleID: id) { refuse(.ignoredByUser); continue }
            if item.kind.isSystemScope {
                if helperEnabled == nil { helperEnabled = await privileged?.status().isEnabled == true }
                guard helperEnabled == true else { refuse(.privilegedTargetNotAllowed); continue }
                switch Self.systemStep(item, action: request.action, uid: uid, trashPath: trashPath, inode: plistInode) {
                case .success(let step): steps.append(step)
                case .failure(let r): refuse(r)
                }
                continue
            }
            switch request.action {
            case .disable:
                steps.append(LoginItemStep(item: item, action: .disable, bootsOut: true))
            case .enable:
                guard let plist = item.plistURL, Self.exists(plist) else { refuse(.vanished); continue }
                steps.append(LoginItemStep(item: item, action: .enable, bootsOut: false))
            case .remove:
                if item.kind == .classicLoginItem {
                    guard Self.classicItem(from: item) != nil else { refuse(.vanished); continue }
                    steps.append(LoginItemStep(item: item, action: .remove, bootsOut: false))
                    continue
                }
                guard let plist = item.plistURL else { refuse(.vanished); continue }
                if root == nil { root = policy.makeRoot(.library(.userLaunchAgents)) }
                switch root! {
                case .failure(let r): refuse(r)
                case .success(let allowed):
                    let origin = CandidateOrigin.application(bundleID: item.ownerBundleID, kind: .launchAgent)
                    switch policy.admit(plist, root: allowed, origin: origin, disposal: .moveToTrash, ignore: ignore) {
                    case .success(let candidate):
                        candidates.append(candidate)
                        let loaded = item.state == .running || item.state == .loaded
                        steps.append(LoginItemStep(item: item, action: .remove, bootsOut: loaded && item.isLoadedFromOwnPlist,
                                                   candidate: candidate))
                    case .failure(let r): refuse(r)
                    }
                }
            }
        }
        var disposalPlan: DisposalPlan?
        if !candidates.isEmpty {
            let planned = await disposal.plan(candidates, module: .performance, settings: settings())
            var refusedByKey: [LocationKey: Refusal] = [:]
            for r in planned.refused { refusedByKey[r.candidateID] = r.refusal }
            for c in planned.needsAdmin { refusedByKey[c.id] = .otherOwner }
            steps.removeAll { step in
                guard let candidate = step.candidate, let r = refusedByKey[candidate.id] else { return false }
                refused.append(RefusedLoginItem(item: step.item, action: step.action, refusal: r))
                return true
            }
            disposalPlan = planned
        }
        return LoginItemsPlan(runID: disposalPlan?.runID ?? UUID(), createdAt: now(), steps: steps, refused: refused,
                              disposal: disposalPlan)
    }

    static func exists(_ url: URL) -> Bool {
        var st = stat()
        return lstat(url.path(percentEncoded: false), &st) == 0 && (st.st_mode & S_IFMT) == S_IFREG
    }

    public static func regularFileInode(_ path: String) -> UInt64? {
        var st = stat()
        guard lstat(path, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG else { return nil }
        return UInt64(st.st_ino)
    }

    var trashPath: String { helperTrashPath ?? environment.homePath + "/.Trash" }

    /// The helper requests of one system-scope step, each run through HelperRules here exactly as the daemon will.
    /// A daemon is switched with `HelperRequest.launchd`; an agent of `/Library/LaunchAgents` is booted out of the
    /// user's session by the app (`bootsOut`), so only its remove asks the helper (the plist to the Trash). Shared with
    /// the fake world, so both plan the same requests under the same rules.
    public static func systemStep(_ item: LoginItem, action: LoginItemAction, uid: UInt32, trashPath: String,
                                  inode plistInode: (String) -> UInt64?) -> Result<LoginItemStep, Refusal> {
        guard let plistURL = item.plistURL else { return .failure(.vanished) }
        let plist = EngineEnvironment.normalized(plistURL.path(percentEncoded: false))
        if HelperRules.isProtectedLabel(item.label) { return .failure(.denylisted(item.label)) }
        let daemon = item.kind == .localLaunchDaemon
        let loaded = (item.state == .running || item.state == .loaded) && item.isLoadedFromOwnPlist
        func launchd(_ a: HelperLaunchdAction) -> HelperRequest { .launchd(action: a, label: item.label, plistPath: plist) }
        var requests: [HelperRequest] = []
        switch action {
        case .disable:
            if daemon { requests = [launchd(.bootout)] }
        case .enable:
            guard plistInode(plist) != nil else { return .failure(.vanished) }
            if daemon { requests = [launchd(.enable), launchd(.bootstrap)] }
        case .remove:
            guard let inode = plistInode(plist) else { return .failure(.vanished) }
            if daemon, loaded { requests.append(launchd(.bootout)) }
            requests.append(.trash(items: [HelperPath(path: plist, kind: .launchdPlist, inode: inode)], ownerUID: uid, trashPath: trashPath))
        }
        for request in requests {
            if let refusal = HelperClient.preflight(request) { return .failure(HelperRemover.refusal(refusal.reason, path: plist)) }
        }
        let bootsOut = action == .disable || (action == .remove && loaded)
        return .success(LoginItemStep(item: item, action: action, bootsOut: bootsOut, helperRequests: requests))
    }

    /// Why a helper reply is not a success, in the run's failure vocabulary; nil when every part of it succeeded.
    public static func helperFailure(_ outcome: HelperReply.Outcome, path: String, command: String) -> DisposalFailure? {
        switch outcome {
        case .ok, .entries:
            return nil
        case .items(let results):
            guard let bad = results.first(where: { $0.outcome != .done }) else { return results.isEmpty ? .refused(.vanished) : nil }
            switch bad.outcome {
            case .vanished: return .refused(.vanished)
            case .refused: return .refused(HelperRemover.refusal(bad.reason ?? "", path: path))
            case .failed, .done: return .error(.toolFailed(command: command, status: -1, stderr: bad.reason ?? "failed"))
            }
        case .refused(let reason):
            return .refused(HelperRemover.refusal(reason, path: path))
        case .failed(let reason, let status):
            return .error(.toolFailed(command: command, status: status ?? -1, stderr: reason))
        }
    }

    /// Sends one launchd request of a step through the helper (nil: done).
    private func helperLaunchd(_ step: LoginItemStep, _ action: HelperLaunchdAction) async -> DisposalFailure? {
        let plist = step.item.plistURL.map { EngineEnvironment.normalized($0.path(percentEncoded: false)) } ?? step.item.id
        guard let privileged else { return .refused(.privilegedTargetNotAllowed) }
        let request = step.helperRequests.first { if case .launchd(action, _, _) = $0 { true } else { false } }
            ?? .launchd(action: action, label: step.item.label, plistPath: plist)
        return Self.helperFailure(await privileged.perform(request), path: plist, command: "launchctl \(action.rawValue) (helper)")
    }

    // MARK: Execute

    public func execute(_ plan: LoginItemsPlan) -> AsyncStream<LoginItemsEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await self.run(plan) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ plan: LoginItemsPlan, emit: @Sendable (LoginItemsEvent) -> Void) async {
        let startedAt = now()
        var results: [String: LoginItemResult] = [:]
        var toolResults: [String: [ToolResult]] = [:]
        func report() {
            let ordered = plan.steps.compactMap { results[$0.id] }
            emit(.finished(LoginItemsReport(runID: plan.runID, startedAt: startedAt, finishedAt: now(), results: ordered)))
        }
        func settle(_ step: LoginItemStep, _ outcome: LoginItemOutcome, disposal: DisposalItemResult? = nil, restored: Bool = false,
                    failure: DisposalFailure? = nil, note: String? = nil) {
            let result = LoginItemResult(step: step, outcome: outcome, toolResults: toolResults[step.id] ?? [], disposal: disposal,
                                         jobRestored: restored, failure: failure, note: note)
            results[step.id] = result
            emit(.item(result))
        }
        emit(.started(total: plan.steps.count))
        guard !plan.isEmpty else { report(); return }
        let age = startedAt.timeIntervalSince(plan.createdAt)
        guard age <= Double(DisposalPlan.maxAge.components.seconds) else {
            for step in plan.steps { settle(step, .failed, failure: .refused(.planExpired)) }
            report()
            return
        }

        // 1. Boot out what is loaded from these plists (disable, and remove of a loaded item). A system daemon goes
        //    through the helper; a user or /Library/LaunchAgents job is booted out of the user's session by the app.
        var bootedOut: Set<String> = []
        for step in plan.steps where step.bootsOut {
            if Task.isCancelled { break }
            let isDaemon = step.item.kind == .localLaunchDaemon
            guard let plist = step.item.plistURL, let domain = step.item.domain else {
                settle(step, .skipped, note: "not a user job")
                continue
            }
            let inUserSession: Bool = if case .gui = domain { true } else { false }
            guard isDaemon || inUserSession else {
                settle(step, .skipped, note: "not a user job")
                continue
            }
            let check = await LaunchdJobControl.check(label: step.item.label, plistPath: plist.path(percentEncoded: false),
                                                      domain: domain, tools: tools)
            guard check == .loadedFromPlist else {
                if step.action == .disable {
                    settle(step, .skipped, note: check == .notLoaded ? "not loaded any more" : "loaded from another plist")
                }
                continue   // a remove goes on without the bootout: the plist is not what launchd runs
            }
            if isDaemon {
                if let failure = await helperLaunchd(step, .bootout) {
                    settle(step, .failed, failure: failure)
                } else {
                    bootedOut.insert(step.id)
                    if step.action == .disable { settle(step, .done) }
                }
                continue
            }
            let r = await LaunchdJobControl.bootOut(label: step.item.label, domain: domain, tools: tools)
            toolResults[step.id, default: []].append(r)
            if r.exitStatus == 0 {
                bootedOut.insert(step.id)
                if step.action == .disable { settle(step, .done) }
            } else {
                settle(step, .failed, failure: .error(.toolFailed(command: LaunchdJobControl.bootoutCommand, status: r.exitStatus, stderr: r.stderrTail)))
            }
        }
        // 2. Enables (a system daemon: enable, then bootstrap, through the helper).
        for step in plan.steps where step.action == .enable {
            if Task.isCancelled { break }
            if step.item.kind == .localLaunchDaemon {
                var failure = await helperLaunchd(step, .enable)
                if failure == nil { failure = await helperLaunchd(step, .bootstrap) }
                if let failure { settle(step, .failed, failure: failure) } else { settle(step, .done) }
                continue
            }
            guard let plist = step.item.plistURL, let domain = step.item.domain else { settle(step, .skipped); continue }
            let r = await tools.run(.launchctlBootstrap(domain: domain, plistPath: plist.path(percentEncoded: false)))
            toolResults[step.id, default: []].append(r)
            if r.exitStatus == 0 { settle(step, .done) }
            else if r.exitStatus == ToolRunner.Status.changedSinceReview { settle(step, .skipped, note: "plist gone") }
            else { settle(step, .failed, failure: .error(.toolFailed(command: "launchctl bootstrap", status: r.exitStatus, stderr: r.stderrTail))) }
        }
        // 3. The plists to the Trash, through the shared disposal engine (intent / result records, revalidation).
        let removing = plan.steps.filter { $0.action == .remove && $0.candidate != nil && results[$0.id] == nil }
        if !removing.isEmpty, !Task.isCancelled {
            var byCandidate: [LocationKey: DisposalItemResult] = [:]
            if var trashPlan = plan.disposal {
                let wanted = Set(removing.compactMap { $0.candidate?.id })
                trashPlan.items.removeAll { !wanted.contains($0.id) }
                if !trashPlan.items.isEmpty {
                    for await event in disposal.execute(trashPlan) {
                        if case .item(let r) = event { byCandidate[r.id] = r }
                    }
                }
            }
            for step in removing {
                guard let candidate = step.candidate else { continue }
                let r = byCandidate[candidate.id]
                if let r, r.outcome == .trashed || r.outcome == .removed {
                    settle(step, .done, disposal: r)
                } else {
                    var restored = false
                    if bootedOut.contains(step.id), let plist = step.item.plistURL, let domain = step.item.domain {
                        let back = await LaunchdJobControl.bootstrap(plistPath: plist.path(percentEncoded: false), domain: domain, tools: tools)
                        toolResults[step.id, default: []].append(back)
                        restored = back.exitStatus == 0
                    }
                    settle(step, .failed, disposal: r, restored: restored, failure: r?.failure ?? .refused(.vanished))
                }
            }
        }
        // 3b. System plists to the Trash through the helper; a booted-out job is bootstrapped back on failure.
        for step in plan.steps where step.helperTrash != nil && results[step.id] == nil {
            if Task.isCancelled { break }
            guard let request = step.helperTrash, let plistURL = step.item.plistURL else { continue }
            let plist = EngineEnvironment.normalized(plistURL.path(percentEncoded: false))
            let outcome = await privileged?.perform(request) ?? .refused(reason: "helper not enabled")
            if let failure = Self.helperFailure(outcome, path: plist, command: "helper trash") {
                var restored = false
                if bootedOut.contains(step.id), let domain = step.item.domain {
                    if step.item.kind == .localLaunchDaemon {
                        restored = await helperLaunchd(step, .bootstrap) == nil
                    } else {
                        let back = await LaunchdJobControl.bootstrap(plistPath: plist, domain: domain, tools: tools)
                        toolResults[step.id, default: []].append(back)
                        restored = back.exitStatus == 0
                    }
                }
                settle(step, .failed, restored: restored, failure: failure)
            } else {
                let trashed: String? = if case .items(let r) = outcome { r.first?.trashedPath } else { nil }
                let kind: ResourceKind = step.item.kind == .localLaunchDaemon ? .launchDaemon : .launchAgent
                let moved = DisposalItemResult(id: plist, origin: .application(bundleID: step.item.ownerBundleID, kind: kind), path: plist,
                                               method: .moveToTrash, outcome: .trashed, freedBytes: 0, trashedPath: trashed)
                settle(step, .done, disposal: moved)
            }
        }
        // 4. Classic login items: unregister (the app stays).
        for step in plan.steps where step.action == .remove && step.item.kind == .classicLoginItem && results[step.id] == nil {
            if Task.isCancelled { break }
            guard let classic, let item = Self.classicItem(from: step.item) else {
                settle(step, .failed, failure: .refused(.vanished))
                continue
            }
            switch classic.remove(item) {
            case .success: settle(step, .done)
            case .failure(let error): settle(step, .failed, failure: .error(error))
            }
        }
        for step in plan.steps where results[step.id] == nil { settle(step, .skipped, note: "cancelled") }
        Log.dispose.notice("login items run \(plan.runID.uuidString, privacy: .private): \(results.values.filter { $0.outcome == .done }.count, privacy: .private)/\(plan.steps.count, privacy: .private) done")
        report()
    }
}
