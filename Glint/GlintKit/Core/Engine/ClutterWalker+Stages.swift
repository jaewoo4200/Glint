// GlintCore engine · the stages of a clutter scan after the walk: unfinished downloads, duplicate digests (full
// digests on a bounded pool, result order fixed whatever the pool size), image fingerprints, and the result.
import Foundation

extension ClutterWalker {
    // MARK: Unfinished downloads

    /// Marks browser leftovers among the Downloads rows. Browser records are read only when a row needs them.
    func markIncompleteDownloads() {
        let browsers = downloads.map { IncompleteDownloadRules.browser(forName: $0.seen.entry.name, isDirectory: $0.seen.entry.kind == .directory) }
        guard browsers.contains(where: { $0 != nil }) else { return }
        let chromium = browsers.contains(.chromiumFamily) ? ChromiumHistory.records(environment: environment) : [:]
        let safari = browsers.contains(.safari) && fullDiskAccess == .granted ? SafariDownloads.historyRecords(environment: environment) : [:]
        for index in downloads.indices {
            guard let browser = browsers[index] else { continue }
            let row = downloads[index]
            let key = EngineEnvironment.normalized(row.seen.path)
            let confirmed: BrowserDownloadRecord? = browser == .safari ? safari[key] : chromium[key]
            let own = browser == .safari ? SafariDownloads.bundleProgress(bundlePath: row.seen.path) : nil
            let received = confirmed?.receivedBytes ?? own?.receivedBytes
                ?? (row.seen.entry.kind == .file ? row.seen.entry.logicalBytes : row.allocatedBytes)
            let modified = Date(timeIntervalSince1970: Double(row.mtimeNanoseconds) / 1e9)
            let owner = confirmed?.browser ?? browser
            downloads[index].incomplete = IncompleteDownload(
                browser: owner, receivedBytes: received, totalBytes: confirmed?.totalBytes ?? own?.totalBytes,
                isLikelyActive: IncompleteDownloadRules.isLikelyActive(browser: owner, running: runningBrowsers,
                                                                       modifiedAt: modified, now: startedAt),
                isConfirmedByBrowser: confirmed != nil)
        }
    }

    // MARK: Duplicates

    /// Size buckets → first/last 64 KB digest → full SHA-256. Sampling only filters; it never proves equality.
    /// Groups come out largest reclaimable first, then by size and digest, members oldest first, so the order never
    /// depends on how many digests ran at once.
    func findDuplicates() async -> [DuplicateSet] {
        if duplicateCandidateCount > 0 { progress(phase: .hashing, path: nil, force: true) }
        // Small files fit entirely in one sample. Read them once through the same verified full-digest path.
        // For large files parallelize sampling too, with the same IO bound as full hashing.
        var headSets: [(size: Int64, members: [Seen])] = []
        var samples: [Seen] = []
        for size in bySize.keys.sorted() {
            guard let members = bySize[size], members.count > 1 else { continue }
            if Task.isCancelled { return [] }
            if size <= Int64(Self.headDigestBytes * 2) {
                headSets.append((size, members))
            } else {
                samples.append(contentsOf: members)
            }
        }
        let cache = memo, session = request.session
        var sampled = 0
        var heads = [String?](repeating: nil, count: samples.count)
        await BoundedParallel.forEach(samples.map(\.ref), limit: hashConcurrency,
                                      work: { ClutterContent.digest(of: $0, limit: Self.headDigestBytes, cache: cache, session: session) }) { index, digest in
            heads[index] = digest
            sampled += 1
            duplicatePass = .samples(sampled, of: samples.count)
            if digest == nil { recordUnreadable(samples[index]) }
            progress(phase: .hashing, path: samples[index].path)
        }
        var matches = [Int64: [String: [Seen]]]()
        for (index, member) in samples.enumerated() {
            if Task.isCancelled { return [] }
            guard let digest = heads[index] else { continue }
            matches[member.entry.logicalBytes, default: [:]][digest, default: []].append(member)
        }
        for size in matches.keys.sorted() {
            guard let buckets = matches[size] else { continue }
            for key in buckets.keys.sorted() {
                if let members = buckets[key], members.count > 1 { headSets.append((size, members)) }
            }
        }
        let flat = headSets.flatMap(\.members)
        var full = [String?](repeating: nil, count: flat.count)
        await BoundedParallel.forEach(flat.map(\.ref), limit: hashConcurrency,
                                      work: { ClutterContent.digest(of: $0, limit: nil, cache: cache, session: session) }) { index, digest in
            full[index] = digest
            if digest == nil { recordUnreadable(flat[index]) }
            filesHashed += 1
            duplicatePass = .full(filesHashed, of: flat.count)
            progress(phase: .hashing, path: flat[index].path)
        }
        // Stopped part way: some digests never ran, so no group can be trusted to be whole.
        if Task.isCancelled { return [] }
        var sets: [DuplicateSet] = []
        var offset = 0
        for (size, members) in headSets {
            if Task.isCancelled { return [] }
            var byFull: [String: [Seen]] = [:]
            for (index, member) in members.enumerated() {
                if index.isMultiple(of: 256), Task.isCancelled { return [] }
                if let digest = full[offset + index] { byFull[digest, default: []].append(member) }
            }
            offset += members.count
            for (digest, same) in byFull where same.count > 1 {
                let ordered = same.sorted { ($0.entry.birthtimeNanoseconds, $0.path) < ($1.entry.birthtimeNanoseconds, $1.path) }
                sets.append(DuplicateSet(digest: digest, members: ordered, bytes: size))
            }
        }
        return sets.sorted { a, b in
            let ra = a.bytes * Int64(a.members.count - 1), rb = b.bytes * Int64(b.members.count - 1)
            if ra != rb { return ra > rb }
            return a.bytes != b.bytes ? a.bytes > b.bytes : a.digest < b.digest
        }
    }

