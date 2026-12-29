// GlintCore engine · MaintenanceScanner: the live MaintenanceScanning (research/DECISIONS.md D2, with the D8
// additions: the administrator helper and the purgeable-space recovery).
//
// - purgeableSpace: the volume's "available for important usage" minus "available" is what macOS reclaims by itself
//   (Time Machine local snapshots, caches it owns). `.ready` with that estimate when PurgeableRecovering is available
//   (D8-3, private CoreServices API); `.reportOnly` otherwise. The step's freed bytes are the volume's available
//   capacity after minus before.
// - localSnapshots: `tmutil listlocalsnapshots /` through ToolRunning; a plan is one `tmutil deletelocalsnapshots
//   <date>` per chosen date, previewed (re-listed) at plan and re-listed again by the runner right before each
//   delete. Nothing is preselected: a snapshot is backup data (SYNTHESIS §f.6).
// - flushDNSCache, reindexSpotlight: one HelperRequest each through PrivilegedRunning (DECISIONS D8-1);
//   `.needsAdministrator` while the helper is not enabled.
import Foundation

public final class MaintenanceScanner: MaintenanceScanning, Sendable {
    public typealias PurgeableReader = @Sendable (_ volumePath: String) -> PurgeableSpaceReport?

    private let allowSnapshots: Bool
    private let tools: any ToolRunning
    private let volumePath: String
    private let purgeable: PurgeableReader
    private let privileged: (any PrivilegedRunning)?
    private let recovery: (any PurgeableRecovering)?
    private let now: @Sendable () -> Date

    public init(tools: any ToolRunning, volumePath: String = "/", purgeable: @escaping PurgeableReader = MaintenanceScanner.readPurgeable,
                privileged: (any PrivilegedRunning)? = nil, recovery: (any PurgeableRecovering)? = nil,
                allowSnapshots: Bool = true, now: @escaping @Sendable () -> Date = { Date() }) {
        self.allowSnapshots = allowSnapshots
        self.tools = tools
        self.volumePath = volumePath
        self.purgeable = purgeable
        self.privileged = privileged
        self.recovery = recovery
        self.now = now
    }

    /// `URLResourceValues` of the volume (7–23 ms for the important-usage key: never on the main actor).
    public static func readPurgeable(volumePath: String) -> PurgeableSpaceReport? {
        let url = URL(filePath: volumePath, directoryHint: .isDirectory)
        guard let v = try? url.resourceValues(forKeys: [.volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]),
              let available = v.volumeAvailableCapacity else { return nil }
        return PurgeableSpaceReport(volumePath: volumePath, available: ByteCount(available),
                                    availableImportant: v.volumeAvailableCapacityForImportantUsage ?? ByteCount(available))
    }

    @concurrent
    public func scan() async -> MaintenanceScan {
        var tasks: [MaintenanceTask] = []
        for id in MaintenanceTaskID.allCases {
            switch id {
            case .purgeableSpace:
                let report = purgeable(volumePath)
                let availability: MaintenanceAvailability = if report == nil {
                    .failed(.volumeUnavailable(name: volumePath))
                } else if recovery?.isAvailable != true {
                    .reportOnly
                } else if (report?.purgeable ?? 0) == 0 {
                    .nothingToDo
                } else {
                    .ready
                }
                tasks.append(MaintenanceTask(id: id, availability: availability, purgeable: report))
            case .localSnapshots:
                guard allowSnapshots else {
                    tasks.append(MaintenanceTask(id: id, availability: .reportOnly))
                    continue
                }
                do {
                    let rows = try await tools.list(.localSnapshots)
                    let snapshots = rows.map { LocalSnapshot(id: $0.id, name: $0.name, takenAt: LocalSnapshot.date(fromSnapshotDate: $0.id)) }
                        .sorted { $0.id < $1.id }
                    tasks.append(MaintenanceTask(id: id, availability: snapshots.isEmpty ? .nothingToDo : .ready, snapshots: snapshots))
                } catch {
                    tasks.append(MaintenanceTask(id: id, availability: .failed(error)))
                }
            case .flushDNSCache, .reindexSpotlight:
                let enabled = await privileged?.status().isEnabled == true
                tasks.append(MaintenanceTask(id: id, availability: enabled ? .ready : .needsAdministrator))
            }
        }
        return MaintenanceScan(scannedAt: now(), tasks: tasks)
    }

