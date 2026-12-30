import Foundation

/// A promise made on the review screen. A selected ancestor also consumes a copy.
public struct RetainedCopy: Codable, Sendable, Hashable {
    let candidate: Candidate
    let length: Int64?
    let digest: String?

    func matchesTarget(_ file: Candidate, cache: DigestMemo) -> Bool {
        guard let length, let digest else { return true }
        let fp = file.fingerprint
        guard fp.fileType == S_IFREG else { return true }
        let ref = ClutterFileRef(path: file.path, inode: fp.inode, logicalBytes: length,
                                 mtimeNanoseconds: fp.mtimeNanoseconds, fsid: fp.fsid)
        return ClutterContent.digest(of: ref, limit: nil, cache: cache) == digest
    }

    func valid(policy: SafetyPolicy, ignore: IgnoreMatcher, cache: DigestMemo) -> Bool {
        guard case .success(let current) = policy.revalidate(candidate, ignore: ignore),
              current == candidate.fingerprint, current.fileType == S_IFREG,
              candidate.cloud == .local else { return false }
        guard let length, let digest else { return true } // similar pictures have distinct contents
        let ref = ClutterFileRef(path: candidate.path, inode: current.inode, logicalBytes: length,
                                 mtimeNanoseconds: current.mtimeNanoseconds, fsid: current.fsid)
        return ClutterContent.digest(of: ref, limit: nil, cache: cache) == digest
    }
}

extension DisposalPlan {
    /// Called for review, checkup and retries. Never silently remove a whole group.
    public mutating func protectCopies(in result: ClutterResult) {
        guard !items.isEmpty else { return }
        let files = Dictionary(result.files.map { ($0.id, $0.candidate) }, uniquingKeysWith: { a, _ in a })
        let paths = Dictionary(items.enumerated().map { ($1.candidate.path, $0) }, uniquingKeysWith: { a, _ in a })
        var blocked = Set<Int>()
        func covering(_ file: Candidate) -> Int? {
            var path = file.path
            while path.count > 1 {
                if let index = paths[path] { return index }
                path = (path as NSString).deletingLastPathComponent
            }
            return nil
        }
        func protect(_ members: [LocationKey], length: Int64?, digest: String?) {
            var affected = Set<Int>()
            var saved: Candidate?
            for id in members {
                guard let file = files[id] else { continue }
                if let i = covering(file) { affected.insert(i) }
                else if saved == nil { saved = file }
            }
            guard let saved else { blocked.formUnion(affected); return }
            let proof = RetainedCopy(candidate: saved, length: length, digest: digest)
            for i in affected {
                if items[i].retainedCopies == nil { items[i].retainedCopies = [] }
                items[i].retainedCopies?.append(proof)
            }
        }
        for group in result.duplicateGroups { protect(group.files, length: group.bytesEach, digest: group.digest) }
        for group in result.similarGroups { protect(group.files, length: nil, digest: nil) }
        for i in blocked.sorted(by: >) {
            let c = items.remove(at: i).candidate
            refused.append(RefusedItem(candidateID: c.id, path: c.path, refusal: .changed("retainedCopy")))
            estimatedBytes -= c.allocatedBytes
            trashBoundBytes -= c.allocatedBytes
        }
    }
}
