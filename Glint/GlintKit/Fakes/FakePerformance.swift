// GlintFakes · performance: maintenance tasks and login / background items over the fake world.
//
// Public API:
//   FakeMaintenance(world:timing:)      MaintenanceScanning: the purgeable report from the start-up volume's usage,
//                                       snapshots from sample.toolRows (.localSnapshots), DNS / Spotlight as "needs an
//                                       administrator"; a run deletes snapshots through FakeToolRunner (`.toolFails`:
//                                       the snapshot listing fails and every step fails).
//   FakeLoginItems(world:timing:)       LoginItemsManaging: the launchd plists of sample.launchdPlists (state from
//                                       FakeWorld.launchdJobs and the disabled list), app services from
//                                       sample.appServices, classic items from FakeWorld.classicLoginItems; plans admit
//                                       plists through FakeSafetyPolicy and runs boot out through FakeToolRunner, trash
//                                       through FakeDisposal and unregister through FakeClassicLoginItems, with the
//                                       live rules (LoginItemRules, LoginItem.availableActions). While the world's
//                                       helper is enabled the system-scope rows are actionable: plans come from
//                                       LoginItemsEngine.systemStep (the same HelperRules preflight), runs send the
//                                       daemon's launchd requests and the Trash moves through FakePrivileged.
//   FakeClassicLoginItems(world:)       ClassicLoginItemAccess over FakeWorld.classicLoginItems (`.toolFails`: remove
//                                       fails).
import Foundation
import GlintCore

public struct FakeMaintenance: MaintenanceScanning {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    public func scan() async -> MaintenanceScan {
        try? await timing.pause(2)
        let tools = FakeToolRunner(world: world)
        var tasks: [MaintenanceTask] = []
        for id in MaintenanceTaskID.allCases {
            switch id {
            case .purgeableSpace:
                let volume = world.sample.volumes.first { $0.isStartup } ?? world.sample.volumes[0]
                let usage = world.usage(of: volume)
                let report = PurgeableSpaceReport(volumePath: volume.mount, available: usage.available, availableImportant: usage.availableImportant)
                let availability: MaintenanceAvailability = world.has(.purgeableRecoveryUnavailable) ? .reportOnly
                    : report.purgeable == 0 ? .nothingToDo : .ready
                tasks.append(MaintenanceTask(id: id, availability: availability, purgeable: report))
            case .localSnapshots:
                do {
                    let snapshots = try await tools.list(.localSnapshots)
                        .map { LocalSnapshot(id: $0.id, name: $0.name, takenAt: LocalSnapshot.date(fromSnapshotDate: $0.id)) }
                        .sorted { $0.id < $1.id }
                    tasks.append(MaintenanceTask(id: id, availability: snapshots.isEmpty ? .nothingToDo : .ready, snapshots: snapshots))
                } catch {
                    tasks.append(MaintenanceTask(id: id, availability: .failed(error)))
                }
            case .flushDNSCache, .reindexSpotlight:
                tasks.append(MaintenanceTask(id: id, availability: world.helperStatus.isEnabled ? .ready : .needsAdministrator))
            }
        }
        world.advance(by: .milliseconds(300))
        return MaintenanceScan(scannedAt: world.now, tasks: tasks)
    }

