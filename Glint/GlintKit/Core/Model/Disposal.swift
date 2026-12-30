// GlintCore model · Disposal: disposal plans, events, reports and the deletion log.
import Foundation

public enum DisposalMethod: Codable, Sendable, Hashable {
    case removePermanently    // beneath-root unlinkat walker with AT_NODELETEBUSY
    case moveToTrash          // staged rename beneath parentFD, then FileManager.trashItem
    case tool(ToolCommand)    // in a catalog definition: a template with empty ids, filled per reviewed row
}

/// Persisted as scalars in UserDefaults, mirrored here for services.
public struct DisposalSettings: Codable, Sendable, Hashable {
    public var alwaysTrash = true                         // reversible by default
    public var confirmPermanentDeleteWhenNoTrash = true   // trashItem 3328 never falls back silently

    public init(alwaysTrash: Bool = true, confirmPermanentDeleteWhenNoTrash: Bool = true) {
        self.alwaysTrash = alwaysTrash
        self.confirmPermanentDeleteWhenNoTrash = confirmPermanentDeleteWhenNoTrash
    }
}

/// Who performs the item: the engine itself, or the privileged helper (root-owned items of a helper-backed
/// category; the engine only writes the records and maps the helper's answer).
public enum DisposalRoute: Codable, Sendable, Hashable {
    case direct
    case helper(HelperPathKind)
}

public struct PlannedDisposal: Codable, Sendable, Identifiable, Hashable {
    public var id: LocationKey { candidate.id }
    public var candidate: Candidate
    public var method: DisposalMethod
    public var route: DisposalRoute
    public var retainedCopies: [RetainedCopy]?

    public init(candidate: Candidate, method: DisposalMethod, route: DisposalRoute = .direct) {
        self.candidate = candidate
        self.method = method
        self.route = route
    }
}

public struct RefusedItem: Codable, Sendable, Hashable {
    public var candidateID: LocationKey
    public var path: String
    public var refusal: Refusal

    public init(candidateID: LocationKey, path: String, refusal: Refusal) {
        self.candidateID = candidateID
        self.path = path
        self.refusal = refusal
    }
}

public struct DisposalPlan: Codable, Sendable, Hashable {
    public static let maxAge: Duration = .seconds(900)   // older plans/findings are refused: re-scan instead
    public var runID: UUID
    public var module: Module
    public var createdAt: Date                  // from the scan the candidates came from
    public var items: [PlannedDisposal]
    public var refused: [RefusedItem]
    public var needsAdmin: [Candidate]          // handled by a privileged step later, never here
    public var cloudSynced: [LocationKey]       // always empty while iCloud items are view-only
    public var cloudConfirmed = false
    public var estimatedBytes: ByteCount        // allocated sum (clones may make the real gain smaller)
    public var trashBoundBytes: ByteCount       // goes to Trash: frees 0 bytes until the Trash is emptied

    public init(runID: UUID, module: Module, createdAt: Date, items: [PlannedDisposal], refused: [RefusedItem],
                needsAdmin: [Candidate], cloudSynced: [LocationKey], cloudConfirmed: Bool = false,
                estimatedBytes: ByteCount, trashBoundBytes: ByteCount) {
        self.runID = runID
        self.module = module
        self.createdAt = createdAt
        self.items = items
        self.refused = refused
        self.needsAdmin = needsAdmin
        self.cloudSynced = cloudSynced
        self.cloudConfirmed = cloudConfirmed
        self.estimatedBytes = estimatedBytes
        self.trashBoundBytes = trashBoundBytes
    }
}

public struct DisposalProgress: Sendable, Hashable {
    public var completed: Int
    public var total: Int
    public var currentPath: String?
    public var freedBytes: ByteCount
    public var trashedBytes: ByteCount

    public init(completed: Int, total: Int, currentPath: String? = nil, freedBytes: ByteCount,
                trashedBytes: ByteCount) {
        self.completed = completed
        self.total = total
        self.currentPath = currentPath
        self.freedBytes = freedBytes
        self.trashedBytes = trashedBytes
    }
}

public enum DisposalOutcome: String, Codable, Sendable, Hashable { case removed, trashed, partial, skipped, failed }

public enum DisposalFailure: Codable, Sendable, Hashable {
    case refused(Refusal)
    case error(GlintError)
    case partial(remainingEntries: Int, firstFailedPath: String, posixCode: Int32)
}

public struct DisposalItemResult: Codable, Sendable, Identifiable, Hashable {
    public var id: LocationKey
    public var origin: CandidateOrigin
    public var path: String
    public var method: DisposalMethod
    public var outcome: DisposalOutcome
    public var freedBytes: ByteCount        // only bytes actually unlinked (nlink == 1 at unlink time)
    public var trashedPath: String?         // resultingItemURL; collisions get a timestamp suffix
    public var failure: DisposalFailure?
    /// The operation outcome remains true even if the receipt could not be saved.
    public var historyWriteFailed: Bool?

    public init(id: LocationKey, origin: CandidateOrigin, path: String, method: DisposalMethod,
                outcome: DisposalOutcome, freedBytes: ByteCount, trashedPath: String? = nil,
                failure: DisposalFailure? = nil) {
        self.id = id
        self.origin = origin
        self.path = path
        self.method = method
        self.outcome = outcome
        self.freedBytes = freedBytes
        self.trashedPath = trashedPath
        self.failure = failure
    }
}

