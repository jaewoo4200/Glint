// GlintFakes · FakeClutterScanner: large, old, duplicate and similar-image files in the fake tree, and the
// Downloads review with browsers' unfinished downloads.
//
// Public API:
//   FakeClutterScanner(world:timing:)   ClutterScanning. Emits `progress(.walking)` per directory level of the home
//                                       folder, `progress(.hashing)` per duplicate candidate, `progress(.comparingImages)`
//                                       per image candidate, `progress(.done)`, then
//                                       `finished(ClutterResult)`. Buffering `.bufferingNewest(8)`, like the live one.
//
// A `.clutter(.downloads)` root is listed, not walked: its top-level items become `.download` rows, a folder or
// package sized as one item and dated by its `created` (ClutterFile.addedAt).
//
// Mirrors the live walk: ignored paths skipped; dataless folders, excluded suffixes (.app, .photoslibrary ...),
// protected subtrees, other volumes and (without Full Disk Access) consent-gated folders never entered; every hit
// admitted through FakeSafetyPolicy (iCloud-synced Desktop and Documents land in `refused`). Files have no content
// here, so two files are duplicates when their size and extension agree; the digest is derived from both.
// Similar images: candidates by the live rule (SimilarImageRules), fingerprints from `SampleData.imageFingerprints`
// (none: undecodable), grouped by the live SimilarImageGrouping. Unfinished downloads: the live suffix and activity
// rules (IncompleteDownloadRules) over the world's running apps and clock, byte counts from
// `SampleData.downloadRecords` (none: the item's own size, total unknown).
import Foundation
import GlintCore

public struct FakeClutterScanner: ClutterScanning {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    public func scan(_ request: ClutterRequest) -> AsyncStream<ClutterEvent> {
        let scanner = self
        return FakeStream.make(world: world, timing: timing, buffering: .bufferingNewest(8)) { out in
            let startedAt = scanner.world.now
            var walk = scanner.walk(request)
            for (index, path) in walk.directories.enumerated() where index % 8 == 0 {
                try await out.emit(.progress(walk.progress(.walking, path: path)), pause: 0.5)
            }
            for seen in walk.duplicateCandidates {
                try await out.emit(.progress(walk.progress(.hashing, path: seen.path)), pause: 0.2)
            }
            let result = walk.finish(startedAt: startedAt)
            let copies = Set(result.duplicateGroups.flatMap { $0.files.dropFirst() })
            let compared = walk.comparedImages(excluding: copies).compared
            for (index, seen) in compared.enumerated() {
                try await out.emit(.progress(walk.progress(.comparingImages, path: seen.path, compared: index + 1,
                                                           toCompare: compared.count)), pause: 0.1)
            }
            scanner.world.advance(by: .seconds(5))
            try await out.emit(.progress(walk.progress(.done, path: nil, compared: compared.count, toCompare: compared.count)),
                               pause: 0)
            try await out.emit(.finished(ClutterResult(files: result.files, duplicateGroups: result.duplicateGroups,
                                                       issues: result.issues, refused: result.refused,
                                                       startedAt: startedAt, finishedAt: scanner.world.now,
                                                       cancelled: false, similarGroups: result.similarGroups,
                                                       similarImagesNotCompared: result.similarImagesNotCompared,
                                                       similarImagesUnreadable: result.similarImagesUnreadable)))
        }
    }

    /// The result the stream ends with, at once (tests). Does not move the clock.
    func result(for request: ClutterRequest) -> ClutterResult {
        var walk = walk(request)
        return walk.finish(startedAt: world.now)
    }

    struct Seen { let path: String; let item: SampleItem; let root: AllowedRoot }
    struct Download { let seen: Seen; let bytes: ByteCount; let modified: Date; var incomplete: IncompleteDownload? = nil }