    /// A duplicate candidate whose digest failed (unreadable, or changed while read) leaves its group: it is counted
    /// among the scan's issues instead of vanishing. A digest cut short by cancelling is not an issue.
    private func recordUnreadable(_ member: Seen) {
        guard !Task.isCancelled else { return }
        issues.record(.other, path: member.path)
    }

    // MARK: Similar images

    /// Fingerprints the image candidates (not the extra copies of an exact duplicate) on a pool of
    /// `SimilarImageRules.defaultDecodeConcurrency`, at most `similarImageLimit` of them, streamed from the file
    /// (never read whole into memory), and groups them. Pictures that cannot be read are counted.
    func findSimilarImages(excluding copies: Set<String>) async -> (groups: [SimilarImageGrouping.Group], notCompared: Int) {
        let candidates = images.filter { !copies.contains($0.path) }.sorted { $0.path < $1.path }
        let compared = Array(candidates.prefix(max(0, request.similarImageLimit)))
        imagesToCompare = compared.count
        var members: [SimilarImageGrouping.Member?] = Array(repeating: nil, count: compared.count)
        let minimumShortSide = request.similarMinimumShortSide
        let session = request.session
        await BoundedParallel.forEach(compared.map(\.ref), limit: min(hashConcurrency, SimilarImageRules.defaultDecodeConcurrency), work: { ref -> ImageFingerprint.Reading in
            guard session?.proceed() != false else { return .unreadable }
            return ClutterContent.fingerprint(of: ref, maxBytes: SimilarImageRules.maximumBytes, minimumShortSide: minimumShortSide)
        }) { index, reading in
            imagesCompared += 1
            progress(phase: .comparingImages, path: compared[index].path)
            let fingerprint: ImageFingerprint
            switch reading {
            case .fingerprint(let made): fingerprint = made
            case .tooSmall: return
            case .unreadable:
                if !Task.isCancelled { imagesUnreadable += 1 }
                return
            }
            let entry = compared[index].entry
            members[index] = SimilarImageGrouping.Member(path: compared[index].path, fingerprint: fingerprint,
                                                         logicalBytes: entry.logicalBytes, allocatedBytes: entry.allocatedBytes,
                                                         birthtimeNanoseconds: entry.birthtimeNanoseconds)
        }
        if Task.isCancelled { return ([], candidates.count - compared.count) }
        return (SimilarImageGrouping.groups(members.compactMap { $0 }, maxDistance: request.similarMaxDistance),
                candidates.count - compared.count)
    }

    // MARK: Result

    func finish(cancelled: Bool, duplicates: [DuplicateSet], similar: (groups: [SimilarImageGrouping.Group], notCompared: Int)) {
        var builder = ResultBuilder(walker: self)
        for s in large { _ = builder.admit(s, kind: .large) }
        for s in old { _ = builder.admit(s, kind: .old) }
        for d in downloads {
            let born = d.seen.entry.birthtimeNanoseconds
            guard builder.admit(d.seen, kind: .download, allocatedBytes: d.allocatedBytes, mtimeNanoseconds: d.mtimeNanoseconds,
                                addedAt: born == 0 ? nil : Date(timeIntervalSince1970: Double(born) / 1e9)),
                  let incomplete = d.incomplete else { continue }
            builder.files[d.seen.path]?.kinds.insert(.incompleteDownload)
            builder.files[d.seen.path]?.download = incomplete
        }
        let duplicateGroups = builder.duplicateGroups(duplicates)
        let similarGroups = builder.similarGroups(similar.groups, seen: Dictionary(images.map { ($0.path, $0) },
                                                                                   uniquingKeysWith: { first, _ in first }))
        refused = builder.refused
        let all = builder.order.compactMap { builder.files[$0] }.filter { !$0.kinds.isEmpty }
            .sorted { $0.candidate.allocatedBytes != $1.candidate.allocatedBytes
                ? $0.candidate.allocatedBytes > $1.candidate.allocatedBytes : $0.id < $1.id }
        progress(phase: .done, path: nil, force: true)
        continuation.yield(.finished(ClutterResult(files: all, duplicateGroups: duplicateGroups, issues: issues,
                                                   refused: refused, startedAt: startedAt, finishedAt: Date(),
                                                   cancelled: cancelled, similarGroups: similarGroups,
                                                   similarImagesNotCompared: similar.notCompared,
                                                   similarImagesUnreadable: imagesUnreadable)))
    }
}