    public func plan(_ selection: MaintenanceSelection) async -> MaintenancePlan {
        let tools = FakeToolRunner(world: world)
        var steps: [MaintenanceStep] = []
        var refused: [MaintenanceRefusal] = []
        var seen = Set<String>()
        for date in selection.snapshotDates where seen.insert(date).inserted {
            let command = ToolCommand.tmutilDeleteLocalSnapshot(date: date)
            do {
                let preview = try await tools.preview(command)
                if preview.affectedItems.isEmpty {
                    refused.append(MaintenanceRefusal(task: .localSnapshots, item: date, reason: "no longer listed"))
                } else {
                    steps.append(MaintenanceStep(id: "localSnapshots.\(date)", task: .localSnapshots, command: command,
                                                 affectedItems: preview.affectedItems, estimatedBytes: preview.estimatedBytes))
                }
            } catch {
                refused.append(MaintenanceRefusal(task: .localSnapshots, item: date, reason: "\(error)"))
            }
        }
        let volume = world.sample.volumes.first { $0.isStartup } ?? world.sample.volumes[0]
        for task in MaintenanceTaskID.allCases where selection.tasks.contains(task) {
            switch task {
            case .flushDNSCache, .reindexSpotlight:
                if world.helperStatus.isEnabled {
                    let request: HelperRequest = task == .flushDNSCache ? .flushDNSCache : .reindexSpotlight(volumePath: volume.mount)
                    steps.append(MaintenanceStep(id: task.rawValue, task: task, action: .privileged(request),
                                                 affectedItems: [task == .flushDNSCache ? "mDNSResponder" : volume.mount]))
                } else {
                    refused.append(MaintenanceRefusal(task: task, item: task.rawValue, reason: "helper not enabled"))
                }
            case .purgeableSpace:
                let purgeable = world.purgeableBytes(onVolumeAt: volume.mount)
                if !world.has(.purgeableRecoveryUnavailable), purgeable > 0 {
                    steps.append(MaintenanceStep(id: task.rawValue, task: task,
                                                 action: .recoverPurgeableSpace(volumePath: volume.mount, requestedBytes: purgeable),
                                                 affectedItems: [volume.mount], estimatedBytes: purgeable))
                } else {
                    refused.append(MaintenanceRefusal(task: task, item: volume.mount, reason: "nothing purgeable or recovery unavailable"))
                }
            case .localSnapshots:
                continue
            }
        }
        return MaintenancePlan(runID: world.nextUUID(), createdAt: world.now, steps: steps, refused: refused)
    }

    public func execute(_ plan: MaintenancePlan) -> AsyncStream<MaintenanceEvent> {
        let world = world
        return FakeStream.make(world: world, timing: timing) { out in
            let startedAt = world.now
            let tools = FakeToolRunner(world: world)
            var results: [MaintenanceStepResult] = []
            try await out.emit(.started(total: plan.steps.count))
            let expired = startedAt.timeIntervalSince(plan.createdAt) > Double(DisposalPlan.maxAge.components.seconds)
            for step in plan.steps {
                let result: MaintenanceStepResult
                if expired {
                    result = MaintenanceStepResult(step: step, outcome: .failed, note: "plan expired")
                } else {
                    switch step.action {
                    case .tool(let command):
                        let r = tools.execute(command)
                        let outcome: MaintenanceOutcome = r.exitStatus == 0 ? .done
                            : r.exitStatus == ToolRunner.Status.changedSinceReview ? .skipped : .failed
                        result = MaintenanceStepResult(step: step, outcome: outcome, tool: r, note: outcome == .skipped ? "changed since review" : nil)
                    case .privileged(let request):
                        switch await FakePrivileged(world: world).perform(request) {
                        case .ok, .items, .entries: result = MaintenanceStepResult(step: step, outcome: .done)
                        case .refused(let reason): result = MaintenanceStepResult(step: step, outcome: .skipped, note: reason)
                        case .failed(let reason, _): result = MaintenanceStepResult(step: step, outcome: .failed, note: reason)
                        }
                    case .recoverPurgeableSpace(let volume, let requested):
                        let recovery = FakePurgeableRecovery(world: world, timing: .instant)
                        if recovery.isAvailable {
                            let before = world.usage(of: world.volume(containing: volume)).available
                            var finished = false
                            for await progress in recovery.recover(volumePath: volume, requestedBytes: requested) { finished = progress.finished }
                            let after = world.usage(of: world.volume(containing: volume)).available
                            result = MaintenanceStepResult(step: step, outcome: finished ? .done : .skipped, freedBytes: max(0, after - before))
                        } else {
                            result = MaintenanceStepResult(step: step, outcome: .failed, note: "recovery unavailable")
                        }
                    }
                }
                results.append(result)
                try await out.emit(.step(result), pause: 3)
            }
            try await out.emit(.finished(MaintenanceReport(runID: plan.runID, startedAt: startedAt, finishedAt: world.now, results: results)))
        }
    }
}

public struct FakeClassicLoginItems: ClassicLoginItemAccess {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func list() -> [ClassicLoginItem]? { world.classicLoginItems }

