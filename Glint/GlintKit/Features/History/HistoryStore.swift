import Foundation
import GlintCore
import Observation

/// "기록": the deletion log of the last 30 days grouped into runs (one row per cleanup), and the last scans.
/// Restore receipts are appended to the existing log. Missing or replaced entries are rechecked on each load.
@Observable
public final class HistoryStore {
    public static let days = 30

    /// One disposed (or attempted) item: its result record, or the intent record when no result was written
    /// (the run was interrupted).
    public struct Item: Identifiable, Hashable {
        public var id: String
        public var record: DeletionRecord
        public var outcome: DisposalOutcome?
        /// What the row is called. A row a tool removed (simctl) is named by its category as 정리's review names it
        /// ("쓸 수 없는 시뮬레이터", "쓸 수 없는 런타임"): its path ends in a device UDID or a disk image id that says
        /// nothing, and the record keeps no scan-time name. Its path line still tells two such rows apart. Every
        /// other row is the leaf of its path.
        public var name: String {
            if case .tool = record.method, case .junk(let category) = record.origin {
                return CleanupCopy.categoryTitle(category)
            }
            return (record.path as NSString).lastPathComponent
        }
        /// A tool's row (simctl): removed by the tool, never in the Trash.
        public var isToolRow: Bool { if case .tool = record.method { true } else { false } }
        public var path: String { record.path }
        public var bytes: ByteCount { record.bytes }
        public var freedBytes: ByteCount { record.freedBytes }
        public var isInterrupted: Bool { outcome == nil }
        /// In the Trash with a recorded location: the only thing Put Back can restore.
        public var isInTrash: Bool { outcome == .trashed && record.trashedPath != nil }
    }

    /// One cleanup run (one runID): when, which module, what happened to its items. A checkup's run is labelled 점검
    /// (RunRecorder relabels the plans it runs through 정리's and 잡동사니's stores), and a tool's rows are on record
    /// like every other item, so a run reads the numbers its done screen read.
    public struct Run: Identifiable, Hashable {
        public var id: UUID
        public var module: Module
        public var startedAt: Date
        public var finishedAt: Date
        public var items: [Item]
        public var freedBytes: ByteCount
        public var trashedBytes: ByteCount
        public var failedCount: Int
        public var skippedCount: Int
        public var interruptedCount: Int
        public var trashedCount: Int

        /// Freed plus moved to the Trash: 점검's done hero and bar (CheckupStore.Report.cleanedBytes).
        public var cleanedBytes: ByteCount { freedBytes + trashedBytes }
    }

    public enum PutBackResult: Equatable {
        case restored(name: String, to: String)
        case failed(name: String, reason: String)
    }

    public private(set) var runs: [Run] = []
    public private(set) var lastScans: [ModuleScanSummary] = []
    public private(set) var hasLoaded = false
    public private(set) var lastScansError: GlintError?
    @ObservationIgnored private var loadVersion = 0
    public private(set) var missing: Set<String> = []
    public private(set) var restoreReceiptFailed = false
    public private(set) var restored: Set<String> = []
    public private(set) var restoring: Set<String> = []
    public private(set) var lastPutBack: PutBackResult?
    /// Why the last Put Back of an item failed (item id → one sentence), shown on the item's own row.
    public private(set) var failedPutBack: [String: String] = [:]
    public private(set) var needsRestoreAccess: Set<String> = []
    public private(set) var settingsHelp: String?

    /// A Put Back took an item out of the Trash: AppModel has the Trash sized again.
    @ObservationIgnored var onTrashChanged: (() -> Void)?

    private let services: Services

    private let defaults: UserDefaults?
    private(set) var ledger = SpaceLedger()
    func observeSpace(_ before: Int64, _ after: Int64) {
        ledger.record(before: before, after: after)
        if let data = try? JSONEncoder().encode(ledger) { defaults?.set(data, forKey: "history.space.v1") }
    }
    public private(set) var incomplete = false
    public private(set) var damaged = false
    public private(set) var expiryFailed = false
    public private(set) var retention: Int
    public private(set) var restoringBatch = false
    public private(set) var batchSummary = ""
    public var search = ""

    public init(services: Services, defaults: UserDefaults? = nil) {
        self.services = services
        self.defaults = defaults
        if let data = defaults?.data(forKey: "history.space.v1"),
           let saved = try? JSONDecoder().decode(SpaceLedger.self, from: data) { ledger = saved }
        retention = defaults?.integer(forKey: "history.retention") ?? 0
    }

    public func setRetention(_ days: Int) async {
        guard [0, 30, 90, 365].contains(days) else { return }
        defaults?.set(days, forKey: "history.retention")
        retention = days
        await load()
    }

