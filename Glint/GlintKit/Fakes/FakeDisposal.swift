// GlintFakes · disposal and the deletion log, in memory.
//
// Public API:
//   FakeDisposal(world:timing:)   Disposing. `plan` is the live plan logic; `execute` emits `started(total:)`, per
//                                 item `item` then `progress`, and `finished(report)`, single flight across every
//                                 FakeDisposal of the world; `putBack`, `reconcile`, `waitUntilIdle` as specified.
//   FakeDeletionLog(world:)       DeletionLogging over the same records `execute` writes, so the two always agree.
//
// Per item, in the live engine's order: owner app running → skipped; tool rows → FakeToolRunner; revalidate through
// FakeSafetyPolicy (vanished → skipped, any other refusal → failed); intent record (with the staging name for the
// Trash); the world change (removePermanently: the subtree is gone and its bytes are free; moveToTrash: the subtree
// moves into the volume's Trash, same inode); result record. Tool rows write no records, as in the live engine.
import Foundation
import GlintCore

public struct FakeDisposal: Disposing {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    public func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan {
        var items: [PlannedDisposal] = []
        var refused: [RefusedItem] = []
        var needsAdmin: [Candidate] = []
        var estimated: ByteCount = 0
        var trashBound: ByteCount = 0
        for c in candidates {
            if c.cloud == .synced {
                refused.append(RefusedItem(candidateID: c.id, path: c.path, refusal: .cloudSynced))
                continue
            }
            if c.cloud == .dataless, !ICloudTrashRule.permitsCloudOnly(c, home: world.sample.home) {
                refused.append(RefusedItem(candidateID: c.id, path: c.path, refusal: .notDownloaded))
                continue
            }
            if c.needsAdmin {
                needsAdmin.append(c)
                continue
            }
            var method = c.preferredDisposal
            if settings.alwaysTrash, !c.mustRemovePermanently, case .removePermanently = method { method = .moveToTrash }
            items.append(PlannedDisposal(candidate: c, method: method))
            estimated += c.allocatedBytes
            if case .moveToTrash = method { trashBound += c.allocatedBytes }
        }
        return DisposalPlan(runID: world.nextUUID(), module: module, createdAt: world.now, items: items,
                            refused: refused, needsAdmin: needsAdmin, cloudSynced: [], estimatedBytes: estimated,
                            trashBoundBytes: trashBound)
    }

    public func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent> {
        let world = world
        let timing = timing
        world.disposalRequested()
        return FakeStream.make(world: world, timing: timing) { out in
            defer { world.disposalEnded() }
            var run = FakeDisposalRun(world: world, plan: plan)
            try await run.run(out)
        }
    }

    /// Returns once every run asked for so far is over, including runs whose producer has not started yet.
    public func waitUntilIdle() async {
        while world.hasPendingDisposals, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(1))
        }
    }

    public func missingTrashEntries(_ records: [DeletionRecord]) async -> Set<DeletionRecord> {
        Set(records.compactMap { record in
            guard let path = record.trashedPath, world.item(at: path)?.inode != record.fingerprint.inode else { return nil }
            return record
        })
    }

    public func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL {
        guard let trashedPath = record.trashedPath else { throw GlintError.notFound(path: record.path) }
        let original = FakePath.normalized(record.path)
        let parent = FakePath.parent(original) ?? "/"
        guard world.item(at: parent)?.isContainer == true else { throw GlintError.notFound(path: parent) }
        guard world.item(at: original) == nil else {
            throw GlintError.permissionDenied(path: original, posixCode: EEXIST)
        }
        guard let trashed = world.item(at: trashedPath), trashed.inode == record.fingerprint.inode else {
            throw GlintError.notFound(path: trashedPath)
        }
        world.move(trashedPath, to: original)
        return URL(filePath: original)
    }

    public func reconcile() async -> [DeletionRecord] {
        let recent = FakeDeletionLog.recent(days: 31, in: world)
        let finished = Set(recent.filter { $0.phase == .result }.map { "\($0.runID)|\($0.path)" })
        return recent.filter { $0.phase == .intent && !finished.contains("\($0.runID)|\($0.path)") }
    }
}

/// One `execute` run.
private struct FakeDisposalRun {
    let world: FakeWorld
    let plan: DisposalPlan
    var results: [DisposalItemResult] = []
    var freed: ByteCount = 0
    var trashed: ByteCount = 0

    init(world: FakeWorld, plan: DisposalPlan) {
        self.world = world
        self.plan = plan
    }

