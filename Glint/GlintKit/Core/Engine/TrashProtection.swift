import Foundation

struct TrashProtection: Sendable {
    private struct Key: Hashable {
        let volume: UInt64
        let inode: UInt64
        init(_ fp: Fingerprint) { volume = fp.fsid; inode = fp.inode }
    }
    private let protected: Set<Key>
    private let restored: Set<Key>
    let complete: Bool

    init(_ history: HistoryRead) {
        restored = Set(history.records.compactMap { $0.restoredAt != nil ? Key($0.fingerprint) : nil })
        complete = history.complete && !history.damaged
        // Protect intents too. A crash between moving a file and recording its result
        // must not make the file a candidate for permanent removal.
        protected = Set(history.records.compactMap { r in
            r.outcome == .trashed || (r.phase == .intent && r.method == .moveToTrash) ? Key(r.fingerprint) : nil
        })
    }

    func wasRestored(_ fp: Fingerprint) -> Bool { restored.contains(Key(fp)) }

    func permits(_ candidate: Candidate) -> Bool {
        complete && !protected.contains(Key(candidate.fingerprint))
    }

    static func applies(_ candidate: Candidate) -> Bool {
        if case .volumeTrash = candidate.root.kind { return true }
        if case .junk(let id) = candidate.origin, ["volumeTrash", "userTrash"].contains(id) { return true }
        return false
    }
}
