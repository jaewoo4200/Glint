// GlintCore engine · Remover: the two primitive disposals, both acting through an open parent descriptor.
//
//   removeTree: beneath the parent, unlinkat every entry depth-first with AT_NODELETEBUSY; never follows symlinks,
//               never crosses into another volume, never touches dataless (iCloud) entries.
//   stageAndTrash: rename the leaf to ".glint-trash-<uuid>" in place (RENAME_EXCL, no symlinks, beneath), check the
//               inode moved with it, hand the staged name to FileManager.trashItem, then rename it back to its own
//               name inside the Trash.
import Darwin
import Foundation

public struct RemovalOutcome: Sendable, Hashable {
    public var freedBytes: Int64 = 0          // bytes of files that were the last link
    public var removedEntries = 0
    public var remainingEntries = 0
    public var firstFailure: PosixError? = nil

    public var isComplete: Bool { remainingEntries == 0 && firstFailure == nil }
}

public enum Remover {
    /// Removes `target.leaf` (file, symlink or whole directory) beneath `target.parent`.
    public static func removeTree(_ target: borrowing DisposalTarget, isCancelled: () -> Bool = { false }) -> RemovalOutcome {
        var outcome = RemovalOutcome()
        let fp = target.fingerprint
        if fp.isDirectory {
            switch target.parent.openChild(target.leaf, beneath: true) {
            case .failure(let e):
                outcome.firstFailure = e
                outcome.remainingEntries = 1
                return outcome
            case .success(let dir):
                guard case .success(let st) = dir.stat(), st.st_ino == fp.inode else {
                    outcome.firstFailure = PosixError(code: ESTALE, operation: "fstat", path: target.leaf)
                    outcome.remainingEntries = 1
                    return outcome
                }
                guard case .success(let sfs) = dir.statfs() else {
                    outcome.firstFailure = PosixError(operation: "fstatfs", path: target.leaf)
                    outcome.remainingEntries = 1
                    return outcome
                }
                emptyDirectory(dir, fsid: Posix.fsid(sfs), path: target.leaf, outcome: &outcome, isCancelled: isCancelled)
            }
            guard outcome.remainingEntries == 0 else { return outcome }
        }
        switch target.parent.unlink(target.leaf, isDirectory: fp.isDirectory) {
        case .success:
            outcome.removedEntries += 1
            if !fp.isDirectory && fp.linkCount <= 1 { outcome.freedBytes += fp.allocatedBytes }
        case .failure(let e):
            outcome.remainingEntries += 1
            if outcome.firstFailure == nil { outcome.firstFailure = e }
        }
        return outcome
    }

    private static func emptyDirectory(_ dir: borrowing DirHandle, fsid: UInt64, path: String,
                                       outcome: inout RemovalOutcome, isCancelled: () -> Bool) {
        if isCancelled() { outcome.remainingEntries += 1; return }
        let entries: [DirectoryEntry]
        switch DirectoryLister.list(dir) {
        case .success(let e): entries = e
        case .failure(let e):
            outcome.remainingEntries += 1
            if outcome.firstFailure == nil { outcome.firstFailure = PosixError(code: e.code, operation: e.operation, path: path) }
            return
        }
        for entry in entries {
            let entryPath = path + "/" + entry.name
            if entry.error != 0 || entry.isDataless {
                outcome.remainingEntries += 1
                if outcome.firstFailure == nil {
                    outcome.firstFailure = PosixError(code: entry.error != 0 ? entry.error : EDEADLK, operation: "list", path: entryPath)
                }
                continue
            }
            if entry.kind == .directory {
                switch dir.openChild(entry.name, beneath: true) {
                case .failure(let e):
                    outcome.remainingEntries += 1
                    if outcome.firstFailure == nil { outcome.firstFailure = PosixError(code: e.code, operation: e.operation, path: entryPath) }
                    continue
                case .success(let child):
                    guard case .success(let csfs) = child.statfs(), Posix.fsid(csfs) == fsid else {
                        // A mount point or firmlink inside the tree: never crossed.
                        outcome.remainingEntries += 1
                        if outcome.firstFailure == nil { outcome.firstFailure = PosixError(code: EXDEV, operation: "openat", path: entryPath) }
                        continue
                    }
                    let before = outcome.remainingEntries
                    emptyDirectory(child, fsid: fsid, path: entryPath, outcome: &outcome, isCancelled: isCancelled)
                    if outcome.remainingEntries != before { continue }   // something stayed: keep the folder
                }
            }
            switch dir.unlink(entry.name, isDirectory: entry.kind == .directory) {
            case .success:
                outcome.removedEntries += 1
                if entry.kind != .directory && entry.linkCount <= 1 { outcome.freedBytes += entry.allocatedBytes }
            case .failure(let e):
                outcome.remainingEntries += 1
                if outcome.firstFailure == nil { outcome.firstFailure = PosixError(code: e.code, operation: e.operation, path: entryPath) }
            }
        }
    }