    mutating func run(_ out: FakeEmitter<DisposalEvent>) async throws {
        while !world.tryBeginDisposal() {
            try await Task.sleep(for: .milliseconds(1))
        }
        defer { world.endDisposal() }
        let startedAt = world.now
        let volume = plan.items.first.map { world.volume(containing: $0.candidate.path) } ?? world.sample.volumes[0]
        let before = world.usage(of: volume).availableImportant
        try await out.emit(.started(total: plan.items.count), pause: 0.5)

        if !plan.items.isEmpty {
            let expired = world.now.timeIntervalSince(plan.createdAt) > Double(DisposalPlan.maxAge.components.seconds)
            if expired {
                for item in plan.items { try await emit(skipped(item, .refused(.planExpired)), out) }
            } else if world.has(.ignoreListUnavailable) {
                let error = GlintError.ignoreListUnavailable(path: FakeIgnoreStore.path(world))
                for item in plan.items { try await emit(failed(item, .error(error)), out) }
            } else {
                let ignore = world.ignoreMatcher
                let safety = FakeSafetyPolicy(world: world)
                for (index, item) in plan.items.enumerated() {
                    let (result, trashedBytes) = await dispose(item, index: index, ignore: ignore, safety: safety)
                    world.advance(by: .milliseconds(150))
                    try await emit(result, trashedBytes: trashedBytes, out)
                }
            }
        }
        let report = DisposalReport(runID: plan.runID, module: plan.module, startedAt: startedAt, finishedAt: world.now,
                                    results: results, freedBytes: freed, trashedBytes: trashed,
                                    availableImportantBefore: before,
                                    availableImportantAfter: world.usage(of: volume).availableImportant)
        try await out.emit(.finished(report), pause: 0)
    }

    private mutating func emit(_ result: DisposalItemResult, trashedBytes: ByteCount = 0,
                               _ out: FakeEmitter<DisposalEvent>) async throws {
        results.append(result)
        freed += result.freedBytes
        trashed += trashedBytes
        try await out.emit(.item(result), pause: 0)
        try await out.emit(.progress(DisposalProgress(completed: results.count, total: plan.items.count,
                                                      currentPath: result.path, freedBytes: freed,
                                                      trashedBytes: trashed)))
    }

    private func result(_ item: PlannedDisposal, _ outcome: DisposalOutcome, freed: ByteCount = 0,
                        trashedPath: String? = nil, failure: DisposalFailure? = nil) -> DisposalItemResult {
        DisposalItemResult(id: item.id, origin: item.candidate.origin, path: item.candidate.path, method: item.method,
                           outcome: outcome, freedBytes: freed, trashedPath: trashedPath, failure: failure)
    }

    private func skipped(_ item: PlannedDisposal, _ failure: DisposalFailure) -> DisposalItemResult {
        result(item, .skipped, failure: failure)
    }

    private func failed(_ item: PlannedDisposal, _ failure: DisposalFailure) -> DisposalItemResult {
        result(item, .failed, failure: failure)
    }