    public var matches: [Run] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return runs }
        return Self.group(runs.flatMap(\.items).filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.path.localizedCaseInsensitiveContains(q) ||
            $0.record.module.plainTitle.localizedCaseInsensitiveContains(q)
        }.map(\.record))
    }

    public func restoreBatch(_ items: [Item]) async {
        guard !restoringBatch, restoring.isEmpty else { return }
        restoringBatch = true
        defer { restoringBatch = false }
        let current = Set(runs.flatMap(\.items))
        var succeeded = 0, tried = 0
        for item in items where current.contains(item) && canPutBack(item) {
            if Task.isCancelled { break }
            tried += 1
            await restoreItem(item)
            if isRestored(item) { succeeded += 1 }
            if restoreReceiptFailed { break }
        }
        batchSummary = L("\(tried)개 중 \(succeeded)개 복원 · 미처리 \(items.count - tried)개",
                         "Restored \(succeeded) of \(tried) attempted · \(items.count - tried) unprocessed")
        await load()
    }

    public var auditLogDirectory: URL { AppPaths.deletionLogDirectory }

    /// Every item of every run in the window (the sheet's summary line).
    public var totalItemCount: Int { runs.reduce(0) { $0 + $1.items.count } }
    public var restorableCount: Int { runs.reduce(0) { sum, run in sum + run.items.filter(canPutBack).count } }

    public func load() async {
        loadVersion &+= 1
        let version = loadVersion
        let expired = retention == 0 ? true : await services.deletionLog.expireHistory(keepingDays: retention)
        let read = await services.deletionLog.readHistory(days: Self.days)
        let records = read.records
        let grouped = Self.group(records)
        let items = grouped.flatMap(\.items).filter(\.isInTrash)
        let missingRecords = await services.disposal.missingTrashEntries(
            items.filter { $0.record.restoredAt == nil }.map(\.record))
        guard version == loadVersion else { return }
        restored.formUnion(items.filter { $0.record.restoredAt != nil }.map(\.id))
        missing = Set(items.filter { missingRecords.contains($0.record) }.map(\.id))
        incomplete = !read.complete
        damaged = read.damaged
        expiryFailed = !expired
        runs = grouped
        do {
            lastScans = try await services.lastScans.load().sorted { $0.finishedAt > $1.finishedAt }
            lastScansError = nil
        } catch {
            lastScans = []
            lastScansError = error
        }
        hasLoaded = true
    }

    public func isRestored(_ item: Item) -> Bool { restored.contains(item.id) }
    public func canPutBack(_ item: Item) -> Bool { item.isInTrash && !missing.contains(item.id) && !restored.contains(item.id) && !restoring.contains(item.id) }

    /// Moves a trashed item back to where it was. Reports the outcome in `lastPutBack` (the sheet's status line).
    public func putBack(_ item: Item) async {
        guard !restoringBatch else { return }
        batchSummary = ""
        await restoreItem(item)
    }

    private func restoreItem(_ item: Item) async {
        guard canPutBack(item) else { return }
        restoring.insert(item.id)
        defer { restoring.remove(item.id) }
        do {
            let url = try await services.disposal.putBack(item.record)
            restored.insert(item.id)
            // Keep the original ts so a restore never counts as a new cleanup or extends retention.
            var receipt = item.record
            receipt.restoredAt = Date()
            do { try await services.deletionLog.append(receipt) } catch {
                restoreReceiptFailed = true
                HistoryWriteWarning.report()
            }
            failedPutBack[item.id] = nil
            needsRestoreAccess.remove(item.id)
            lastPutBack = .restored(name: item.name, to: url.path(percentEncoded: false))
            onTrashChanged?()
        } catch {
            if Self.isAccessError(error) { needsRestoreAccess.insert(item.id) }
            else { needsRestoreAccess.remove(item.id) }
            let reason = Self.reason(error, item: item)
            failedPutBack[item.id] = reason
            lastPutBack = .failed(name: item.name, reason: reason)
            // A refused item can come back to the Trash under another name: read the log again so the next try asks
            // for it where it is.
            await load()
        }
    }

    public func reveal(_ url: URL) async { await services.workspace.revealInFinder([url]) }

    public func openRestoreSettings() async {
        let opened = await services.workspace.openFullDiskAccessSettings()
        settingsHelp = opened ? L("Glint의 전체 디스크 접근을 허용한 뒤 앱을 다시 열고 재시도해 주세요.", "Give Glint Full Disk Access. Reopen Glint and retry.")
            : L("시스템 설정 → 개인정보 보호 및 보안 → 전체 디스크 접근에서 Glint를 허용해 주세요.", "Allow Glint in System Settings → Privacy & Security → Full Disk Access.")
    }

    static func isAccessError(_ error: GlintError) -> Bool {
        switch error {
        case .permissionDenied(_, let code), .posix(let code, _, _): code == EPERM || code == EACCES
        // .needsAdministrator from a put-back means "register the helper", not "allow Full Disk Access".
        default: false
        }
    }

    static func reason(_ error: GlintError, item: Item) -> String {
        if case .needsAdministrator = error {
            return L("시스템 항목이라 관리자 헬퍼가 있어야 되돌릴 수 있어요. 설정 › 일반에서 등록한 뒤 다시 시도해 주세요.", "Restoring this system item requires the admin helper. Register it in Settings › General and retry.")
        }
        if case .blockedBySafetyPolicy(_, .changed(DisposalEngine.trashContents)) = error {
            return L("휴지통에 있는 항목이 Glint가 옮긴 그대로인지 확인할 수 없어서 되돌리지 않았어요. 앱을 다시 설치해 주세요.", "Couldn’t verify the item in Trash. Restore blocked. Reinstall the app.")
        }
        if case .blockedBySafetyPolicy(_, .changed(DisposalEngine.jobProgram)) = error {
            return L("이 항목이 실행하는 프로그램이 없거나 시스템 소유가 아니에요. 앱을 먼저 되돌리거나 다시 설치해 주세요.", "The target program is missing or not system-owned. Restore or reinstall the app first.")
        }
        if case .toolFailed(DisposalEngine.helperNoAnswerCommand, _, _) = error {
            return L("관리자 헬퍼가 응답하지 않았어요. 잠시 뒤 다시 시도해 주세요.", "The admin helper didn’t respond. Try again later.")
        }
        if case .toolFailed(_, _, let detail) = error, detail.contains(HelperReason.heldByTheHelper) {
            return L("되돌리지 못했어요. 항목은 관리자 헬퍼가 보관하고 있고, 다시 시도하면 이어서 해요.", "Restore interrupted. The admin helper holds the item. Retry to resume.")
        }
        if isAccessError(error) {
            return L("휴지통 접근 권한이 부족해요. Finder에서 직접 옮기거나 전체 디스크 접근을 확인해 주세요.", "Trash access denied. Move the item in Finder or check Full Disk Access.")
        }
        return switch error {
        case .notFound(let path) where path == item.record.trashedPath: L("휴지통에 더 이상 없어요.", "No longer in Trash.")
        case .notFound: L("원래 있던 폴더가 없어요.", "The original folder is missing.")
        case .permissionDenied(_, let code) where code == EEXIST: L("원래 위치에 같은 이름의 항목이 있어요.", "An item with this name already exists at the original location.")
        case .permissionDenied, .needsAdministrator: L("권한이 없어 옮기지 못했어요.", "No permission to move this item.")
        default: RecordText.failure(error)
        }
    }

    // MARK: Grouping

    /// Records (any order) → runs, newest first. Within a run one item per path: the result record wins over the
    /// intent; items still in the Trash come first, then by size, largest first.
    public static func group(_ records: [DeletionRecord]) -> [Run] {
        var byRun: [UUID: [DeletionRecord]] = [:]
        for record in records { byRun[record.runID, default: []].append(record) }
        let runs = byRun.map { runID, records -> Run in
            var byPath: [String: DeletionRecord] = [:]
            for record in records {
                if let existing = byPath[record.path], existing.phase == .result {
                    // recent() is newest-first. A receipt supersedes its original, never the reverse.
                    if existing.restoredAt != nil || record.restoredAt == nil { continue }
                }
                byPath[record.path] = record
            }
            let items = byPath.values.map { r in
                Item(id: "\(runID.uuidString)|\(r.path)", record: r, outcome: r.phase == .result ? r.outcome : nil)
            }
            .sorted { a, b in
                if a.isInTrash != b.isInTrash { return a.isInTrash }   // what can still be put back comes first
                return a.bytes != b.bytes ? a.bytes > b.bytes : a.path < b.path
            }
            let stamps = records.map(\.ts)
            return Run(id: runID, module: records[0].module,
                       startedAt: stamps.min() ?? .distantPast, finishedAt: stamps.max() ?? .distantPast,
                       items: items,
                       freedBytes: items.reduce(0) { $0 + $1.freedBytes },
                       trashedBytes: items.filter { $0.outcome == .trashed }.reduce(0) { $0 + $1.bytes },
                       failedCount: items.filter { $0.outcome == .failed || $0.outcome == .partial }.count,
                       skippedCount: items.filter { $0.outcome == .skipped }.count,
                       interruptedCount: items.filter(\.isInterrupted).count,
                       trashedCount: items.filter { $0.outcome == .trashed }.count)
        }
        return runs.sorted { $0.finishedAt != $1.finishedAt ? $0.finishedAt > $1.finishedAt : $0.id.uuidString < $1.id.uuidString }
    }
}