    struct Walk {
        let world: FakeWorld
        let request: ClutterRequest
        var directories: [String] = []
        var issues = ScanIssues()
        var refused: [RefusedItem] = []
        var filesSeen = 0
        var large: [Seen] = []
        var old: [Seen] = []
        var downloads: [Download] = []
        var images: [Seen] = []
        var bySize: [String: [Seen]] = [:]

        var duplicateCandidates: [Seen] {
            bySize.keys.sorted().flatMap { key in (bySize[key] ?? []).count > 1 ? bySize[key] ?? [] : [] }
        }

        /// `compared`: the pictures fingerprinted so far. `toCompare`: how many the comparing stage takes on (nil
        /// before that stage: every picture found so far), both as the live engine reports them.
        func progress(_ phase: ClutterProgress.Phase, path: String?, compared: Int = 0, toCompare: Int? = nil) -> ClutterProgress {
            ClutterProgress(phase: phase, filesSeen: filesSeen, largeFound: large.count, oldFound: old.count,
                            duplicateCandidates: duplicateCandidates.count, downloadsFound: downloads.count, currentPath: path,
                            imageCandidates: toCompare ?? images.count, imagesCompared: compared)
        }

        /// The pictures the scan compares: not the extra copies of an exact duplicate, at most `similarImageLimit`,
        /// by path (the live scan's order). The rest are counted as not compared.
        func comparedImages(excluding copies: Set<String>) -> (compared: [Seen], notCompared: Int) {
            let candidates = images.filter { !copies.contains($0.path) }.sorted { $0.path < $1.path }
            let compared = Array(candidates.prefix(max(0, request.similarImageLimit)))
            return (compared, candidates.count - compared.count)
        }