    @concurrent
    public func plan(_ selection: MaintenanceSelection) async -> MaintenancePlan {
        var steps: [MaintenanceStep] = []
        var refused: [MaintenanceRefusal] = []
        var seen = Set<String>()
        for date in selection.snapshotDates where seen.insert(date).inserted {
            guard allowSnapshots else {
                refused.append(MaintenanceRefusal(task: .localSnapshots, item: date, reason: "disabled"))
                continue
            }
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
        let enabled = selection.tasks.isEmpty ? false : await privileged?.status().isEnabled == true
        for task in MaintenanceTaskID.allCases where selection.tasks.contains(task) {
            switch task {
            case .flushDNSCache:
                if enabled {
                    steps.append(MaintenanceStep(id: "flushDNSCache", task: task, action: .privileged(.flushDNSCache),
                                                 affectedItems: ["mDNSResponder"]))
                } else {
                    refused.append(MaintenanceRefusal(task: task, item: "flushDNSCache", reason: "helper not enabled"))
                }
            case .reindexSpotlight:
                if enabled {
                    steps.append(MaintenanceStep(id: "reindexSpotlight", task: task, action: .privileged(.reindexSpotlight(volumePath: volumePath)),
                                                 affectedItems: [volumePath]))
                } else {
                    refused.append(MaintenanceRefusal(task: task, item: "reindexSpotlight", reason: "helper not enabled"))
                }
            case .purgeableSpace:
                if let recovery, recovery.isAvailable, let report = purgeable(volumePath), report.purgeable > 0 {
                    let estimate = await recovery.estimate(volumePath: volumePath) ?? report.purgeable
                    steps.append(MaintenanceStep(id: "purgeableSpace", task: task,
                                                 action: .recoverPurgeableSpace(volumePath: volumePath, requestedBytes: estimate),
                                                 affectedItems: [volumePath], estimatedBytes: estimate))
                } else {
                    refused.append(MaintenanceRefusal(task: task, item: volumePath, reason: "nothing purgeable or recovery unavailable"))
                }
            case .localSnapshots:
                continue
            }
        }
        return MaintenancePlan(runID: UUID(), createdAt: now(), steps: steps, refused: refused)
    }

    public func execute(_ plan: MaintenancePlan) -> AsyncStream<MaintenanceEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                await self.run(plan) { continuation.yield($0) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ plan: MaintenancePlan, emit: @Sendable (MaintenanceEvent) -> Void) async {
        let startedAt = now()
        var results: [MaintenanceStepResult] = []
        emit(.started(total: plan.steps.count))
        let expired = startedAt.timeIntervalSince(plan.createdAt) > Double(DisposalPlan.maxAge.components.seconds)
        for step in plan.steps {
            let result: MaintenanceStepResult
            if expired {
                result = MaintenanceStepResult(step: step, outcome: .failed, note: "plan expired")
            } else if Task.isCancelled {
                result = MaintenanceStepResult(step: step, outcome: .skipped, note: "cancelled")
            } else {
                result = await perform(step)
            }
            results.append(result)
            emit(.step(result))
        }
        Log.dispose.notice("maintenance run \(plan.runID.uuidString, privacy: .private): \(results.filter { $0.outcome == .done }.count, privacy: .private)/\(plan.steps.count, privacy: .private) done")
        emit(.finished(MaintenanceReport(runID: plan.runID, startedAt: startedAt, finishedAt: now(), results: results)))
    }

    private func perform(_ step: MaintenanceStep) async -> MaintenanceStepResult {
        switch step.action {
        case .tool(let command):
            if case .tmutilDeleteLocalSnapshot = command, !allowSnapshots {
                return MaintenanceStepResult(step: step, outcome: .skipped, note: "disabled")
            }
            let r = await tools.run(command)
            let outcome: MaintenanceOutcome = r.exitStatus == 0 ? .done
                : r.exitStatus == ToolRunner.Status.changedSinceReview ? .skipped : .failed
            return MaintenanceStepResult(step: step, outcome: outcome, tool: r, note: outcome == .skipped ? "changed since review" : nil)
        case .privileged(let request):
            guard let privileged else { return MaintenanceStepResult(step: step, outcome: .failed, note: "no helper") }
            switch await privileged.perform(request) {
            case .ok, .items, .entries: return MaintenanceStepResult(step: step, outcome: .done)
            case .refused(let reason): return MaintenanceStepResult(step: step, outcome: .skipped, note: reason)
            case .failed(let reason, _): return MaintenanceStepResult(step: step, outcome: .failed, note: reason)
            }
        case .recoverPurgeableSpace(let volume, let requested):
            guard let recovery, recovery.isAvailable else { return MaintenanceStepResult(step: step, outcome: .failed, note: "recovery unavailable") }
            let before = purgeable(volume)?.available ?? 0
            var finished = false
            for await progress in recovery.recover(volumePath: volume, requestedBytes: requested) {
                finished = progress.finished
                if Task.isCancelled { break }
            }
            let after = purgeable(volume)?.available ?? before
            let freed = max(0, after - before)
            return MaintenanceStepResult(step: step, outcome: finished ? .done : .skipped, note: finished ? nil : "cancelled", freedBytes: freed)
        }
    }
}