    public struct TrashOutcome: Sendable, Hashable {
        public var trashedPath: String
        public var stagingName: String
    }

    public enum TrashFailure: Error, Sendable, Hashable {
        case stagingFailed(PosixError)
        case inodeMismatchAfterStaging        // the batch halts on this: something raced the rename
        case trashUnsupported(code: Int)       // Cocoa 3328 / -120 etc.; the item was renamed back
        case trashFailed(code: Int)            // other Cocoa error; the item was renamed back
        case restoreFailed(PosixError)         // renamed back failed: the item keeps its staging name
    }

    /// Moves `target.leaf` to the Trash of its volume. `stagingName` lets the caller write the intent record
    /// before the rename, so a crash in between can be reconciled.
    public static func stageAndTrash(_ target: borrowing DisposalTarget, stagingName: String) -> Result<TrashOutcome, TrashFailure> {
        if case .failure(let e) = target.parent.renameChild(target.leaf, to: stagingName) {
            return .failure(.stagingFailed(e))
        }
        guard case .success(let st) = target.parent.lstat(stagingName), st.st_ino == target.fingerprint.inode else {
            return .failure(.inodeMismatchAfterStaging)
        }
        let stagedURL = URL(filePath: target.parentPath).appending(path: stagingName)
        var resulting: NSURL?
        do {
            try FileManager.default.trashItem(at: stagedURL, resultingItemURL: &resulting)
        } catch {
            let code = (error as NSError).code
            if case .failure(let e) = target.parent.renameChild(stagingName, to: target.leaf) {
                return .failure(.restoreFailed(e))
            }
            let unsupported = code == NSFeatureUnsupportedError || code == 3328 || code == -120
            return .failure(unsupported ? .trashUnsupported(code: code) : .trashFailed(code: code))
        }
        guard let trashed = resulting as URL? else {
            return .success(TrashOutcome(trashedPath: stagedURL.path(percentEncoded: false), stagingName: stagingName))
        }
        // Give it its own name back inside the Trash (RENAME_EXCL: never replace a same-named item there).
        let trashDir = trashed.deletingLastPathComponent().path(percentEncoded: false)
        let stagedLeaf = trashed.lastPathComponent
        var finalPath = trashed.path(percentEncoded: false)
        let candidates = [target.leaf] + (1...20).map { "\(target.leaf) \($0)" }
        switch DirHandle.open(path: trashDir) {
        case .success(let dir):
            for name in candidates {
                if case .success = dir.renameChild(stagedLeaf, to: name) {
                    finalPath = trashDir + "/" + name
                    break
                }
            }
        case .failure:
            // Listing ~/.Trash needs Full Disk Access, renaming a known item inside it does not: path-based
            // rename with RENAME_EXCL so nothing already in the Trash is ever replaced.
            for name in candidates {
                let destination = trashDir + "/" + name
                if renamex_np(trashed.path(percentEncoded: false), destination, UInt32(RENAME_EXCL | RENAME_NOFOLLOW_ANY)) == 0 {
                    finalPath = destination
                    break
                }
            }
        }
        return .success(TrashOutcome(trashedPath: finalPath, stagingName: stagingName))
    }
}