        mutating func finish(startedAt: Date) -> ClutterResult {
            let safety = FakeSafetyPolicy(world: world)
            var files: [String: ClutterFile] = [:]
            var order: [String] = []
            func admitted(_ seen: Seen, kind: ClutterKind, bytes: ByteCount? = nil, modified: Date? = nil,
                          addedAt: Date? = nil) -> Bool {
                if files[seen.path] != nil {
                    files[seen.path]?.kinds.insert(kind)
                    if let addedAt, files[seen.path]?.addedAt == nil { files[seen.path]?.addedAt = addedAt }
                    return true
                }
                switch safety.admit(URL(filePath: seen.path), root: seen.root, origin: .clutter(kind: kind.rawValue),
                                    disposal: .moveToTrash, ignore: request.ignore) {
                case .failure(let refusal):
                    if refused.count < 200, !refused.contains(where: { $0.path == seen.path }) {
                        refused.append(RefusedItem(candidateID: seen.path, path: seen.path, refusal: refusal))
                    }
                    return false
                case .success(var candidate):
                    let mtime = modified ?? seen.item.modified
                    candidate.allocatedBytes = bytes ?? seen.item.bytes
                    candidate.newestModification = mtime
                    files[seen.path] = ClutterFile(candidate: candidate, kinds: [kind], modifiedAt: mtime, addedAt: addedAt)
                    order.append(seen.path)
                    return true
                }
            }
            for s in large { _ = admitted(s, kind: .large) }
            for s in old { _ = admitted(s, kind: .old) }
            for d in downloads {
                guard admitted(d.seen, kind: .download, bytes: d.bytes, modified: d.modified, addedAt: d.seen.item.created),
                      let incomplete = d.incomplete else { continue }
                files[d.seen.path]?.kinds.insert(.incompleteDownload)
                files[d.seen.path]?.download = incomplete
            }
            var groups: [DuplicateGroup] = []
            let buckets = bySize.filter { $0.value.count > 1 }
                .sorted { ($0.value[0].item.bytes * Int64($0.value.count - 1), $1.key)
                    > ($1.value[0].item.bytes * Int64($1.value.count - 1), $0.key) }
            for (key, members) in buckets {
                let sorted = members.sorted { $0.item.created < $1.item.created }
                let keys = sorted.filter { admitted($0, kind: .duplicate) }.map(\.path)
                guard keys.count > 1 else {
                    for k in keys { files[k]?.kinds.remove(.duplicate) }
                    continue
                }
                let id = groups.count
                groups.append(DuplicateGroup(id: id, bytesEach: sorted[0].item.bytes, files: keys,
                                             digest: FakeClutterScanner.digest(key)))
                for k in keys { files[k]?.duplicateGroup = id }
            }
            let copies = Set(groups.flatMap { $0.files.dropFirst() })
            let (found, notCompared) = similarMembers(excluding: copies)
            var similarGroups: [SimilarImageGroup] = []
            for group in SimilarImageGrouping.groups(found, maxDistance: request.similarMaxDistance) {
                let seen = Dictionary(images.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
                let keys = group.members.compactMap { seen[$0.path] }.filter { admitted($0, kind: .similarImage) }.map(\.path)
                guard keys.count > 1 else {
                    for k in keys { files[k]?.kinds.remove(.similarImage) }
                    continue
                }
                let members = group.members.filter { keys.contains($0.path) }
                let id = similarGroups.count
                similarGroups.append(SimilarImageGroup(
                    id: id, files: keys, maxDistance: SimilarImageGrouping.largestDistance(members),
                    dimensionsByFile: Dictionary(uniqueKeysWithValues: members.map { ($0.path, $0.fingerprint.dimensions) }),
                    allocatedBytesByFile: Dictionary(uniqueKeysWithValues: keys.map { ($0, files[$0]?.candidate.allocatedBytes ?? 0) })))
                for k in keys { files[k]?.similarGroup = id }
            }
            let all = order.compactMap { files[$0] }.filter { !$0.kinds.isEmpty }
                .sorted { $0.candidate.allocatedBytes != $1.candidate.allocatedBytes
                    ? $0.candidate.allocatedBytes > $1.candidate.allocatedBytes : $0.id < $1.id }
            return ClutterResult(files: all, duplicateGroups: groups, issues: issues, refused: refused,
                                 startedAt: startedAt, finishedAt: world.now, cancelled: false,
                                 similarGroups: similarGroups, similarImagesNotCompared: notCompared)
        }

        /// The candidates the sample can "decode", at most `similarImageLimit`, by path, as the live scan orders them.
        func similarMembers(excluding copies: Set<String>) -> ([SimilarImageGrouping.Member], Int) {
            let (compared, notCompared) = comparedImages(excluding: copies)
            let members = compared.compactMap { seen -> SimilarImageGrouping.Member? in
                guard let image = world.sample.imageFingerprints[seen.path],
                      min(image.width, image.height) >= request.similarMinimumShortSide else { return nil }
                let born = Int64(seen.item.created.timeIntervalSince1970 * 1e9)
                return SimilarImageGrouping.Member(path: seen.path, fingerprint: image.fingerprint, logicalBytes: seen.item.bytes,
                                                   allocatedBytes: seen.item.bytes, birthtimeNanoseconds: born)
            }
            return (members, notCompared)
        }
    }

