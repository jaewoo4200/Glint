import Foundation

/// Automations use the same receipts as Cleanup. Keep the existing module and origin
/// encoding so a downgrade can still read the whole month's history.
public enum AutomationTrash {
    public struct Result: Sendable {
        public let moved: Bool
        public let warning: Bool
        public let detail: String?
    }

    public static func move(_ url: URL, cache: Bool, run: UUID, log: any DeletionLogging,
                            perform: @Sendable () throws -> URL?) async -> Result {
        let path = url.path
        func identity(_ path: String) -> Fingerprint? {
            var st = stat()
            guard let volume = ClutterContent.fsid(ofParentOf: path), lstat(path, &st) == 0,
                  st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1, st.st_uid == geteuid()
            else { return nil }
            return Fingerprint(stat: st, fsid: volume)
        }
        guard let fp = identity(path), !Task.isCancelled else {
            return Result(moved: false, warning: false, detail: nil)
        }
        var receipt = DeletionRecord(ts: Date(), runID: run, phase: .intent, module: .cleanup,
                                     origin: .junk(category: cache ? "automation.cache" : "automation.installer"),
                                     path: path, fingerprint: fp, bytes: fp.allocatedBytes, method: .moveToTrash)
        do { try await log.append(receipt) } catch {
            HistoryWriteWarning.report()
            return Result(moved: false, warning: true, detail: nil)
        }
        receipt.phase = .result
        var detail: String?
        do {
            guard !Task.isCancelled, identity(path) == fp else { throw CocoaError(.fileReadUnknown) }
            // The storage adapter also checks the preview snapshot, locks, mounts and running apps.
            let target = try perform()
            receipt.outcome = .trashed
            // macOS can grant access to this item while denying open() on the
            // Trash directory. Query the returned item without listing its parent.
            var after = stat()
            var volume = statfs()
            if let target, target.isFileURL, lstat(target.path, &after) == 0,
               after.st_mode & S_IFMT == S_IFREG, after.st_nlink == 1, after.st_uid == geteuid(),
               statfs(target.path, &volume) == 0, Posix.fsid(volume) == fp.fsid,
               after.st_ino == fp.inode,
               Fingerprint(stat: after, fsid: fp.fsid).birthtimeNanoseconds == fp.birthtimeNanoseconds {
                receipt.trashedPath = target.path
            }
        } catch {
            receipt.outcome = .failed
            receipt.error = "automation#\((error as NSError).code)"
            detail = error.localizedDescription
        }
        let moved = receipt.outcome == .trashed
        var warning = moved && receipt.trashedPath == nil
        do { try await log.append(receipt) } catch { warning = true }
        if warning { HistoryWriteWarning.report() }
        return Result(moved: moved, warning: warning, detail: detail)
    }
}
