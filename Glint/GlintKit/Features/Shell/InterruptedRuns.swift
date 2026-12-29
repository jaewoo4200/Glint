// GlintFeatures · InterruptedRuns: what a run cut off by a crash, a force quit or power loss left behind, put right
// at the next launch.
//
// DisposalEngine writes an item's intent record, renames the item to ".glint-trash-<UUID>" next to where it was, moves
// it to the Trash and writes the result record (Remover.stageAndTrash). A process that dies between the rename and the
// Trash move leaves the item hidden in its own folder under the staging name. `Disposing.reconcile()` lists the intent
// records that have no result; this gives each staged item its own name back and writes a result record ("건너뜀" in
// 기록: nothing was disposed), so the next launch does not list it again.
//
// Nothing else is touched. An intent with no staged item (the crash came before the rename, after the Trash move, or
// during a permanent removal) stays as it is, and 기록 keeps showing it as interrupted.
import Darwin
import Foundation
import GlintCore

enum InterruptedRuns {
    /// The prefix DisposalEngine gives every staging name.
    static let stagingPrefix = ".glint-trash-"

    /// Restores every orphan in `orphans` that was written before `before` (this process's own runs are never a
    /// crash's: a record from a run in flight would otherwise be "restored" under the engine's feet) and logs each one
    /// restored. Returns the result records written.
    @discardableResult
    static func recover(_ orphans: [DeletionRecord], before: Date, log: any DeletionLogging,
                        now: Date = Date()) async -> [DeletionRecord] {
        var written: [DeletionRecord] = []
        for record in orphans where record.ts < before && restoreStaged(record) {
            var result = record
            result.ts = now
            result.phase = .result
            result.outcome = .skipped
            result.freedBytes = 0
            result.trashedPath = nil
            // If the append fails the item is still back under its own name: the next launch lists the intent again,
            // finds no staged item and leaves it be.
            do {
                try await log.append(result)
                written.append(result)
            } catch {
                HistoryWriteWarning.report()
            }
        }
        return written
    }

    /// Renames one staged item back to its original path: only a Trash move's intent, only a staging name of the
    /// engine's own form, only the item the record names (same inode), and never over anything that took the name
    /// since (RENAME_EXCL), nor through a symbolic link anywhere in either path (RENAME_NOFOLLOW_ANY, as the engine).
    static func restoreStaged(_ record: DeletionRecord) -> Bool {
        guard record.phase == .intent, case .moveToTrash = record.method, let staging = record.stagingName,
              staging.hasPrefix(stagingPrefix), staging.count > stagingPrefix.count, !staging.contains("/"),
              record.path.hasPrefix("/") else { return false }
        let original = record.path
        let parent = (original as NSString).deletingLastPathComponent
        let staged = (parent as NSString).appendingPathComponent(staging)
        var st = stat()
        guard lstat(staged, &st) == 0, UInt64(st.st_ino) == record.fingerprint.inode else { return false }
        return renamex_np(staged, original, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0
    }
}
