import Foundation
import GlintAutomationCore

struct OrganizationJournal: Codable, Sendable {
    let batches: [UndoBatch]
    let pending: PendingOrganization?
    let date: Date
    var undoing: UUID? = nil

    func save(_ url: URL) throws {
        let data = try JSONEncoder().encode(self)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try data.write(to: url, options: .atomic)
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.synchronize()
    }
}

extension AutomationModel {
    public func installRecovery(at url: URL) {
        journalURL = url
        do {
            let data = try Data(contentsOf: url)
            let journal = try JSONDecoder().decode(OrganizationJournal.self, from: data)
            var restored = journal.batches
            if let id = journal.undoing {
                preferences.autoSort = false
                guard journal.pending == nil,
                      let index = restored.firstIndex(where: { $0.moves.contains { $0.id == id } }),
                      let move = restored[index].moves.first(where: { $0.id == id }) else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                let batch = restored[index]
                if try move.undoCompleted(root: batch.root) {
                    let left = batch.moves.filter { $0.id != id }
                    if left.isEmpty { restored.remove(at: index) }
                    else { restored[index] = UndoBatch(root: batch.root, date: batch.date, moves: left) }
                }
                try OrganizationJournal(batches: restored, pending: nil, date: Date()).save(url)
                record(automationText("분류 취소 복구", "Undo recovered"),
                       automationText("이미 복원한 파일을 제외했습니다. 남은 파일은 직접 확인하세요.", "Restored files were excluded. Review any remaining moves."))
            } else if let pending = journal.pending {
                preferences.autoSort = false
                if let move = try pending.recover() {
                    let root = move.source.deletingLastPathComponent()
                    var batch = [move]
                    if let last = restored.last, last.date == journal.date, last.root.path == root.path {
                        batch = restored.removeLast().moves + batch
                    }
                    restored.append(UndoBatch(root: root, date: journal.date, moves: batch))
                    record(automationText("분류 복구", "Sorting recovered"), automationText("중단된 이동을 확인했습니다. 파일 분류에서 취소할 수 있습니다.", "An interrupted move was verified. You can undo it in Organize Files."))
                }
                try OrganizationJournal(batches: Array(restored.suffix(20)), pending: nil, date: Date()).save(url)
            }
            journalBlocked = false
            undoBatches = Array(restored.suffix(20))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && !FileManager.default.fileExists(atPath: url.path) {
            // RC 3 used preferences only. The first checkpoint imports those batches.
        } catch {
            blockJournal()
        }
    }

    func archiveBlockedJournal() {
        guard journalBlocked, busy == nil, let url = journalURL else { return }
        do {
            let fm = FileManager.default
            let attributes = try fm.attributesOfItem(atPath: url.path)
            guard attributes[.type] as? FileAttributeType == .typeRegular else { throw CocoaError(.fileReadCorruptFile) }
            let backup = url.deletingLastPathComponent().appending(path: "undo-archive-\(UUID().uuidString).json")
            try fm.copyItem(at: url, to: backup)
            try OrganizationJournal(batches: [], pending: nil, date: Date()).save(url)
            undoBatches = []
            preferences.autoSort = false
            journalBlocked = false
            record(automationText("복구 기록 보관", "Undo data archived"), backup.lastPathComponent)
        } catch { blockJournal() }
    }

    func blockJournal() {
        journalBlocked = true
        preferences.autoSort = false
        issue(automationText("파일 분류 중지", "Sorting stopped"), automationText("복원 기록을 확인할 수 없습니다. 원래 폴더와 이동 위치를 확인한 뒤 앱을 다시 여세요.", "Cannot verify recovery information. Check the original folder and destination, then reopen Glint."))
    }

    func checkpoint(_ batches: [UndoBatch], pending: PendingOrganization? = nil, date: Date = Date(), undoing: UUID? = nil) async -> Bool {
        guard let journalURL else { return true }
        let state = OrganizationJournal(batches: batches, pending: pending, date: date, undoing: undoing)
        do {
            try await Task.detached(priority: .utility) { try state.save(journalURL) }.value
            return true
        } catch {
            blockJournal()
            return false
        }
    }
}
