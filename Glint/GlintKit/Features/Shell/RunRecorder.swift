// GlintFeatures · RunRecorder: the shell's place between the module stores and the services that run disposals.
//
// AppModel hands every store these wrappers as `services.disposal` and `services.uninstaller`, so the shell sees each
// run whichever screen started it. They forward everything unchanged except for what 기록 and the readings a run
// changes need (DESIGN.md §12.2: the same quantity is the same number on every screen):
//   • Origin. 점검 runs its areas through 정리's and 잡동사니's stores, whose plans name their own module. A plan that
//     belongs to the checkup running now goes to the engine labelled `.checkup`, so its records, and 기록's card, say
//     점검. The engine reads a plan's `module` only to stamp the report and the records.
//   • Tool rows. The live engine writes a durable intent and result. Only alternate services without
//     their own tool receipts need this fallback.
//   • The end. The shell hears that a run finished (`RunObserving.runDidFinish`), so the Trash is sized again at once
//     instead of at the next 5-minute sizing.
import Foundation
import GlintCore

/// What the shell answers about runs. AppModel answers; the box below holds it weakly (AppModel owns the services
/// that hold the box).
protocol RunObserving: AnyObject {
    /// The module whose screen started this plan's run, when that is not the plan's own (점검 → 정리's store); nil
    /// otherwise.
    func origin(of plan: DisposalPlan) -> Module?
    /// A disposal or an uninstall reported finished. `changedFiles`: something was removed or moved to the Trash.
    func runDidFinish(changedFiles: Bool)
}

/// The shell's answers, reached from the wrappers' tasks on the main actor.
final class RunObserverBox {
    weak var observer: (any RunObserving)?

    init() {}

    func origin(of plan: DisposalPlan) -> Module? { observer?.origin(of: plan) }
    func runDidFinish(changedFiles: Bool) { observer?.runDidFinish(changedFiles: changedFiles) }
}

/// `services.disposal` as the stores see it: the engine's, plus origin, tool-row records and the run's end.
nonisolated struct RecordingDisposal: Disposing {
    let engine: any Disposing
    let log: any DeletionLogging
    let shell: RunObserverBox

    func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan {
        await engine.plan(candidates, module: module, settings: settings)
    }

    /// The engine's events, in order and unbounded like the engine's own stream (every `.item` must reach the summary
    /// lists). Tool-row records are written before `.finished` is passed on, so 기록 opened from the done screen
    /// already has them. A consumer that stops listening stops the engine's stream too, as before.
    func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent> {
        let (events, continuation) = AsyncStream.makeStream(of: DisposalEvent.self, bufferingPolicy: .unbounded)
        let engine = engine, log = log, shell = shell
        let task = Task {
            var plan = plan
            if let origin = await shell.origin(of: plan) { plan.module = origin }
            var toolResults: [DisposalItemResult] = []
            for await event in engine.execute(plan) {
                if !engine.recordsToolActions, case .item(let result) = event, case .tool = result.method { toolResults.append(result) }
                if case .finished(let report) = event {
                    await Self.record(toolResults, of: plan, at: report.finishedAt, in: log)
                    toolResults = []
                    let changed = report.results.contains { $0.outcome == .removed || $0.outcome == .trashed || $0.outcome == .partial }
                    await shell.runDidFinish(changedFiles: changed)
                }
                continuation.yield(event)
            }
            // Cut off before its report: the rows the tool already removed are still on record.
            if !toolResults.isEmpty { await Self.record(toolResults, of: plan, at: Date(), in: log) }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return events
    }

    func waitUntilIdle() async { await engine.waitUntilIdle() }

    func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL { try await engine.putBack(record) }

    var recordsToolActions: Bool { true }

    func missingTrashEntries(_ records: [DeletionRecord]) async -> Set<DeletionRecord> {
        await engine.missingTrashEntries(records)
    }

    func reconcile() async -> [DeletionRecord] { await engine.reconcile() }

    /// One result record per tool row the plan holds: the row as planned (path, fingerprint, size, origin), what the
    /// tool did, stamped `ts`.
    static func toolRecords(_ results: [DisposalItemResult], of plan: DisposalPlan, at ts: Date) -> [DeletionRecord] {
        var planned: [LocationKey: PlannedDisposal] = [:]
        for item in plan.items { planned[item.id] = item }
        return results.compactMap { result in
            guard let candidate = planned[result.id]?.candidate else { return nil }
            return DeletionRecord(ts: ts, runID: plan.runID, phase: .result, module: plan.module, origin: candidate.origin,
                                  path: candidate.path, fingerprint: candidate.fingerprint, bytes: candidate.allocatedBytes,
                                  method: result.method, outcome: result.outcome, freedBytes: result.freedBytes,
                                  error: result.failure.map { "\($0)" })
        }
    }

    /// A record that cannot be written only leaves 기록 short of that row: the run itself is done.
    private static func record(_ results: [DisposalItemResult], of plan: DisposalPlan, at ts: Date,
                               in log: any DeletionLogging) async {
        for record in toolRecords(results, of: plan, at: ts) {
            do { try await log.append(record) } catch {
                HistoryWriteWarning.report()
                Log.app.error("history: tool row not recorded (\(String(describing: error), privacy: .private))")
            }
        }
    }
}

/// `services.uninstaller` as 앱's store sees it: the engine's, plus the run's end (an uninstall moves the app and its
/// files to the Trash). The uninstaller writes its own records.
nonisolated struct RecordingUninstaller: Uninstalling {
    let engine: any Uninstalling
    let shell: RunObserverBox

    func makePlan(_ selections: [UninstallSelection], mode: UninstallMode) async -> UninstallPlan {
        await engine.makePlan(selections, mode: mode)
    }

    func execute(_ plan: UninstallPlan) -> AsyncStream<UninstallEvent> {
        let (events, continuation) = AsyncStream.makeStream(of: UninstallEvent.self, bufferingPolicy: .unbounded)
        let engine = engine, shell = shell
        let task = Task {
            for await event in engine.execute(plan) {
                if case .finished = event { await shell.runDidFinish(changedFiles: true) }
                continuation.yield(event)
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return events
    }
}
