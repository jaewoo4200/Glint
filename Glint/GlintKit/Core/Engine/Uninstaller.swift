// GlintCore engine · Uninstaller: plans and runs an uninstall / reset / leftover removal.
//
// Per app, in order: revalidate → boot out the user's launchd jobs (only when launchctl reports the same plist) →
// quit the app and its helpers (5 s grace, then the app is skipped and its jobs bootstrapped again) → the
// privileged step FIRST for root-owned bundles, daemons and helpers (Finder's Trash with its own authorisation; no
// route = skipped) → the user's items through the shared DisposalEngine (Trash by default, permanent only for
// regenerable kinds when the safety net is off) → unregister the classic login items of the apps whose bundle went
// to the Trash (UninstallLoginItems) → `pkgutil --forget` → report. Nothing of an app that would not quit or whose
// privileged step failed is disposed.
import Darwin
import Foundation

public struct Uninstaller: Uninstalling {
    private let policy: SafetyPolicy
    private let environment: EngineEnvironment
    private let disposal: any Disposing
    private let processes: any AppProcessControlling
    private let tools: any ToolRunning
    private let log: any DeletionLogging
    private let ignoreStore: any IgnoreListStoring
    private let privileged: (any PrivilegedRemoving)?
    private let classic: (any ClassicLoginItemAccess)?
    private let settings: @Sendable () -> DisposalSettings
    private let now: @Sendable () -> Date
    private let quitTimeout: Duration
    private let regenerableDisposal: DisposalMethod

    /// Never touched in reset mode (the app keeps working afterwards).
    public static let keptOnReset: Set<ResourceKind> = [.bundle, .launchAgent, .launchDaemon, .privilegedHelper, .pkgReceipt]

    public init(policy: SafetyPolicy, environment: EngineEnvironment, disposal: any Disposing,
                processes: any AppProcessControlling, tools: any ToolRunning, log: any DeletionLogging,
                ignoreStore: any IgnoreListStoring, privileged: (any PrivilegedRemoving)? = nil,
                classic: (any ClassicLoginItemAccess)? = nil,
                settings: @escaping @Sendable () -> DisposalSettings = { DisposalSettings() },
                now: @escaping @Sendable () -> Date = { Date() }, quitTimeout: Duration = .seconds(5),
                regenerableDisposal: DisposalMethod = .moveToTrash) {
        self.policy = policy
        self.environment = environment
        self.disposal = disposal
        self.processes = processes
        self.tools = tools
        self.log = log
        self.ignoreStore = ignoreStore
        self.privileged = privileged
        self.classic = classic
        self.settings = settings
        self.now = now
        self.quitTimeout = quitTimeout
        self.regenerableDisposal = regenerableDisposal
    }

    // MARK: Plan