    private func dispose(_ item: PlannedDisposal, index: Int, ignore: IgnoreMatcher,
                         safety: FakeSafetyPolicy) async -> (DisposalItemResult, ByteCount) {
        let c = item.candidate
        if let hint = c.ownerHint, let owner = FakeRunningApps.owner(matching: hint, in: world.runningApps) {
            return (skipped(item, .refused(.ownerRunning(owner))), 0)
        }
        if case .tool(let command) = item.method {
            if ignore.isIgnored(path: c.path) || ignore.ignoredDescendant(of: c.path) != nil {
                return (skipped(item, .refused(.ignoredByUser)), 0)
            }
            let r = FakeToolRunner(world: world).execute(command)
            // The tool removed the row; a row that is a folder (simulator device, runtime volume) is gone from disk too.
            if r.exitStatus == 0, world.item(at: c.path) != nil { _ = world.remove(c.path) }
            // As the live engine: a row the tool looked at again and left alone is skipped, not failed.
            if r.exitStatus == ToolRunner.Status.changedSinceReview { return (skipped(item, .refused(.changed(r.stderrTail))), 0) }
            return r.exitStatus == 0 ? (result(item, .removed, freed: c.allocatedBytes), 0)
                : (failed(item, .error(.toolFailed(command: FakeToolRunner.name(command), status: r.exitStatus,
                                                   stderr: r.stderrTail))), 0)
        }
        let fingerprint: Fingerprint
        switch safety.revalidate(c, ignore: ignore) {
        case .failure(let refusal):
            return (result(item, refusal == .vanished ? .skipped : .failed, failure: .refused(refusal)), 0)
        case .success(let fp): fingerprint = fp
        }
        var intent = DeletionRecord(ts: world.now, runID: plan.runID, phase: .intent, module: plan.module,
                                    origin: c.origin, path: c.path, fingerprint: fingerprint, bytes: c.allocatedBytes,
                                    method: item.method)
        if case .moveToTrash = item.method { intent.stagingName = ".glint-trash-\(world.nextUUID().uuidString)" }
        if world.has(.deletionLogFails) { return (failed(item, .error(FakeDeletionLog.writeError(world))), 0) }
        world.appendRecord(intent)

        var trashedBytes: ByteCount = 0
        var outcome: DisposalItemResult
        let isFolder = world.item(at: c.path)?.isContainer == true
        let tools = FakeToolRunner(world: world)
        var bootedJob: LaunchdJob?
        var jobProblem: DisposalItemResult?
        if case .moveToTrash = item.method, GlintJunkCatalog.bootsOutLaunchdJob(c.origin) {
            if let job = world.sample.launchdPlists.first(where: { FakePath.normalized($0.plistURL) == c.path }),
               job.programExists == false, let program = job.program, world.item(at: program) == nil {
                let bootout = await LaunchdJobControl.bootOutIfLoaded(label: job.label, plistPath: c.path,
                                                                     domain: job.domain, tools: tools)
                if let failure = bootout.failure { jobProblem = failed(item, failure) }
                if bootout.bootedOut { bootedJob = job }
            } else {
                jobProblem = skipped(item, .refused(.changed("no longer broken")))
            }
        }
        if let jobProblem {
            outcome = jobProblem
        } else if world.has(.partialDisposalFailure), index == 1 {
            outcome = failed(item, .refused(.busy))
        } else if world.has(.partialDisposalFailure), index == 2 {
            if case .removePermanently = item.method, isFolder {
                let first = world.children(of: c.path).first?.name ?? "Cache.db"
                let half = world.shrink(c.path, by: (world.size(of: c.path)?.bytes ?? 0) / 2)
                outcome = result(item, .partial, freed: half,
                                 failure: .partial(remainingEntries: 3, firstFailedPath: c.path + "/" + first,
                                                   posixCode: EBUSY))
            } else if case .moveToTrash = item.method {
                outcome = failed(item, .error(.posix(code: EACCES, operation: "trashItem", path: c.path)))
            } else {
                outcome = failed(item, .refused(.busy))
            }
        } else if case .moveToTrash = item.method {
            outcome = result(item, .trashed, trashedPath: world.moveToTrash(c.path))
            trashedBytes = c.allocatedBytes
        } else {
            outcome = result(item, .removed, freed: world.remove(c.path))
        }
        if let job = bootedJob, outcome.outcome != .trashed {
            let back = await LaunchdJobControl.bootstrap(plistPath: c.path, domain: job.domain, tools: tools)
            if back.exitStatus != 0 {
                outcome = failed(item, .error(.toolFailed(command: LaunchdJobControl.bootstrapCommand, status: back.exitStatus,
                    stderr: "the job stays stopped until the next login; bootstrap: \(back.stderrTail); the Trash step failed first: \(String(describing: outcome.failure))")))
            }
        }
        var record = intent
        record.ts = world.now
        record.phase = .result
        record.outcome = outcome.outcome
        record.trashedPath = outcome.trashedPath
        record.freedBytes = outcome.freedBytes
        if let failure = outcome.failure { record.error = "\(failure)" }
        world.appendRecord(record)
        return (outcome, trashedBytes)
    }
}

public struct FakeDeletionLog: DeletionLogging {
    let world: FakeWorld

    public init(world: FakeWorld) {
        self.world = world
    }

    public func append(_ record: DeletionRecord) async throws(GlintError) {
        if world.has(.deletionLogFails) { throw Self.writeError(world) }
        world.appendRecord(record)
    }

    public func recent(days: Int) async -> [DeletionRecord] { Self.recent(days: days, in: world) }

    /// Records of the last `days` days, newest first (a result before its intent when both share a timestamp).
    static func recent(days: Int, in world: FakeWorld) -> [DeletionRecord] {
        let cutoff = world.now.addingTimeInterval(-Double(days) * 86_400)
        return world.deletionRecords.enumerated().filter { $0.element.ts >= cutoff }
            .sorted { $0.element.ts != $1.element.ts ? $0.element.ts > $1.element.ts : $0.offset > $1.offset }
            .map(\.element)
    }

    /// deletions-YYYY-MM.jsonl of the fake clock's month (Seoul time, so the name never depends on the host).
    static func logPath(_ world: FakeWorld) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .gmt
        let c = calendar.dateComponents([.year, .month], from: world.now)
        return world.sample.supportDirectory + String(format: "/Logs/deletions-%04d-%02d.jsonl", c.year ?? 0,
                                                      c.month ?? 0)
    }

    static func writeError(_ world: FakeWorld) -> GlintError {
        .posix(code: ENOSPC, operation: "write", path: logPath(world))
    }
}