extension ClutterWalker {
    /// Admits each hit through the safety policy once (a file in several lists is one row with several kinds) and
    /// builds the groups from the admitted members only.
    struct ResultBuilder {
        let walker: ClutterWalker
        var files: [LocationKey: ClutterFile] = [:]
        var order: [LocationKey] = []
        var refused: [RefusedItem]

        static let refusedLimit = 200

        init(walker: ClutterWalker) {
            self.walker = walker
            refused = walker.refused
        }

        mutating func admit(_ seen: Seen, kind: ClutterKind, allocatedBytes: Int64? = nil, mtimeNanoseconds: Int64? = nil,
                            addedAt: Date? = nil) -> Bool {
            if var existing = files[seen.path] {
                existing.kinds.insert(kind)
                if let addedAt, existing.addedAt == nil { existing.addedAt = addedAt }
                files[seen.path] = existing
                return true
            }
            switch walker.policy.admit(URL(filePath: seen.path), root: seen.root, origin: .clutter(kind: kind.rawValue),
                                       disposal: .moveToTrash, ignore: walker.request.ignore) {
            case .failure(let r):
                if refused.count < Self.refusedLimit { refused.append(RefusedItem(candidateID: seen.path, path: seen.path, refusal: r)) }
                return false
            case .success(var c):
                guard c.fingerprint.inode == seen.entry.inode,
                      c.fingerprint.mtimeNanoseconds == seen.entry.mtimeNanoseconds,
                      c.fingerprint.fileType == seen.entry.fingerprint(fsid: c.fingerprint.fsid).fileType else { return false }
                let mtime = Date(timeIntervalSince1970: Double(mtimeNanoseconds ?? seen.entry.mtimeNanoseconds) / 1e9)
                c.allocatedBytes = allocatedBytes ?? seen.entry.allocatedBytes
                c.newestModification = mtime
                files[seen.path] = ClutterFile(candidate: c, kinds: [kind], modifiedAt: mtime,
                                               accessedAt: Date(timeIntervalSince1970: Double(seen.entry.atimeNanoseconds) / 1e9),
                                               addedAt: addedAt)
                order.append(seen.path)
                return true
            }
        }

        /// Admitted members of `kind`, or nil (and the kind taken back) when fewer than two were admitted.
        private mutating func admitGroup(_ members: [Seen], kind: ClutterKind) -> [LocationKey]? {
            let keys = members.filter { admit($0, kind: kind) }.map(\.path)
            guard keys.count > 1 else {
                for k in keys { files[k]?.kinds.remove(kind) }
                return nil
            }
            return keys
        }

        mutating func duplicateGroups(_ sets: [DuplicateSet]) -> [DuplicateGroup] {
            var groups: [DuplicateGroup] = []
            for set in sets {
                guard let keys = admitGroup(set.members, kind: .duplicate) else { continue }
                let id = groups.count
                let allocated = Dictionary(uniqueKeysWithValues: keys.map { ($0, files[$0]?.candidate.allocatedBytes ?? 0) })
                groups.append(DuplicateGroup(id: id, bytesEach: set.bytes, files: keys, digest: set.digest, allocatedBytesByFile: allocated))
                for k in keys { files[k]?.duplicateGroup = id }
            }
            return groups
        }

        mutating func similarGroups(_ found: [SimilarImageGrouping.Group], seen: [String: Seen]) -> [SimilarImageGroup] {
            var groups: [SimilarImageGroup] = []
            for group in found {
                guard let keys = admitGroup(group.members.compactMap { seen[$0.path] }, kind: .similarImage) else { continue }
                let admitted = group.members.filter { keys.contains($0.path) }
                let id = groups.count
                groups.append(SimilarImageGroup(
                    id: id, files: keys, maxDistance: SimilarImageGrouping.largestDistance(admitted),
                    dimensionsByFile: Dictionary(uniqueKeysWithValues: admitted.map { ($0.path, $0.fingerprint.dimensions) }),
                    allocatedBytesByFile: Dictionary(uniqueKeysWithValues: keys.map { ($0, files[$0]?.candidate.allocatedBytes ?? 0) })))
                for k in keys { files[k]?.similarGroup = id }
            }
            return groups
        }
    }
}