public struct DisposalReport: Codable, Sendable, Hashable {
    public var runID: UUID
    public var module: Module
    public var startedAt: Date
    public var finishedAt: Date
    public var results: [DisposalItemResult]
    public var freedBytes: ByteCount
    public var trashedBytes: ByteCount
    public var availableImportantBefore: ByteCount?   // volumeAvailableCapacityForImportantUsage
    public var availableImportantAfter: ByteCount?

    public init(runID: UUID, module: Module, startedAt: Date, finishedAt: Date, results: [DisposalItemResult],
                freedBytes: ByteCount, trashedBytes: ByteCount, availableImportantBefore: ByteCount? = nil,
                availableImportantAfter: ByteCount? = nil) {
        self.runID = runID
        self.module = module
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.results = results
        self.freedBytes = freedBytes
        self.trashedBytes = trashedBytes
        self.availableImportantBefore = availableImportantBefore
        self.availableImportantAfter = availableImportantAfter
    }

    public var measuredDelta: ByteCount? {
        guard let b = availableImportantBefore, let a = availableImportantAfter else { return nil }
        return a - b
    }
}

/// .unbounded: every .item must reach the summary lists.
public enum DisposalEvent: Sendable {
    case started(total: Int)
    case progress(DisposalProgress)       // throttled to ~10 Hz
    case item(DisposalItemResult)
    case finished(DisposalReport)
}

public protocol Disposing: Sendable {
    /// Dry run for review sheets: applies settings.alwaysTrash, revalidates nothing yet.
    func plan(_ candidates: [Candidate], module: Module, settings: DisposalSettings) async -> DisposalPlan
    /// Single-flight: one run at a time app-wide (a second call waits). Refuses an empty or expired plan.
    /// Per batch: load the CURRENT ignore rules (fail closed). Per item: re-check the owner app, re-check time
    /// rules, revalidate, write an intent DeletionRecord (fsync), dispose, write the result record.
    func execute(_ plan: DisposalPlan) -> AsyncStream<DisposalEvent>
    /// Scans that read a Trash wait for any running disposal first.
    func waitUntilIdle() async
    /// Put Back: rename(trashedPath -> original) when the original parent exists and the name is free.
    func putBack(_ record: DeletionRecord) async throws(GlintError) -> URL
    /// Check only recorded paths. An absent or replaced entry must not be offered for restore.
    func missingTrashEntries(_ records: [DeletionRecord]) async -> Set<DeletionRecord>
    var recordsToolActions: Bool { get }
    /// At launch: intent records without a result record (crash or force quit mid-run).
    func reconcile() async -> [DeletionRecord]
}

public extension Disposing {
    func missingTrashEntries(_ records: [DeletionRecord]) async -> Set<DeletionRecord> { [] }
    var recordsToolActions: Bool { false }
}

public enum DeletionPhase: String, Codable, Sendable, Hashable { case intent, result }

/// One JSON line in deletions-YYYY-MM.jsonl, fsynced per line. Source of truth for summaries, Put Back,
/// crash reconciliation and "trashed by Glint recently".
public struct DeletionRecord: Codable, Sendable, Hashable {
    public var ts: Date
    public var runID: UUID
    public var phase: DeletionPhase
    public var module: Module
    public var origin: CandidateOrigin
    public var path: String
    public var fingerprint: Fingerprint       // (fsid, inode) survive a same-volume move into the Trash
    public var bytes: ByteCount
    public var method: DisposalMethod
    public var stagingName: String?           // ".glint-trash-<UUID>" for moveToTrash
    public var outcome: DisposalOutcome?      // nil on intent records
    public var trashedPath: String?
    public var freedBytes: ByteCount
    public var error: String?                 // "domain#code"
    /// Appended as a second result with the same run, path and original timestamp.
    /// Optional to keep Beta 1 logs readable; the original 30-day window stays intact.
    public var restoredAt: Date?

    public init(ts: Date, runID: UUID, phase: DeletionPhase, module: Module, origin: CandidateOrigin, path: String,
                fingerprint: Fingerprint, bytes: ByteCount, method: DisposalMethod, stagingName: String? = nil,
                outcome: DisposalOutcome? = nil, trashedPath: String? = nil, freedBytes: ByteCount = 0,
                error: String? = nil) {
        self.ts = ts
        self.runID = runID
        self.phase = phase
        self.module = module
        self.origin = origin
        self.path = path
        self.fingerprint = fingerprint
        self.bytes = bytes
        self.method = method
        self.stagingName = stagingName
        self.outcome = outcome
        self.trashedPath = trashedPath
        self.freedBytes = freedBytes
        self.error = error
    }
}

public struct HistoryRead: Sendable {
    public let records: [DeletionRecord]
    public var complete: Bool
    public var damaged = false
    public init(records: [DeletionRecord], complete: Bool, damaged: Bool = false) {
        self.records = records
        self.complete = complete
        self.damaged = damaged
    }
}

public protocol DeletionLogging: Sendable {
    func readHistory(days: Int) async -> HistoryRead
    func expireHistory(keepingDays: Int) async -> Bool
    /// Appends one line and fsyncs before returning.
    func append(_ record: DeletionRecord) async throws(GlintError)
    /// Records of the last `days` days, newest first.
    func recent(days: Int) async -> [DeletionRecord]
}

extension DeletionLogging {
    public func readHistory(days: Int) async -> HistoryRead {
        HistoryRead(records: await recent(days: days), complete: false)
    }
    public func expireHistory(keepingDays: Int) async -> Bool { false }
}
