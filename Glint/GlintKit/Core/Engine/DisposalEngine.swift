// GlintCore engine · DisposalEngine: the one implementation of Disposing. Single-flight, intent/result records
// around every item, the safety policy re-run through an open descriptor right before each action. Items of a
// helper-backed category (Candidate.helperKind) are planned for the privileged helper when it is enabled: the
// engine writes the same records and sends one typed request per plan; HelperRules re-check every path there.
// A plist of a launchd-job category (GlintJunkCatalog.launchdJobCategories: 정리's broken LaunchAgents) is booted out
// first when launchd runs the job from this very plist, and bootstrapped back if the Trash step then fails
// (LaunchdJobControl, the rule LoginItemsEngine uses).
import Darwin
import Foundation

public actor DisposalEngine: Disposing {
    private let policy: SafetyPolicy
    private let ignoreStore: any IgnoreListStoring
    private let log: any DeletionLogging
    private let runningApps: any RunningAppsProviding
    private let tools: (any ToolRunning)?
    private let privileged: (any PrivilegedRunning)?
    private let now: @Sendable () -> Date
    private let uid: UInt32
    private let trash: TrashStep
    private let installerReview: InstallerReviewFactory?
    private let currentPreset: (@Sendable () -> CleanupPreset)?

    private var running = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    /// The move of an opened item to the Trash (tests replace it so nothing reaches a real Trash).
    public typealias TrashStep = @Sendable (borrowing DisposalTarget, String) -> Result<Remover.TrashOutcome, Remover.TrashFailure>

    /// - Parameters:
    ///   - uid: the user whose gui domain a launchd-job plist's job is booted out of.
    ///   - trash: the Trash step (default `Remover.stageAndTrash`).
    public init(policy: SafetyPolicy, ignoreStore: any IgnoreListStoring, log: any DeletionLogging,
                runningApps: any RunningAppsProviding = NoRunningApps(), tools: (any ToolRunning)? = nil,
                privileged: (any PrivilegedRunning)? = nil, now: @escaping @Sendable () -> Date = { Date() },
                installerReview: InstallerReviewFactory? = nil,
                currentPreset: (@Sendable () -> CleanupPreset)? = nil,
                uid: UInt32 = getuid(), trash: @escaping TrashStep = { Remover.stageAndTrash($0, stagingName: $1) }) {
        self.currentPreset = currentPreset
        self.installerReview = installerReview
        self.uid = uid
        self.trash = trash
        self.policy = policy
        self.ignoreStore = ignoreStore
        self.log = log
        self.runningApps = runningApps
        self.tools = tools
        self.privileged = privileged
        self.now = now
    }

    // MARK: Plan

    public func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan {
        var items: [PlannedDisposal] = []
        var refused: [RefusedItem] = []
        var needsAdmin: [Candidate] = []
        var estimated: ByteCount = 0
        var trashBound: ByteCount = 0
        let helperEnabled = candidates.contains { $0.helperKind != nil } ? await privileged?.status().isEnabled == true : false
        let protection = candidates.contains(where: TrashProtection.applies)
            ? TrashProtection(await log.readHistory(days: 30)) : nil
        for c in candidates {
            if c.cloud == .synced { refused.append(RefusedItem(candidateID: c.id, path: c.path, refusal: .cloudSynced)); continue }
            // Not downloaded: refused everywhere but in an iCloud trash, where unlinking it is the point (and never downloads it).
            if c.cloud == .dataless, !ICloudTrashRule.permitsCloudOnly(c, home: policy.environment.homePath) {
                refused.append(RefusedItem(candidateID: c.id, path: c.path, refusal: .notDownloaded))
                continue
            }
            if TrashProtection.applies(c), protection?.permits(c) != true {
                refused.append(RefusedItem(candidateID: c.id, path: c.path, refusal: .protectedUserData("trashHistory")))
                continue
            }
            if let kind = c.helperKind {
                guard helperEnabled, HelperRules.checkRemove(HelperPath(path: policy.environment.systemPath(c.path), kind: kind, inode: c.fingerprint.inode)) == nil else {
                    needsAdmin.append(c)
                    continue
                }
                items.append(PlannedDisposal(candidate: c, method: .removePermanently, route: .helper(kind)))
                estimated += c.allocatedBytes
                continue
            }
            if c.needsAdmin { needsAdmin.append(c); continue }
            var method = c.preferredDisposal
            if settings.alwaysTrash, !c.mustRemovePermanently, case .removePermanently = method { method = .moveToTrash }
            items.append(PlannedDisposal(candidate: c, method: method))
            estimated += c.allocatedBytes
            if case .moveToTrash = method { trashBound += c.allocatedBytes }
        }
        return DisposalPlan(runID: UUID(), module: module, createdAt: now(), items: items, refused: refused,
                            needsAdmin: needsAdmin, cloudSynced: [], estimatedBytes: estimated, trashBoundBytes: trashBound)
    }

    // MARK: Single flight

    private func acquire() async {
        while running {
            await withCheckedContinuation { waiters.append($0) }
        }
        running = true
    }

    private func release() {
        running = false
        let w = waiters
        waiters.removeAll()
        for c in w { c.resume() }
    }

    public func waitUntilIdle() async {
        while running {
            await withCheckedContinuation { waiters.append($0) }
        }
    }

    public nonisolated var recordsToolActions: Bool { true }

    public func missingTrashEntries(_ records: [DeletionRecord]) async -> Set<DeletionRecord> {
        var missing = Set<DeletionRecord>()
        for record in records {
            if Task.isCancelled { break }
            guard let path = record.trashedPath else { continue }
            var st = stat()
            if lstat(path, &st) == 0 {
                if !Self.sameTrashItem(st, record.fingerprint) { missing.insert(record) }
            } else if errno == ENOENT || errno == ENOTDIR {
                missing.insert(record)
            }
            // A denied lookup is not evidence of deletion. Keep the access/retry UI available.
        }
        return missing
    }

    private static func sameTrashItem(_ st: stat, _ fingerprint: Fingerprint) -> Bool {
        let birth = Int64(st.st_birthtimespec.tv_sec) * 1_000_000_000 + Int64(st.st_birthtimespec.tv_nsec)
        return st.st_ino == fingerprint.inode && st.st_mode & S_IFMT == fingerprint.fileType
            && (fingerprint.birthtimeNanoseconds == 0 || fingerprint.birthtimeNanoseconds == birth)
    }

    // MARK: Execute

    public nonisolated func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task { await self.run(plan, continuation: continuation) }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ plan: DisposalPlan, continuation: AsyncStream<DisposalEvent>.Continuation) async {
        await acquire()
        defer { release(); continuation.finish() }
        let startedAt = now()
        continuation.yield(.started(total: plan.items.count))
        var results: [DisposalItemResult] = []
        var freed: ByteCount = 0
        var trashed: ByteCount = 0

        func finish() {
            let report = DisposalReport(runID: plan.runID, module: plan.module, startedAt: startedAt, finishedAt: now(),
                                        results: results, freedBytes: freed, trashedBytes: trashed)
            continuation.yield(.finished(report))
        }
        func emit(_ r: DisposalItemResult, trashedBytes: ByteCount = 0) {
            results.append(r)
            freed += r.freedBytes
            trashed += trashedBytes
            continuation.yield(.item(r))
            continuation.yield(.progress(DisposalProgress(completed: results.count, total: plan.items.count,
                                                          currentPath: r.path, freedBytes: freed, trashedBytes: trashed)))
        }
        func failAll(_ failure: DisposalFailure, outcome: DisposalOutcome = .failed) {
            for item in plan.items {
                emit(DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path,
                                        method: item.method, outcome: outcome, freedBytes: 0, failure: failure))
            }
        }

        guard !plan.items.isEmpty else { finish(); return }
        if now().timeIntervalSince(plan.createdAt) > Double(DisposalPlan.maxAge.components.seconds) {
            failAll(.refused(.planExpired), outcome: .skipped)
            finish()
            return
        }
        let ignore: IgnoreMatcher
        do {
            ignore = try await ignoreStore.load()
        } catch {
            failAll(.error(error))
            finish()
            return
        }

        // Recheck once inside the single-flight execution, after the user confirmed.
        let protection = plan.items.contains { TrashProtection.applies($0.candidate) }
            ? TrashProtection(await log.readHistory(days: 30)) : nil
        var permitsInstaller: InstallerReview?
        let keeperMemo = DigestMemo()
        var helperItems: [PlannedDisposal] = []
        for item in plan.items {
            if Task.isCancelled {
                emit(DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path,
                                        method: item.method, outcome: .skipped, freedBytes: 0,
                                        failure: .error(.cancelled)))
                continue
            }
            if case .installer(let kind) = item.candidate.origin, kind != .zip, let installerReview {
                if permitsInstaller == nil { permitsInstaller = installerReview() }
                guard permitsInstaller?(URL(filePath: item.candidate.path)) == true else {
                    emit(DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path,
                                            method: item.method, outcome: .skipped, freedBytes: 0,
                                            failure: .refused(.protectedUserData("installerEvidence"))))
                    continue
                }
            }
            if let preset = currentPreset?(), !preset.allows(item) {
                emit(DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path,
                                        method: item.method, outcome: .skipped, freedBytes: 0,
                                        failure: .refused(.protectedUserData("cleanupPreset"))))
                continue
            }
            if TrashProtection.applies(item.candidate), protection?.permits(item.candidate) != true {
                emit(DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path,
                                        method: item.method, outcome: .skipped, freedBytes: 0,
                                        failure: .refused(.protectedUserData("trashHistory"))))
                continue
            }
            if case .helper = item.route { helperItems.append(item); continue }
            let step = await dispose(item, plan: plan, ignore: ignore, keeperMemo: keeperMemo)
            emit(step.result, trashedBytes: step.trashedBytes)
            if step.haltBatch {
                Log.dispose.fault("Cleanup stopped after a failed identity or history check")
                // Include any earlier queued helper operations in the untouched set.
                let remaining = plan.items.drop(while: { $0.id != item.id }).dropFirst()
                for rest in helperItems + Array(remaining) {
                    emit(DisposalItemResult(id: rest.id, origin: rest.candidate.origin, path: rest.candidate.path,
                                            method: rest.method, outcome: .skipped, freedBytes: 0,
                                            failure: .refused(.changed("batch halted"))))
                }
                finish()
                return
            }
        }
        if !helperItems.isEmpty {
            for result in await disposeThroughHelper(helperItems, plan: plan, ignore: ignore) { emit(result) }
        }
        finish()
    }

    /// One `.remove` request for every helper-routed item of the plan, with the intent and result records the
    /// direct route writes. The helper re-checks each path (kind, inode, symlink, SIP) before unlinking.
    private func disposeThroughHelper(_ items: [PlannedDisposal], plan: DisposalPlan, ignore: IgnoreMatcher) async -> [DisposalItemResult] {
        func result(_ item: PlannedDisposal, _ outcome: DisposalOutcome, freed: ByteCount = 0, failure: DisposalFailure? = nil) -> DisposalItemResult {
            DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path, method: item.method,
                               outcome: outcome, freedBytes: freed, failure: failure)
        }
        guard let privileged else { return items.map { result($0, .failed, failure: .refused(.privilegedTargetNotAllowed)) } }
        var results: [DisposalItemResult] = []
        var requested: [(PlannedDisposal, HelperPath)] = []
        for item in items {
            let c = item.candidate
            guard case .helper(let kind) = item.route else { continue }
            if ignore.isIgnored(path: c.path) || ignore.ignoredDescendant(of: c.path) != nil {
                results.append(result(item, .skipped, failure: .refused(.ignoredByUser)))
                continue
            }
            if let hint = c.ownerHint, let owner = await runningApps.runningOwner(matching: hint) {
                results.append(result(item, .skipped, failure: .refused(.ownerRunning(owner))))
                continue
            }
            let helperPath = HelperPath(path: policy.environment.systemPath(c.path), kind: kind, inode: c.fingerprint.inode)
            let intent = DeletionRecord(ts: now(), runID: plan.runID, phase: .intent, module: plan.module, origin: c.origin,
                                        path: c.path, fingerprint: c.fingerprint, bytes: c.allocatedBytes, method: item.method)
            do { try await log.append(intent) } catch {
                HistoryWriteWarning.report()
                results.append(result(item, .failed, failure: .error(error)))
                continue
            }
            requested.append((item, helperPath))
        }
        guard !requested.isEmpty else { return results }
        let outcome = await privileged.perform(.remove(items: requested.map(\.1)))
        var byPath: [String: HelperItemResult] = [:]
        var batchFailure: DisposalFailure?
        switch outcome {
        case .items(let answers): for a in answers { byPath[a.path] = a }
        case .refused(let reason): batchFailure = .refused(.changed("helper refused: \(reason)"))
        case .failed(let reason, _): batchFailure = .error(.needsAdministrator(path: reason))
        case .ok, .entries: batchFailure = .error(.needsAdministrator(path: "unexpected helper reply"))
        }
        for (item, helperPath) in requested {
            var r: DisposalItemResult
            if let batchFailure {
                r = result(item, .failed, failure: batchFailure)
            } else if let answer = byPath[helperPath.path] {
                r = switch answer.outcome {
                case .done: result(item, .removed, freed: ByteCount(answer.freedBytes))
                case .vanished: result(item, .skipped, failure: .refused(.vanished))
                case .refused: result(item, .failed, failure: .refused(.changed(answer.reason ?? "helper refused")))
                case .failed:
                    // The helper acted and could not finish: that is a tool failure, not a missing permission, and
                    // what it did remove still counts.
                    result(item, answer.freedBytes > 0 ? .partial : .failed, freed: ByteCount(answer.freedBytes),
                           failure: .error(.toolFailed(command: Self.helperRemoveCommand, status: -1, stderr: answer.reason ?? "failed")))
                }
            } else {
                r = result(item, .failed, failure: .error(.needsAdministrator(path: "no answer for the item")))
            }
            var record = DeletionRecord(ts: now(), runID: plan.runID, phase: .result, module: plan.module, origin: item.candidate.origin,
                                        path: item.candidate.path, fingerprint: item.candidate.fingerprint, bytes: item.candidate.allocatedBytes,
                                        method: item.method)
            record.outcome = r.outcome
            record.freedBytes = r.freedBytes
            if let f = r.failure { record.error = "\(f)" }
            do { try await log.append(record) } catch {
                r.historyWriteFailed = true
                HistoryWriteWarning.report()
            }
            results.append(r)
        }
        return results
    }

    private struct Step {
        var result: DisposalItemResult
        var trashedBytes: ByteCount = 0
        var haltBatch = false
    }

    private func dispose(_ item: PlannedDisposal, plan: DisposalPlan, ignore: IgnoreMatcher, keeperMemo: DigestMemo) async -> Step {
        let c = item.candidate
        func result(_ outcome: DisposalOutcome, freed: ByteCount = 0, trashedPath: String? = nil,
                    failure: DisposalFailure? = nil) -> DisposalItemResult {
            DisposalItemResult(id: c.id, origin: c.origin, path: c.path, method: item.method, outcome: outcome,
                               freedBytes: freed, trashedPath: trashedPath, failure: failure)
        }
        if let hint = c.ownerHint, hint.bundleIDs.contains(where: { ignore.isIgnored(bundleID: $0) }) {
            return Step(result: result(.failed, failure: .refused(.ignoredByUser)))
        }
        if let hint = c.ownerHint, let owner = await runningApps.runningOwner(matching: hint) {
            return Step(result: result(.skipped, failure: .refused(.ownerRunning(owner))))
        }
        if case .tool(let command) = item.method {
            guard let tools else {
                return Step(result: result(.skipped, failure: .error(.toolFailed(command: "\(command)", status: -1, stderr: "no tool runner"))))
            }
            if ignore.isIgnored(path: c.path) || ignore.ignoredDescendant(of: c.path) != nil {
                return Step(result: result(.skipped, failure: .refused(.ignoredByUser)))
            }
            let intent = DeletionRecord(ts: now(), runID: plan.runID, phase: .intent, module: plan.module,
                                        origin: c.origin, path: c.path, fingerprint: c.fingerprint,
                                        bytes: c.allocatedBytes, method: item.method)
            do { try await log.append(intent) } catch {
                HistoryWriteWarning.report()
                return Step(result: result(.failed, failure: .error(error)), haltBatch: true)
            }
            let r = await tools.run(command)
            let action: DisposalItemResult
            if r.exitStatus == 0 {
                action = result(.removed, freed: c.allocatedBytes)
            } else if r.exitStatus == ToolRunner.Status.changedSinceReview {
                action = result(.skipped, failure: .refused(.changed(r.stderrTail)))
            } else {
                action = result(.failed, failure: .error(.toolFailed(command: "\(command)", status: r.exitStatus, stderr: r.stderrTail)))
            }
            return await saveResult(Step(result: action), intent: intent)
        }
        let target: DisposalTarget
        switch policy.openForDisposal(c, ignore: ignore) {
        case .failure(let refusal):
            let outcome: DisposalOutcome = refusal == .vanished ? .skipped : .failed
            return Step(result: result(outcome, failure: .refused(refusal)))
        case .success(let t): target = t
        }
        let stagingName = ".glint-trash-\(UUID().uuidString)"
        var intent = DeletionRecord(ts: now(), runID: plan.runID, phase: .intent, module: plan.module, origin: c.origin,
                                    path: c.path, fingerprint: target.fingerprint, bytes: c.allocatedBytes, method: item.method)
        if case .moveToTrash = item.method { intent.stagingName = stagingName }
        do { try await log.append(intent) } catch {
            HistoryWriteWarning.report()
            return Step(result: result(.failed, failure: .error(error)), haltBatch: true)
        }
        // The intent write above suspends. Reopen the survivor after it, before changing any file.
        if let kept = item.retainedCopies,
           !kept.allSatisfy({ $0.matchesTarget(c, cache: keeperMemo) &&
               $0.valid(policy: policy, ignore: ignore, cache: keeperMemo) }) {
            return await saveResult(Step(result: result(.skipped, failure: .refused(.changed("retainedCopy")))), intent: intent)
        }
        var step = Step(result: result(.skipped))
        switch item.method {
        case .removePermanently:
            let outcome = Remover.removeTree(target) { Task.isCancelled }
            if outcome.isComplete {
                step.result = result(.removed, freed: outcome.freedBytes)
            } else {
                let failure = outcome.firstFailure ?? PosixError(code: EIO, operation: "unlinkat", path: c.path)
                let mapped: DisposalFailure = failure.isBusy && outcome.removedEntries == 0
                    ? .refused(.busy)
                    : .partial(remainingEntries: outcome.remainingEntries, firstFailedPath: failure.path, posixCode: failure.code)
                step.result = result(outcome.removedEntries == 0 ? .failed : .partial, freed: outcome.freedBytes, failure: mapped)
            }
        case .moveToTrash:
            let isJobPlist = GlintJunkCatalog.bootsOutLaunchdJob(c.origin)
            if isJobPlist, !isStillBrokenLaunchAgent(c) {
                // Listed as broken at the scan, but not by the same rule now (its program is back, or its state can
                // no longer be told): the job is not stopped and the plist stays.
                step.result = result(.skipped, failure: .refused(.changed(Self.noLongerBroken)))
                break
            }
            let job = isJobPlist ? await bootOutJob(of: c) : nil
            if let failure = job?.bootout.failure {
                step.result = result(.failed, failure: failure)
                break
            }
            switch trash(target, stagingName) {
            case .success(let t):
                step.result = result(.trashed, trashedPath: t.trashedPath)
                step.trashedBytes = c.allocatedBytes
            case .failure(let f):
                let notRestored: ToolResult? = if let job, job.bootout.bootedOut { await bootstrapBack(job) } else { nil }
                let trashFailure: DisposalFailure = switch f {
                case .trashUnsupported: .error(.trashUnsupported(path: c.path))
                case .stagingFailed(let e): e.isBusy ? .refused(.busy) : .error(.posix(code: e.code, operation: e.operation, path: c.path))
                case .inodeMismatchAfterStaging: .refused(.changed("inode after staging"))
                case .trashFailed(let code): .error(.posix(code: Int32(clamping: code), operation: "trashItem", path: c.path))
                case .restoreFailed(let e): .error(.posix(code: e.code, operation: e.operation, path: c.path))
                }
                let mapped = notRestored.map { Self.jobLeftStopped($0, after: trashFailure) } ?? trashFailure
                step.result = result(.failed, failure: mapped)
                if case .inodeMismatchAfterStaging = f { step.haltBatch = true }
            }
        case .tool:
            break   // handled above
        }
        return await saveResult(step, intent: intent)
    }

    private func saveResult(_ completed: Step, intent: DeletionRecord) async -> Step {
        var step = completed
        var record = intent
        record.phase = .result
        record.outcome = step.result.outcome
        record.trashedPath = step.result.trashedPath
        record.freedBytes = step.result.freedBytes
        if let f = step.result.failure { record.error = "\(f)" }
        do { try await log.append(record) } catch {
            step.result.historyWriteFailed = true
            step.haltBatch = true
            HistoryWriteWarning.report()
        }
        return step
    }

    // MARK: launchd jobs

    private struct BootedJob {
        let label: String
        let plistPath: String
        let domain: LaunchdDomain
        let bootout: LaunchdJobControl.Bootout
    }

    /// Reads the plist's Label and boots the job out of the user's session only when launchd runs it from this very
    /// plist (asked now, right before the Trash step). No tool runner: nothing is sent, nothing to undo.
    private func bootOutJob(of c: Candidate) async -> BootedJob? {
        guard let tools else { return nil }
        let domain = LaunchdDomain.gui(uid: uid)
        let job = LibraryIndexer.launchdJob(plistURL: URL(filePath: c.path), domain: domain)
        let bootout = await LaunchdJobControl.bootOutIfLoaded(label: job.label, plistPath: c.path, domain: domain, tools: tools)
        if bootout.failed {
            Log.dispose.error("bootout of \(job.label, privacy: .private) failed; \(c.path, privacy: .private) stays")
        }
        return BootedJob(label: job.label, plistPath: c.path, domain: domain, bootout: bootout)
    }

    /// The Trash step failed after the bootout: the job goes back, exactly as LoginItemsEngine does. Answers the
    /// bootstrap's result when it failed (the job is then stopped until the next login), nil when the job is back.
    private func bootstrapBack(_ job: BootedJob) async -> ToolResult? {
        guard let tools else { return nil }
        let back = await LaunchdJobControl.bootstrap(plistPath: job.plistPath, domain: job.domain, tools: tools)
        guard back.exitStatus != 0 else { return nil }
        Log.dispose.error("\(job.label, privacy: .private) not bootstrapped back: \(back.stderrTail, privacy: .private)")
        return back
    }

    /// What `.changed(...)` names when a plist listed as a broken LaunchAgent has its program again.
    static let noLongerBroken = "no longer broken"

    /// The plist is still what the scan listed, by the scanner's own rule (BrokenItemClassifier): a program that is
    /// positively missing. A program that is back, or one whose state cannot be told any more (another volume, no
    /// permission), is not broken: only a plist that is proven broken is booted out and moved.
    private func isStillBrokenLaunchAgent(_ c: Candidate) -> Bool {
        BrokenItemClassifier.isBroken(path: c.path, check: .launchdJob)
    }

    /// The item's failure when the Trash step failed AND the booted-out job could not be loaded again: the record
    /// and the screen must say that the job is stopped, not only that the move failed.
    static func jobLeftStopped(_ back: ToolResult, after trashFailure: DisposalFailure) -> DisposalFailure {
        let detail = "the job stays stopped until the next login; bootstrap: \(back.stderrTail); the Trash step failed first: \(trashFailure)"
        return .error(.toolFailed(command: LaunchdJobControl.bootstrapCommand, status: back.exitStatus, stderr: detail))
    }

    // MARK: Put back / reconcile

    /// What `.blockedBySafetyPolicy(.changed(...))` names when the helper refused a Trash item it could not vouch
    /// for: not the scanned item any more, or a system file that is no longer root's alone.
    public static let trashContents = "trash contents"
    static let helperRemoveCommand = "helper remove"
    /// The helper did not answer about the item at all (no reply, another protocol version, an empty answer). The
    /// item is where it was, so the app's own error is still the truth.
    public static let helperNoAnswerCommand = "helper restore (no answer)"
    /// ...and when a launchd job may not go back because the program it starts is missing or not root's alone.
    public static let jobProgram = "job program"
    static let helperRestoreCommand = "helper restore"

    /// Puts a trashed item back where it was. A launchd plist or a helper tool lives in root's folders, so only the
    /// helper can put it back (HelperRestore). Everything else is renamed by the app; an app bundle the helper
    /// trashed falls back to the helper when the app's own rename is denied (without Full Disk Access the app may
    /// not touch a Trash entry that root made).
    public func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL {
        guard let trashedPath = record.trashedPath else { throw GlintError.notFound(path: record.path) }
        let kind = Self.helperRestoreKind(of: record.path)
        if let kind, HelperRules.singleFileKinds.contains(kind) {
            return try await putBackThroughHelper(record, kind: kind, trashedPath: trashedPath)
        }
        do {
            return try Self.putBackDirectly(record, trashedPath: trashedPath)
        } catch let denied {
            guard let kind, Self.helperShouldRetry(after: denied), await privileged?.status().isEnabled == true else { throw denied }
            do {
                return try await putBackThroughHelper(record, kind: kind, trashedPath: trashedPath)
            } catch let helperError {
                Log.dispose.error("helper restore of \(record.path, privacy: .private): \(String(describing: helperError), privacy: .private)")
                // No answer from the helper says nothing about the item: the access error, and the Full Disk Access
                // guidance that goes with it, is still the truth. An answer about the item (refused, failed while
                // holding it) is passed on as it is.
                if case .toolFailed(let command, _, _) = helperError, command == Self.helperNoAnswerCommand { throw denied }
                throw helperError
            }
        }
    }

    /// The kind under which the helper would have trashed `path`, nil when it is not one of the helper's.
    static func helperRestoreKind(of path: String) -> HelperPathKind? {
        let kinds: [HelperPathKind] = [.appBundle, .launchdPlist, .privilegedHelper]
        return kinds.first { HelperRules.check(HelperPath(path: path, kind: $0, inode: 0)) == nil }
    }

    /// The app's own rename was denied (a Trash entry root made, or a bundle root owns): worth asking the helper.
    static func helperShouldRetry(after error: GlintError) -> Bool {
        if case .permissionDenied(_, let code) = error { return code == EPERM || code == EACCES }
        return false
    }

    private func putBackThroughHelper(_ record: DeletionRecord, kind: HelperPathKind, trashedPath: String) async throws(GlintError) -> URL {
        guard let privileged, await privileged.status().isEnabled else { throw GlintError.needsAdministrator(path: record.path) }
        let request = HelperRequest.restore(item: HelperPath(path: record.path, kind: kind, inode: record.fingerprint.inode),
                                            trashedPath: trashedPath, ownerUID: getuid(),
                                            trashPath: (trashedPath as NSString).deletingLastPathComponent)
        let outcome = await privileged.perform(request)
        await recordMove(in: outcome, of: record, from: trashedPath)
        if let error = Self.helperRestoreError(outcome, record: record, trashedPath: trashedPath) { throw error }
        return URL(filePath: record.path)
    }

    /// A refused item can come back to the Trash under another name (its own was taken meanwhile). The log gets a
    /// result record with the new place, so the next Put Back asks for the item where it is.
    private func recordMove(in outcome: HelperReply.Outcome, of record: DeletionRecord, from trashedPath: String) async {
        guard case .items(let items) = outcome, let moved = items.first?.trashedPath, moved != trashedPath else { return }
        var updated = record
        updated.ts = now()
        updated.phase = .result
        updated.outcome = .trashed
        updated.trashedPath = moved
        do {
            try await log.append(updated)
        } catch {
            HistoryWriteWarning.report()
            Log.dispose.error("could not record the new Trash path \(moved, privacy: .private): \(String(describing: error), privacy: .private)")
        }
    }

    /// The helper's answer to a restore as the error History explains, nil when the item is back.
    static func helperRestoreError(_ outcome: HelperReply.Outcome, record: DeletionRecord, trashedPath: String) -> GlintError? {
        switch outcome {
        case .ok:
            return nil
        case .items(let items):
            guard let item = items.first else {
                return .toolFailed(command: helperNoAnswerCommand, status: -1, stderr: "no result for the item")
            }
            switch item.outcome {
            case .done: return nil
            case .vanished: return .notFound(path: trashedPath)
            case .refused: return restoreRefusal(item.reason ?? "", record: record, trashedPath: trashedPath)
            case .failed: return .toolFailed(command: helperRestoreCommand, status: -1, stderr: item.reason ?? "failed")
            }
        case .refused(let reason):
            return restoreRefusal(reason, record: record, trashedPath: trashedPath)
        case .failed(let reason, let status):
            return .toolFailed(command: helperNoAnswerCommand, status: status ?? -1, stderr: reason)
        case .entries:
            return .toolFailed(command: helperNoAnswerCommand, status: -1, stderr: "unexpected reply")
        }
    }

    /// The daemon's words (HelperReason) as errors: what is in the way, what is gone, and what the helper would not
    /// vouch for. Anything else is a request outside the rules.
    static func restoreRefusal(_ reason: String, record: DeletionRecord, trashedPath: String) -> GlintError {
        switch reason {
        case HelperReason.destinationExists:
            .permissionDenied(path: record.path, posixCode: EEXIST)
        case HelperReason.destinationFolderMissing:
            .notFound(path: (record.path as NSString).deletingLastPathComponent)
        case HelperReason.vanished:
            .notFound(path: trashedPath)
        case HelperReason.symbolicLink, HelperReason.changedSinceScan, HelperReason.notABundle, HelperReason.notAFile,
             HelperReason.notRoots, HelperReason.sipProtected, HelperReason.unreadableJob:
            .blockedBySafetyPolicy(path: trashedPath, refusal: .changed(trashContents))
        case HelperReason.programNotRoots:
            .blockedBySafetyPolicy(path: trashedPath, refusal: .changed(jobProgram))
        default:
            .blockedBySafetyPolicy(path: trashedPath, refusal: .privilegedTargetNotAllowed)
        }
    }

    /// The app's own rename out of the Trash: never over anything, never through a symbolic link.
    static func putBackDirectly(_ record: DeletionRecord, trashedPath: String) throws(GlintError) -> URL {
        let original = URL(filePath: record.path)
        let parent = original.deletingLastPathComponent()
        let parentPath = parent.path(percentEncoded: false)
        var st = stat()
        guard lstat(parentPath, &st) == 0 else { throw Self.restoreError(errno, path: parentPath) }
        guard st.st_mode & S_IFMT == S_IFDIR else { throw GlintError.notFound(path: parentPath) }
        guard lstat(original.path(percentEncoded: false), &st) != 0 else {
            throw GlintError.permissionDenied(path: original.path(percentEncoded: false), posixCode: EEXIST)
        }
        guard errno == ENOENT else { throw Self.restoreError(errno, path: record.path) }
        guard lstat(trashedPath, &st) == 0 else { throw Self.restoreError(errno, path: trashedPath) }
        guard Self.sameTrashItem(st, record.fingerprint) else {
            throw GlintError.notFound(path: trashedPath)
        }
        // The destination can appear after lstat. Never overwrite it, and refuse symlink components.
        guard renamex_np(trashedPath, record.path, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 else {
            throw Self.restoreError(errno, path: trashedPath)
        }
        return original
    }

    private static func restoreError(_ code: Int32, path: String) -> GlintError {
        switch code {
        case ENOENT, ENOTDIR: .notFound(path: path)
        case EPERM, EACCES, EEXIST: .permissionDenied(path: path, posixCode: code)
        default: .posix(code: code, operation: "putBack", path: path)
        }
    }

    public func reconcile() async -> [DeletionRecord] {
        let recent = await log.recent(days: 31)
        var resultKeys = Set<String>()
        for r in recent where r.phase == .result { resultKeys.insert("\(r.runID)|\(r.path)") }
        return recent.filter { $0.phase == .intent && !resultKeys.contains("\($0.runID)|\($0.path)") }
    }
}