    /// As the live service: the entry is found by id in the list as it is now, and its URL there must be accepted.
    public func remove(_ item: ClassicLoginItem, accepting: (URL?) -> Bool) -> Result<Void, GlintError> {
        if world.has(.toolFails) {
            return .failure(.toolFailed(command: "LSSharedFileListItemRemove", status: -1, stderr: "Operation not permitted"))
        }
        guard world.classicLoginItems.contains(where: { $0.itemID == item.itemID && accepting($0.url) }) else {
            return .failure(.notFound(path: item.name))
        }
        world.removeClassicLoginItem(item.itemID)
        return .success(())
    }
}

public struct FakeLoginItems: LoginItemsManaging {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    // MARK: Scan

    public func scan() async -> LoginItemsScan {
        try? await timing.pause(3)
        let scan = currentScan()
        world.advance(by: .milliseconds(400))
        return scan
    }

    /// The items as the world stands now (no pause): plists still in the tree, app services, classic items.
    func currentScan() -> LoginItemsScan {
        let tools = FakeToolRunner(world: world)
        let uid = world.sample.uid
        let gui = tools.domainState(.gui(uid: uid))
        let system = tools.domainState(.system)
        let apps = FakeAppCatalog(world: world, timing: timing).currentApps()
            .map { LoginItemRules.AppRef(url: $0.url, name: $0.name, bundleID: $0.bundleID) }
        let home = world.sample.home
        let helperEnabled = world.helperStatus.isEnabled
        var items: [LoginItem] = []
        for job in world.sample.launchdPlists {
            let path = FakePath.normalized(job.plistURL)
            guard let file = world.item(at: path) else { continue }   // removed by a run
            let kind: LoginItemKind = path.hasPrefix(home + "/Library/LaunchAgents/") ? .userLaunchAgent
                : path.hasPrefix("/Library/LaunchDaemons/") ? .localLaunchDaemon : .localLaunchAgent
            let state = (job.domain == .system ? system : gui).state(of: job.label)
            let loaded = world.launchdJobs.first { $0.label == job.label && $0.domain == job.domain }
            let program = job.program ?? job.firstArgument ?? job.bundleProgram
            let owner = LoginItemRules.owner(ofLabel: job.label, program: program, associated: job.associatedBundleIDs, among: apps)
            let ids = job.associatedBundleIDs + (owner?.bundleID.map { [$0] } ?? [])
            items.append(LoginItem(id: path, kind: kind, label: job.label, name: owner?.name ?? job.label, plistURL: job.plistURL,
                                   program: program, ownerAppName: owner?.name, ownerBundleID: owner?.bundleID, ownerAppURL: owner?.url,
                                   domain: job.domain, state: state,
                                   loadedFrom: state == .running || state == .loaded ? loaded?.plistPath : nil,
                                   isPlaceholder: job.isPlaceholder, programExists: job.programExists,
                                   protection: LoginItemRules.protection(label: job.label, bundleIDs: ids, program: program),
                                   modified: file.modified, viaHelper: helperEnabled))
        }
        for service in world.sample.appServices {
            let appPath = FakePath.normalized(service.appPath)
            guard let app = apps.first(where: { FakePath.normalized($0.url) == appPath }) else { continue }
            let domain: LaunchdDomain = service.kind == .daemon ? .system : .gui(uid: uid)
            var state = (domain == .system ? system : gui).state(of: service.label)
            if state == .notLoaded, gui.enabled.contains(service.label) { state = .loaded }
            let path = appPath + "/" + service.relativePath
            let isHelper = service.kind == .loginItemHelper
            items.append(LoginItem(id: "app:" + path, kind: .appService, label: service.label, name: app.name,
                                   plistURL: isHelper ? nil : URL(filePath: path), program: isHelper ? path : nil,
                                   ownerAppName: app.name, ownerBundleID: app.bundleID, ownerAppURL: app.url, domain: domain,
                                   state: state, programExists: true,
                                   protection: LoginItemRules.protection(label: service.label, bundleIDs: app.bundleID.map { [$0] } ?? [],
                                                                         program: nil)))
        }
        for classic in world.classicLoginItems {
            let owner = classic.url.flatMap { url in apps.first { FakePath.normalized($0.url) == FakePath.normalized(url) } }
            let ids = owner?.bundleID.map { [$0] } ?? []
            items.append(LoginItem(id: LoginItemsEngine.classicID(classic), kind: .classicLoginItem, label: classic.name,
                                   name: owner?.name ?? classic.name, program: classic.url?.path(percentEncoded: false),
                                   ownerAppName: owner?.name ?? classic.name, ownerBundleID: owner?.bundleID, ownerAppURL: classic.url,
                                   state: classic.url == nil ? .unknown : .loaded,
                                   programExists: ClassicLoginItemTarget.programExists(classic, probe: FakeToolRunner.targetProbe(world)),
                                   protection: LoginItemRules.protection(label: classic.name, bundleIDs: ids,
                                                                         program: classic.url?.path(percentEncoded: false))))
        }
        items.sort(by: LoginItem.displayOrder)
        var access: [LoginItemKind: RootAccess] = [:]
        for kind in LoginItemKind.allCases { access[kind] = .readable }
        return LoginItemsScan(scannedAt: world.now, items: items, access: access, classicListAvailable: true)
    }