    @concurrent
    public func makePlan(_ selections: [UninstallSelection], mode: UninstallMode) async -> UninstallPlan {
        let ignore = (try? await ignoreStore.load()) ?? .empty(loadedAt: now())
        let running = Set(await processes.runningApps().compactMap { $0.bundleURL.map(Self.canonical) })
        var toQuit: [InstalledApp] = []
        var bootouts: [LaunchdJob] = []
        var privilegedItems: [PrivilegedItem] = []
        var candidates: [Candidate] = []
        var refused: [RefusedItem] = []
        var receipts: [String] = []

        for selection in selections {
            let subjectID = Self.id(of: selection.subject)
            if case .app(let app) = selection.subject, mode != .leftovers,
               running.contains(Self.canonical(app.url)) || running.contains(Self.canonical(app.resolvedURL)) {
                toQuit.append(app)
            }
            // The ignore list covers the whole app: an ignored bundle id refuses every one of its items, and the
            // owner hint lets the disposal engine re-check both the ignore list and the running owner at execute.
            let subjectIgnored: Bool = switch selection.subject {
            case .app(let app): (app.bundleID.map(ignore.isIgnored(bundleID:)) ?? false) || ignore.isIgnored(path: Self.canonical(app.url))
            case .leftover(let group): ignore.isIgnored(bundleID: group.id)
            }
            let ownerHint = Self.ownerHint(of: selection.subject)
            for resource in selection.resources {
                if mode == .reset, Self.keptOnReset.contains(resource.kind) { continue }
                if mode == .leftovers, resource.kind == .bundle { continue }
                if resource.location?.isReportOnly == true { continue }
                if subjectIgnored {
                    refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: .ignoredByUser))
                    continue
                }
                if let refusal = resource.refusal ?? (resource.tccProtected ? .needsFullDiskAccess : nil) {
                    refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: refusal))
                    continue
                }
                if resource.kind == .pkgReceipt {
                    receipts.append(resource.evidence.first?.detail ?? ((resource.id as NSString).lastPathComponent as NSString).deletingPathExtension)
                    continue
                }
                let origin = Self.origin(of: selection.subject, kind: resource.kind)
                guard let rootKind = rootKind(for: resource) else {
                    refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: .notBeneathRoot))
                    continue
                }
                let root: AllowedRoot
                switch policy.makeRoot(rootKind) {
                case .success(let r): root = r
                case .failure(let r):
                    refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: r))
                    continue
                }
                // Everything an uninstall removes goes to the Trash, caches included, so Put Back restores the whole
                // app; `regenerableDisposal` exists for tests that must stay out of the real Trash.
                let method: DisposalMethod = resource.kind.isRegenerable ? regenerableDisposal : .moveToTrash
                switch policy.admit(resource.url, root: root, origin: origin, disposal: method, ignore: ignore) {
                case .success(var candidate):
                    if let bytes = resource.bytes { candidate.allocatedBytes = bytes }
                    candidate.ownerHint = ownerHint
                    candidates.append(candidate)
                    if resource.kind == .launchAgent, let job = Self.userJob(at: resource.url) { bootouts.append(job) }
                case .failure(.otherOwner):
                    // The privileged route skips admit, so the ignore list is applied here by hand.
                    let path = EngineEnvironment.normalized(resource.url.path(percentEncoded: false))
                    if ignore.isIgnored(path: path) {
                        refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: .ignoredByUser))
                    } else if let beneath = ignore.ignoredDescendant(of: path) {
                        refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: .containsIgnored(beneath)))
                    } else if let kind = Self.privilegedKind(resource, root: root),
                              var candidate = privilegedCandidate(resource, root: root, origin: origin) {
                        candidate.ownerHint = ownerHint
                        privilegedItems.append(PrivilegedItem(appID: subjectID, candidate: candidate, kind: kind))
                    } else {
                        refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: .privilegedTargetNotAllowed))
                    }
                case .failure(let r):
                    refused.append(RefusedItem(candidateID: resource.id, path: resource.id, refusal: r))
                }
            }
        }
        var userDisposal = await disposal.plan(candidates, module: .applications, settings: settings())
        userDisposal.refused += refused
        let entries = mode == .uninstall ? classic?.list() : nil
        let loginItems = classicLoginItems(entries, of: selections, mode: mode, userDisposal: userDisposal, privileged: privilegedItems)
        return UninstallPlan(runID: userDisposal.runID, mode: mode, selections: selections, toQuit: toQuit,
                             bootouts: bootouts, privileged: privilegedItems, userDisposal: userDisposal,
                             privilegedRoute: privilegedItems.isEmpty ? nil : privileged?.route, receiptsToForget: receipts,
                             estimatedBytes: userDisposal.estimatedBytes + privilegedItems.reduce(0) { $0 + $1.candidate.allocatedBytes },
                             loginItems: loginItems,
                             loginItemsUnknown: UninstallLoginItems.isUnknown(entries, classic: classic, mode: mode))
    }

    /// The classic "open at login" entries of the apps whose bundle this plan really moves. A list LaunchServices
    /// will not give is logged and marked on the plan (`loginItemsUnknown`): the plan then holds no entries, the run
    /// leaves them registered and says so in its notes.
    private func classicLoginItems(_ entries: [ClassicLoginItem]?, of selections: [UninstallSelection], mode: UninstallMode,
                                   userDisposal: DisposalPlan, privileged: [PrivilegedItem]) -> [UninstallLoginItem] {
        if UninstallLoginItems.isUnknown(entries, classic: classic, mode: mode) {
            Log.dispose.error("uninstall plan: the classic login-item list could not be read; entries of these apps stay registered")
        }
        let disposed = Set((userDisposal.items.map(\.candidate.path) + privileged.map(\.candidate.path)).map(EngineEnvironment.normalized))
        return UninstallLoginItems.planned(selections, mode: mode, entries: entries, disposedPaths: disposed)
    }

    // MARK: Execute

    public func execute(_ plan: UninstallPlan) -> AsyncStream<UninstallEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await self.run(plan) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ plan: UninstallPlan, emit: @Sendable (UninstallEvent) -> Void) async {
        var toolResults: [ToolResult] = []
        var skipped: [SkippedApp] = []
        var skippedIDs: Set<String> = []
        var notes: [String] = []
        var bootedOut: [LaunchdJob] = []
        /// Puts an app's booted-out jobs back; called whenever an app is skipped after step 1.
        func restoreJobs(of appID: String) async {
            for job in bootedOut where Self.owner(of: job.plistURL.path(percentEncoded: false), in: plan) == appID {
                toolResults.append(await tools.run(.launchctlBootstrap(domain: job.domain, plistPath: job.plistURL.path(percentEncoded: false))))
            }
        }
        func skip(_ appID: String, _ reason: String) async {
            guard skippedIDs.insert(appID).inserted else { return }
            let s = SkippedApp(appID: appID, reason: reason)
            skipped.append(s)
            emit(.appSkipped(s))
            await restoreJobs(of: appID)
        }

        emit(.stage(.revalidating))
        // Never stop a job, quit its app, or send an unlogged privileged request to Finder/the helper.
        var logged: [PrivilegedItem] = []
        if privileged == nil {
            // Skip the entire app before quitting it or touching its jobs.
            for item in plan.privileged { await skip(item.appID, UninstallToken.privilegedUnavailable) }
        } else {
            for item in plan.privileged where !skippedIDs.contains(item.appID) {
                do {
                    try await log.append(record(item, plan: plan, phase: .intent))
                    logged.append(item)
                } catch {
                    HistoryWriteWarning.report()
                    await skip(item.appID, UninstallToken.historyUnavailable)
                }
            }
        }
        // 1. Boot out the user's jobs that are really loaded from these plists.
        if !plan.bootouts.isEmpty {
            emit(.stage(.bootingOut))
            for job in plan.bootouts {
                guard case .gui = job.domain else { continue }
                guard let owner = Self.owner(of: job.plistURL.path(percentEncoded: false), in: plan),
                      !skippedIDs.contains(owner) else { continue }
                let bootout = await LaunchdJobControl.bootOutIfLoaded(label: job.label, plistPath: job.plistURL.path(percentEncoded: false),
                                                                      domain: job.domain, tools: tools)
                guard let result = bootout.result else { continue }
                toolResults.append(result)
                if bootout.failed {
                    await skip(owner, UninstallToken.bootoutFailed)
                } else if bootout.bootedOut {
                    bootedOut.append(job)
                }
            }
        }
        // 2. Quit the apps, including one that started after the plan was made; an app that stays running is
        //    skipped and its jobs come back.
        var toQuit = plan.toQuit
        if plan.mode != .leftovers {
            let runningNow = Set(await processes.runningApps().compactMap { $0.bundleURL.map(Self.canonical) })
            for selection in plan.selections {
                guard case .app(let app) = selection.subject, !toQuit.contains(where: { $0.id == app.id }),
                      runningNow.contains(Self.canonical(app.url)) || runningNow.contains(Self.canonical(app.resolvedURL)) else { continue }
                toQuit.append(app)
            }
        }
        if !toQuit.isEmpty {
            emit(.stage(.quitting))
            for app in toQuit {
                guard !skippedIDs.contains(app.id) else { continue }
                let outcome = await processes.quit(bundle: app.url, timeout: quitTimeout)
                switch outcome {
                case .quit, .notRunning:
                    let helpers = await processes.processes(inside: app.resolvedURL)
                    if !helpers.isEmpty { await processes.terminateHelpers(helpers.map(\.pid)) }
                case .timedOut, .refused:
                    await skip(app.id, outcome == .timedOut ? UninstallToken.quitTimedOut : UninstallToken.quitRefused)
                }
            }
        }
        // 3. The privileged step, before anything else of those apps.
        var privilegedResults: [DisposalItemResult] = []
        // Close earlier intents for any app skipped during preflight, bootout or quit.
        for item in logged where skippedIDs.contains(item.appID) {
            var skippedRecord = record(item, plan: plan, phase: .result)
            skippedRecord.outcome = .skipped
            do { try await log.append(skippedRecord) } catch { HistoryWriteWarning.report() }
        }
        let privilegedItems = plan.privileged.filter { !skippedIDs.contains($0.appID) }
        if !privilegedItems.isEmpty {
            emit(.stage(.privileged))
            if let privileged {
                privilegedResults = await privileged.trash(privilegedItems)
                for (index, item) in privilegedItems.enumerated() {
                    guard index < privilegedResults.count, privilegedResults[index].id == item.candidate.id else {
                        // Unknown outcome: retain the unresolved intent and surface it for manual review.
                        HistoryWriteWarning.report()
                        await skip(item.appID, UninstallToken.privilegedFailed)
                        continue
                    }
                    let result = privilegedResults[index]
                    do { try await log.append(record(item, plan: plan, phase: .result, result: result)) } catch {
                        privilegedResults[index].historyWriteFailed = true
                        if !notes.contains(UninstallToken.historyUnavailable) { notes.append(UninstallToken.historyUnavailable) }
                        HistoryWriteWarning.report()
                    }
                    if result.outcome != .trashed && result.outcome != .removed { await skip(item.appID, UninstallToken.privilegedFailed) }
                    else if item.kind == .launchdPlist, !notes.contains(UninstallToken.daemonStillLoadedUntilRestart) {
                        notes.append(UninstallToken.daemonStillLoadedUntilRestart)
                    }
                }
            } else {
                for item in privilegedItems { await skip(item.appID, UninstallToken.privilegedUnavailable) }
            }
        }
        // 4. The user's items.
        emit(.stage(.trashing))
        var userPlan = plan.userDisposal
        userPlan.items.removeAll { item in Self.owner(of: item.candidate.id, in: plan).map(skippedIDs.contains) ?? false }
        var report: DisposalReport
        if userPlan.items.isEmpty {
            let at = now()
            report = DisposalReport(runID: plan.runID, module: .applications, startedAt: at, finishedAt: at, results: [],
                                    freedBytes: 0, trashedBytes: 0)
        } else {
            report = DisposalReport(runID: plan.runID, module: .applications, startedAt: now(), finishedAt: now(), results: [],
                                    freedBytes: 0, trashedBytes: 0)
            for await event in disposal.execute(userPlan) {
                emit(.disposal(event))
                if case .finished(let r) = event { report = r }
            }
        }
        // 4b. Classic login items of the apps whose bundle this run moved to the Trash (never in reset mode: nothing
        //     is planned there).
        let moved = UninstallLoginItems.trashedBundles(plan, disposal: report, privileged: privilegedResults)
        let loginItemResults = await UninstallLoginItems.unregister(plan, moved: moved, skipped: skippedIDs, classic: classic,
                                                                    log: log, now: now)
        if let note = UninstallLoginItems.note(for: loginItemResults) { notes.append(note) }
        if let note = UninstallLoginItems.unknownListNote(plan, moved: moved), !notes.contains(note) { notes.append(note) }
        // 5. Receipts.
        let receipts = plan.receiptsToForget.filter { id in
            Self.owner(ofReceipt: id, in: plan).map { !skippedIDs.contains($0) } ?? true
        }
        if !receipts.isEmpty {
            emit(.stage(.forgettingReceipts))
            for id in receipts {
                let result = await tools.run(.pkgutilForget(packageID: id))
                toolResults.append(result)
                if result.exitStatus != 0, !notes.contains(UninstallToken.receiptNeedsAdmin) { notes.append(UninstallToken.receiptNeedsAdmin) }
            }
        }
        // 6. Report.
        emit(.stage(.rescanning))
        var completed: [String] = []
        for selection in plan.selections {
            let id = Self.id(of: selection.subject)
            guard !skippedIDs.contains(id) else { continue }
            completed.append(id)
            if plan.mode != .reset, selection.resources.contains(where: { $0.kind == .launchAgent }),
               !notes.contains(UninstallToken.openLoginItemsSettings) {
                notes.append(UninstallToken.openLoginItemsSettings)
            }
        }
        emit(.finished(UninstallReport(runID: plan.runID, mode: plan.mode, completedApps: completed, skippedApps: skipped,
                                       disposal: report, privilegedResults: privilegedResults, toolResults: toolResults,
                                       notes: notes, loginItemResults: loginItemResults)))
    }

    // MARK: Helpers

    func rootKind(for resource: AppResource) -> RootKind? {
        if let location = resource.location { return .library(location) }
        return Self.appFolder(containing: resource.url, home: environment.homePath).map(RootKind.appFolder)
    }

    /// The app folder a bundle sits in (the deepest matching folder).
    public static func appFolder(containing url: URL, home: String) -> AppFolder? {
        let path = EngineEnvironment.normalized(url.path(percentEncoded: false))
        let folders: [(AppFolder, String)] = [
            (.setapp, "/Applications/Setapp"), (.userSetapp, home + "/Applications/Setapp"),
            (.jetbrainsToolbox, home + "/Applications/JetBrains Toolbox"),
            (.steam, home + "/Library/Application Support/Steam/steamapps/common"),
            (.userApplications, home + "/Applications"), (.applications, "/Applications"),
        ]
        return folders.first { path.hasPrefix($0.1 + "/") }?.0
    }

    public static func privilegedKind(_ resource: AppResource, root: AllowedRoot) -> PrivilegedTargetKind? {
        switch resource.kind {
        case .bundle:
            guard case .appFolder(.applications) = root.kind, resource.url.pathExtension == "app" else { return nil }
            let relative = EngineEnvironment.components(EngineEnvironment.normalized(resource.url.path(percentEncoded: false)))
                .dropFirst(EngineEnvironment.components(root.canonicalPath).count)
            return relative.count <= 2 ? .appBundle : nil
        case .launchDaemon, .launchAgent:
            return resource.location?.domain == .local && resource.url.pathExtension == "plist" ? .launchdPlist : nil
        case .privilegedHelper:
            return resource.location == .privilegedHelperTools ? .privilegedHelper : nil
        default:
            return nil
        }
    }

    /// A candidate for the privileged route: no admit (the route works on paths as root), only a fingerprint so the
    /// route can refuse a swapped item.
    func privilegedCandidate(_ resource: AppResource, root: AllowedRoot, origin: CandidateOrigin) -> Candidate? {
        let path = EngineEnvironment.normalized(resource.url.path(percentEncoded: false))
        let rootComponents = EngineEnvironment.components(root.canonicalPath)
        let components = EngineEnvironment.components(path)
        guard components.count > rootComponents.count, Array(components.prefix(rootComponents.count)) == rootComponents else { return nil }
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let fingerprint = Fingerprint(stat: st, fsid: root.volume.fsid)
        return Candidate(id: path, origin: origin, root: root, relativeComponents: Array(components.dropFirst(rootComponents.count)),
                         fingerprint: fingerprint, allocatedBytes: resource.bytes ?? fingerprint.allocatedBytes, newestModification: nil,
                         cloud: .local, preferredDisposal: .moveToTrash, ownerHint: nil, needsAdmin: true)
    }

    static func userJob(at plistURL: URL) -> LaunchdJob? {
        let job = LibraryIndexer.launchdJob(plistURL: plistURL, domain: .gui(uid: getuid()))
        return job.isPlaceholder ? nil : job
    }

    func record(_ item: PrivilegedItem, plan: UninstallPlan, phase: DeletionPhase, result: DisposalItemResult? = nil) -> DeletionRecord {
        DeletionRecord(ts: now(), runID: plan.runID, phase: phase, module: .applications, origin: item.candidate.origin,
                       path: item.candidate.path, fingerprint: item.candidate.fingerprint, bytes: item.candidate.allocatedBytes,
                       method: .moveToTrash, outcome: result?.outcome, trashedPath: result?.trashedPath,
                       freedBytes: result?.freedBytes ?? 0, error: result?.failure.map { "\($0)" })
    }

    /// Who might still be using the files: the app's own and embedded ids, its name and executable; for a leftover
    /// group, the orphan id. The disposal engine refuses an item whose owner is running when the batch reaches it.
    static func ownerHint(of subject: UninstallSubject) -> OwnerHint {
        switch subject {
        case .app(let app):
            OwnerHint(bundleIDs: ([app.bundleID].compactMap { $0 } + app.embeddedBundleIDs).map { $0.lowercased() },
                      appNames: [app.name], executableNames: app.executableName.map { [$0] } ?? [])
        case .leftover(let group):
            OwnerHint(bundleIDs: [group.id])
        }
    }

    static func origin(of subject: UninstallSubject, kind: ResourceKind) -> CandidateOrigin {
        switch subject {
        case .app(let app): .application(bundleID: app.bundleID, kind: kind)
        case .leftover(let group): .leftover(ownerID: group.id, kind: kind)
        }
    }

    static func id(of subject: UninstallSubject) -> String {
        switch subject {
        case .app(let app): app.id
        case .leftover(let group): group.id
        }
    }

    static func canonical(_ url: URL) -> String {
        EngineEnvironment.normalized(url.resolvingSymlinksInPath().path(percentEncoded: false))
    }

    /// Which selection a resource path came from.
    static func owner(of path: String, in plan: UninstallPlan) -> String? {
        let normalized = EngineEnvironment.normalized(path)
        return plan.selections.first { $0.resources.contains { EngineEnvironment.normalized($0.id) == normalized } }.map { id(of: $0.subject) }
    }

    static func owner(ofReceipt id: String, in plan: UninstallPlan) -> String? {
        plan.selections.first { $0.resources.contains { $0.kind == .pkgReceipt && $0.evidence.first?.detail == id } }.map { Self.id(of: $0.subject) }
    }
}
