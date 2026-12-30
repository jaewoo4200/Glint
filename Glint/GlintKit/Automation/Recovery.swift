import Foundation
import GlintAutomationCore

struct OrganizationJournal: Codable, Sendable {
    let batches: [UndoBatch]
    let pending: PendingOrganization?
    let date: Date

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
            if let pending = journal.pending {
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
            undoBatches = Array(restored.suffix(20))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile && !FileManager.default.fileExists(atPath: url.path) {
            // RC 3 used preferences only. The first checkpoint imports those batches.
        } catch {
            blockJournal()
        }
    }

    func blockJournal() {
        journalBlocked = true
        preferences.autoSort = false
        issue(automationText("파일 분류 중지", "Sorting stopped"), automationText("복원 기록을 확인할 수 없습니다. 원래 폴더와 이동 위치를 확인한 뒤 앱을 다시 여세요.", "Cannot verify recovery information. Check the original folder and destination, then reopen Glint."))
    }

    func checkpoint(_ batches: [UndoBatch], pending: PendingOrganization? = nil, date: Date = Date()) async -> Bool {
        guard let journalURL else { return true }
        let state = OrganizationJournal(batches: batches, pending: pending, date: date)
        do {
            try await Task.detached(priority: .utility) { try state.save(journalURL) }.value
            return true
        } catch {
            blockJournal()
            return false
        }
    }
}