    // MARK: Plan

    public func plan(_ requests: [LoginItemRequest]) async -> LoginItemsPlan {
        let ignore = (try? await FakeIgnoreStore(world: world).load()) ?? .empty(loadedAt: world.now)
        let safety = FakeSafetyPolicy(world: world)
        var steps: [LoginItemStep] = []
        var refused: [RefusedLoginItem] = []
        var candidates: [Candidate] = []
        var root: Result<AllowedRoot, Refusal>?
        var seen = Set<String>()
        for request in requests {
            let item = request.item
            guard seen.insert(item.id).inserted else { continue }
            func refuse(_ r: Refusal) { refused.append(RefusedLoginItem(item: item, action: request.action, refusal: r)) }
            if item.protection != nil { refuse(.denylisted(item.label)); continue }
            if item.kind == .appService { refuse(.privilegedTargetNotAllowed); continue }
            if item.kind.isSystemScope, !item.viaHelper || !world.helperStatus.isEnabled { refuse(.privilegedTargetNotAllowed); continue }
            guard item.allows(request.action) else { refuse(.changed("state")); continue }
            if let plist = item.plistURL, ignore.isIgnored(path: FakePath.normalized(plist)) { refuse(.ignoredByUser); continue }
            if let id = item.ownerBundleID, ignore.isIgnored(bundleID: id) { refuse(.ignoredByUser); continue }
            if item.kind.isSystemScope {
                let step = LoginItemsEngine.systemStep(item, action: request.action, uid: world.sample.uid,
                                                       trashPath: world.sample.home + "/.Trash",
                                                       inode: { path in world.item(at: path).flatMap { $0.isContainer ? nil : $0.inode } })
                switch step {
                case .success(let step): steps.append(step)
                case .failure(let r): refuse(r)
                }
                continue
            }
            switch request.action {
            case .disable:
                steps.append(LoginItemStep(item: item, action: .disable, bootsOut: true))
            case .enable:
                guard let plist = item.plistURL, world.item(at: FakePath.normalized(plist)) != nil else { refuse(.vanished); continue }
                steps.append(LoginItemStep(item: item, action: .enable, bootsOut: false))
            case .remove:
                if item.kind == .classicLoginItem {
                    guard LoginItemsEngine.classicItem(from: item) != nil else { refuse(.vanished); continue }
                    steps.append(LoginItemStep(item: item, action: .remove, bootsOut: false))
                    continue
                }
                guard let plist = item.plistURL else { refuse(.vanished); continue }
                if root == nil { root = safety.makeRoot(.library(.userLaunchAgents)) }
                switch root! {
                case .failure(let r): refuse(r)
                case .success(let allowed):
                    let origin = CandidateOrigin.application(bundleID: item.ownerBundleID, kind: .launchAgent)
                    switch safety.admit(plist, root: allowed, origin: origin, disposal: .moveToTrash, ignore: ignore) {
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
            let planned = await FakeDisposal(world: world, timing: timing).plan(candidates, module: .performance, settings: DisposalSettings())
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
        return LoginItemsPlan(runID: disposalPlan?.runID ?? world.nextUUID(), createdAt: world.now, steps: steps, refused: refused,
                              disposal: disposalPlan)
    }

    // MARK: Execute

    public func execute(_ plan: LoginItemsPlan) -> AsyncStream<LoginItemsEvent> {
        let world = world
        let timing = timing
        return FakeStream.make(world: world, timing: timing) { out in
            let startedAt = world.now
            let tools = FakeToolRunner(world: world)
            var results: [String: LoginItemResult] = [:]
            var toolResults: [String: [ToolResult]] = [:]
            func settle(_ step: LoginItemStep, _ outcome: LoginItemOutcome, disposal: DisposalItemResult? = nil, restored: Bool = false,
                        failure: DisposalFailure? = nil, note: String? = nil) async throws {
                let result = LoginItemResult(step: step, outcome: outcome, toolResults: toolResults[step.id] ?? [], disposal: disposal,
                                             jobRestored: restored, failure: failure, note: note)
                results[step.id] = result
                try await out.emit(.item(result), pause: 2)
            }
            func report() async throws {
                let ordered = plan.steps.compactMap { results[$0.id] }
                try await out.emit(.finished(LoginItemsReport(runID: plan.runID, startedAt: startedAt, finishedAt: world.now, results: ordered)))
            }
            try await out.emit(.started(total: plan.steps.count))
            guard !plan.isEmpty else { try await report(); return }
            if startedAt.timeIntervalSince(plan.createdAt) > Double(DisposalPlan.maxAge.components.seconds) {
                for step in plan.steps { try await settle(step, .failed, failure: .refused(.planExpired)) }
                try await report()
                return
            }
            let helper = FakePrivileged(world: world)
            func launchd(_ step: LoginItemStep, _ action: HelperLaunchdAction) async -> DisposalFailure? {
                let plist = step.item.plistURL.map(FakePath.normalized) ?? step.item.id
                let outcome = await helper.perform(.launchd(action: action, label: step.item.label, plistPath: plist))
                return LoginItemsEngine.helperFailure(outcome, path: plist, command: "launchctl \(action.rawValue) (helper)")
            }
            // 1. Boot out what is loaded from these plists (a system daemon through the helper).
            var bootedOut = Set<String>()
            for step in plan.steps where step.bootsOut {
                let isDaemon = step.item.kind == .localLaunchDaemon
                guard let plist = step.item.plistURL, let domain = step.item.domain else {
                    try await settle(step, .skipped, note: "not a user job")
                    continue
                }
                let inUserSession: Bool = if case .gui = domain { true } else { false }
                guard isDaemon || inUserSession else {
                    try await settle(step, .skipped, note: "not a user job")
                    continue
                }
                let loadedFrom = await tools.launchdJobPlistPath(domain: domain, label: step.item.label)
                guard loadedFrom.map(FakePath.normalized) == FakePath.normalized(plist) else {
                    if step.action == .disable {
                        try await settle(step, .skipped, note: loadedFrom == nil ? "not loaded any more" : "loaded from another plist")
                    }
                    continue
                }
                if isDaemon {
                    if let failure = await launchd(step, .bootout) {
                        try await settle(step, .failed, failure: failure)
                    } else {
                        bootedOut.insert(step.id)
                        if step.action == .disable { try await settle(step, .done) }
                    }
                    continue
                }
                let r = tools.execute(.launchctlBootout(domain: domain, label: step.item.label))
                toolResults[step.id, default: []].append(r)
                if r.exitStatus == 0 {
                    bootedOut.insert(step.id)
                    if step.action == .disable { try await settle(step, .done) }
                } else {
                    try await settle(step, .failed, failure: .error(.toolFailed(command: "launchctl bootout", status: r.exitStatus, stderr: r.stderrTail)))
                }
            }
            // 2. Enables.
            for step in plan.steps where step.action == .enable {
                if step.item.kind == .localLaunchDaemon {
                    var failure = await launchd(step, .enable)
                    if failure == nil { failure = await launchd(step, .bootstrap) }
                    if let failure { try await settle(step, .failed, failure: failure) } else { try await settle(step, .done) }
                    continue
                }
                guard let plist = step.item.plistURL, let domain = step.item.domain else { try await settle(step, .skipped); continue }
                let r = tools.execute(.launchctlBootstrap(domain: domain, plistPath: plist.path(percentEncoded: false)))
                toolResults[step.id, default: []].append(r)
                if r.exitStatus == 0 { try await settle(step, .done) }
                else { try await settle(step, .failed, failure: .error(.toolFailed(command: "launchctl bootstrap", status: r.exitStatus, stderr: r.stderrTail))) }
            }
            // 3. The plists to the Trash through the fake disposal (intent / result records, revalidation).
            let removing = plan.steps.filter { $0.action == .remove && $0.candidate != nil && results[$0.id] == nil }
            if !removing.isEmpty {
                var byCandidate: [LocationKey: DisposalItemResult] = [:]
                if var trashPlan = plan.disposal {
                    let wanted = Set(removing.compactMap { $0.candidate?.id })
                    trashPlan.items.removeAll { !wanted.contains($0.id) }
                    if !trashPlan.items.isEmpty {
                        for await event in FakeDisposal(world: world, timing: .instant).execute(trashPlan) {
                            if case .item(let r) = event { byCandidate[r.id] = r }
                        }
                    }
                }
                for step in removing {
                    guard let candidate = step.candidate else { continue }
                    let r = byCandidate[candidate.id]
                    if let r, r.outcome == .trashed || r.outcome == .removed {
                        try await settle(step, .done, disposal: r)
                    } else {
                        var restored = false
                        if bootedOut.contains(step.id), let plist = step.item.plistURL, let domain = step.item.domain {
                            let back = tools.execute(.launchctlBootstrap(domain: domain, plistPath: plist.path(percentEncoded: false)))
                            toolResults[step.id, default: []].append(back)
                            restored = back.exitStatus == 0
                        }
                        try await settle(step, .failed, disposal: r, restored: restored, failure: r?.failure ?? .refused(.vanished))
                    }
                }
            }
            // 3b. System plists to the Trash through the helper; a booted-out job comes back on failure.
            for step in plan.steps where step.helperTrash != nil && results[step.id] == nil {
                guard let request = step.helperTrash, let plistURL = step.item.plistURL else { continue }
                let plist = FakePath.normalized(plistURL)
                let outcome = await helper.perform(request)
                if let failure = LoginItemsEngine.helperFailure(outcome, path: plist, command: "helper trash") {
                    var restored = false
                    if bootedOut.contains(step.id), let domain = step.item.domain {
                        if step.item.kind == .localLaunchDaemon {
                            restored = await launchd(step, .bootstrap) == nil
                        } else {
                            let back = tools.execute(.launchctlBootstrap(domain: domain, plistPath: plist))
                            toolResults[step.id, default: []].append(back)
                            restored = back.exitStatus == 0
                        }
                    }
                    try await settle(step, .failed, restored: restored, failure: failure)
                } else {
                    let trashed: String? = if case .items(let r) = outcome { r.first?.trashedPath } else { nil }
                    let kind: ResourceKind = step.item.kind == .localLaunchDaemon ? .launchDaemon : .launchAgent
                    let moved = DisposalItemResult(id: plist, origin: .application(bundleID: step.item.ownerBundleID, kind: kind), path: plist,
                                                   method: .moveToTrash, outcome: .trashed, freedBytes: 0, trashedPath: trashed)
                    try await settle(step, .done, disposal: moved)
                }
            }
            // 4. Classic login items: unregister.
            let classic = FakeClassicLoginItems(world: world)
            for step in plan.steps where step.action == .remove && step.item.kind == .classicLoginItem && results[step.id] == nil {
                guard let item = LoginItemsEngine.classicItem(from: step.item) else {
                    try await settle(step, .failed, failure: .refused(.vanished))
                    continue
                }
                switch classic.remove(item) {
                case .success: try await settle(step, .done)
                case .failure(let error): try await settle(step, .failed, failure: .error(error))
                }
            }
            for step in plan.steps where results[step.id] == nil { try await settle(step, .skipped, note: "cancelled") }
            try await report()
        }
    }
}