    func walk(_ request: ClutterRequest) -> Walk {
        var walk = Walk(world: world, request: request)
        let safety = FakeSafetyPolicy(world: world)
        let gated = world.has(.fullDiskAccessDenied)
        let gates = BoundaryPolicy.defaultConsentGatedPrefixes.map(world.sample.path) + safety.fullDiskAccessPaths
        let oldCutoff = world.now.addingTimeInterval(-Double(request.oldThreshold.components.seconds))
        func visit(_ path: String, root: AllowedRoot, volume: String) {
            walk.directories.append(path)
            for child in world.children(of: path) {
                if request.ignore.isIgnored(path: child.path) { continue }
                if child.isContainer {
                    let lower = child.name.lowercased()
                    if child.cloud == .dataless { continue }
                    if child.name == ".Trash" || child.name == ".Trashes" { continue }   // as the live walk: the Trash category's business
                    if request.excludedComponentSuffixes.contains(where: { lower.hasSuffix($0) }) { continue }
                    if !safety.deny.mayDescend(intoPath: child.path) { continue }
                    if gated, gates.contains(where: { FakePath.isWithin(child.path, $0) }) {
                        walk.issues.record(.needsFullDiskAccess, path: child.path)
                        continue
                    }
                    if world.volume(containing: child.path).mount != volume { continue }
                    visit(child.path, root: root, volume: volume)
                } else if child.kind == .file {
                    walk.filesSeen += 1
                    if child.cloud == .dataless { continue }
                    let seen = Seen(path: child.path, item: child, root: root)
                    if SimilarImageRules.isCandidate(name: child.name, logicalBytes: child.bytes, isDataless: false, request: request) {
                        walk.images.append(seen)
                    }
                    if child.bytes >= request.largeThreshold { walk.large.append(seen) }
                    if child.bytes >= request.oldMinimumBytes && child.modified < oldCutoff { walk.old.append(seen) }
                    if request.findDuplicates && child.bytes >= request.duplicateMinimumBytes {
                        let ext = (child.name as NSString).pathExtension.lowercased()
                        walk.bySize["\(child.bytes).\(ext)", default: []].append(seen)
                    }
                }
            }
        }
        func listDownloads(_ root: AllowedRoot) {
            walk.directories.append(root.canonicalPath)
            for child in world.children(of: root.canonicalPath) {
                if child.name.hasPrefix(".") || child.cloud == .dataless || child.kind == .symlink { continue }
                if request.ignore.isIgnored(path: child.path) { continue }
                let seen = Seen(path: child.path, item: child, root: root)
                if child.isContainer {
                    let size = world.size(of: child.path)
                    let newest = world.children(of: child.path).map(\.modified).max() ?? child.modified
                    walk.downloads.append(Download(seen: seen, bytes: size?.bytes ?? child.bytes, modified: max(newest, child.modified)))
                } else if child.kind == .file {
                    walk.downloads.append(Download(seen: seen, bytes: child.bytes, modified: child.modified))
                }
            }
        }
        func markIncomplete() {
            let running = runningBrowsers()
            for index in walk.downloads.indices {
                let item = walk.downloads[index].seen.item
                guard let browser = IncompleteDownloadRules.browser(forName: item.name, isDirectory: item.isContainer) else { continue }
                let record = world.sample.downloadRecords[item.path]
                let owner = record?.browser ?? browser
                walk.downloads[index].incomplete = IncompleteDownload(
                    browser: owner, receivedBytes: record?.receivedBytes ?? walk.downloads[index].bytes, totalBytes: record?.totalBytes,
                    isLikelyActive: IncompleteDownloadRules.isLikelyActive(browser: owner, running: running,
                                                                           modifiedAt: walk.downloads[index].modified, now: world.now),
                    isConfirmedByBrowser: record?.isFromHistory ?? false)
            }
        }
        for kind in request.roots {
            guard case .success(let root) = safety.makeRoot(kind) else { continue }
            if case .clutter(.downloads) = kind {
                listDownloads(root)
            } else {
                visit(root.canonicalPath, root: root, volume: world.volume(containing: root.canonicalPath).mount)
            }
        }
        markIncomplete()
        return walk
    }

    /// The browsers among the world's running apps, matched as the live service matches them.
    func runningBrowsers() -> Set<DownloadBrowser> {
        let apps = world.runningApps
        return Set(DownloadBrowser.allCases.filter { browser in
            browser != .chromiumFamily && FakeRunningApps.owner(matching: OwnerHint(bundleIDs: browser.bundleIDs), in: apps) != nil
        })
    }

    /// A SHA-256-shaped hex digest derived from the duplicate key (FNV-1a, repeated to 64 hex digits).
    static func digest(_ key: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        var out = ""
        for round in 0..<4 {
            for byte in (key + "#\(round)").utf8 {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01b3
            }
            out += String(format: "%016llx", hash)
        }
        return out
    }
}
