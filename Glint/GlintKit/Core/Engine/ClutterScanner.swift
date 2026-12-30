// GlintCore engine · ClutterScanner: one walk of the home folder (lister over open fds, never following symlinks,
// never entering packages, mount points, dataless folders or consent-gated areas) that collects large files, old
// files, duplicate groups (size buckets → 64 KB head/tail digest → full SHA-256, the full digests on a bounded pool)
// and similar-image groups (ImageFingerprint, at most `SimilarImageRules.defaultDecodeConcurrency` decodes at once). A
// `.clutter(.downloads)` root is not walked: its top-level items are listed as `.download` rows, folders and packages
// sized as one item each, browsers' unfinished downloads marked `.incompleteDownload` (IncompleteDownloads.swift).
// The stages after the walk live in ClutterWalker+Stages.swift.
import Darwin
import Foundation

public struct ClutterScanner: ClutterScanning {
    private let memo: DigestMemo
    private let policy: SafetyPolicy
    private let now: @Sendable () -> Date
    private let fullDiskAccess: @Sendable () async -> FullDiskAccessStatus
    private let runningApps: any RunningAppsProviding
    private let hashConcurrency: Int

    /// Half the cores, at least one and at most four.
    public static func hashConcurrency(forCores cores: Int) -> Int { min(4, max(1, cores / 2)) }
    public static var defaultHashConcurrency: Int { hashConcurrency(forCores: ProcessInfo.processInfo.activeProcessorCount) }

    public init(policy: SafetyPolicy, fullDiskAccess: @escaping @Sendable () async -> FullDiskAccessStatus = { .unknown },
                now: @escaping @Sendable () -> Date = { Date() }, runningApps: any RunningAppsProviding = NoRunningApps(),
                hashConcurrency: Int = ClutterScanner.defaultHashConcurrency, cacheURL: URL? = nil) {
        self.memo = DigestMemo(url: cacheURL)
        self.policy = policy
        self.fullDiskAccess = fullDiskAccess
        self.now = now
        self.runningApps = runningApps
        self.hashConcurrency = max(1, hashConcurrency)
    }

    public func scan(_ request: ClutterRequest) -> AsyncStream<ClutterEvent> {
        AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let task = Task.detached(priority: .utility) {
                defer { request.session?.finish() }
                let fda = await fullDiskAccess()
                let listsDownloads = request.roots.contains { if case .clutter(.downloads) = $0 { true } else { false } }
                let running = listsDownloads ? await IncompleteDownloadRules.runningBrowsers(runningApps) : []
                let low = ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState.rawValue >= ProcessInfo.ThermalState.serious.rawValue
                let walker = ClutterWalker(request: request, policy: policy, now: now(), fullDiskAccess: fda,
                                           runningBrowsers: running, hashConcurrency: low ? 1 : hashConcurrency,
                                           continuation: continuation)
                memo.prepare()
                walker.memo = memo
                await walker.run()
                if !Task.isCancelled { memo.flush() }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// One scan's state. Lives inside the scan's task only; the parallel stages hand Sendable refs to child tasks.
final class ClutterWalker {
    struct Seen: Sendable {
        let path: String
        let relative: [String]
        let root: AllowedRoot
        let entry: DirectoryEntry
        var ref: ClutterFileRef {
            ClutterFileRef(path: path, inode: entry.inode, logicalBytes: entry.logicalBytes,
                           mtimeNanoseconds: entry.mtimeNanoseconds, fsid: root.fingerprint.fsid)
        }
    }
    /// A Downloads row: the entry plus the subtree size and newest mtime when it is a folder.
    struct Download: Sendable {
        let seen: Seen
        let allocatedBytes: Int64
        let mtimeNanoseconds: Int64
        var incomplete: IncompleteDownload? = nil
    }
    struct DuplicateSet { let digest: String; let members: [Seen]; let bytes: Int64 }

    var memo: DigestMemo?
    let request: ClutterRequest
    let policy: SafetyPolicy
    let environment: EngineEnvironment
    let startedAt: Date
    let fullDiskAccess: FullDiskAccessStatus
    let runningBrowsers: Set<DownloadBrowser>
    let hashConcurrency: Int
    let continuation: AsyncStream<ClutterEvent>.Continuation
    var issues = ScanIssues()
    var refused: [RefusedItem] = []
    var filesSeen = 0
    var filesHashed = 0
    var duplicatePass: ClutterProgress.DuplicatePass?
    var imagesCompared = 0
    /// The pictures the comparing stage will fingerprint (set when it starts): the stage's total from then on, so its
    /// arc fills and its count matches the panel's. Before it starts, the walk's candidates.
    var imagesToCompare: Int?
    /// Pictures that could not be read (failed, or changed while read) or that ImageIO could not decode.
    var imagesUnreadable = 0
    /// Every progress call, before throttling (tests watch counters and cancel at a chosen point through it).
    var onProgress: ((ClutterProgress) -> Void)?
    var large: [Seen] = []
    var old: [Seen] = []
    var downloads: [Download] = []
    var images: [Seen] = []
    var bySize: [Int64: [Seen]] = [:]
    struct Identity: Hashable { let fsid: UInt64; let inode: UInt64 }
    var visitedFiles: Set<Identity> = []
    var duplicateCandidateCount = 0
    let oldCutoffNs: Int64
    var lastProgress = ContinuousClock.now
    let consentGated: [[String]]

    static let progressInterval: Duration = .milliseconds(100)
    static let headDigestBytes = 64 * 1024

    init(request: ClutterRequest, policy: SafetyPolicy, now: Date, fullDiskAccess: FullDiskAccessStatus,
         runningBrowsers: Set<DownloadBrowser>, hashConcurrency: Int, continuation: AsyncStream<ClutterEvent>.Continuation) {
        self.request = request
        self.policy = policy
        let environment = policy.environment
        self.environment = environment
        startedAt = now
        oldCutoffNs = Int64((now.timeIntervalSince1970 - Double(request.oldThreshold.components.seconds)) * 1e9)
        self.fullDiskAccess = fullDiskAccess
        self.runningBrowsers = runningBrowsers
        self.hashConcurrency = hashConcurrency
        self.continuation = continuation
        consentGated = BoundaryPolicy.defaultConsentGatedPrefixes.map { EngineEnvironment.components(environment.expand($0)) }
    }

    func run() async {
        for kind in request.roots {
            let root: AllowedRoot
            switch policy.makeRoot(kind) {
            case .success(let value): root = value
            case .failure(.vanished): continue
            case .failure(.needsFullDiskAccess): issues.needsFullDiskAccess += 1; continue
            case .failure(.posix(EACCES)): issues.permissionDenied += 1; continue
            case .failure: issues.other += 1; continue
            }
            guard case .opened(let dir, _) = Posix.openComponents(root.canonicalPath),
                  case .success(let sfs) = dir.statfs() else { issues.other += 1; continue }
            if case .clutter(.downloads) = kind {
                listDownloads(dir, root: root)
            } else {
                walk(dir, fsid: Posix.fsid(sfs), root: root, relative: [], depth: 0, dirPath: root.canonicalPath,
                     scope: policy.denyScope(forDirectory: root.canonicalPath, diskMap: false))
            }
        }
        if Task.isCancelled { finish(cancelled: true, duplicates: [], similar: ([], 0)); return }
        progress(phase: .walking, path: nil, force: true)
        markIncompleteDownloads()
        let duplicates = request.findDuplicates ? await findDuplicates() : []
        let copies = Set(duplicates.flatMap { $0.members.dropFirst().map(\.path) })
        let similar = request.findSimilarImages && !Task.isCancelled ? await findSimilarImages(excluding: copies) : ([], 0)
        finish(cancelled: Task.isCancelled, duplicates: duplicates, similar: similar)
    }

    func progress(phase: ClutterProgress.Phase, path: String?, force: Bool = false) {
        onProgress?(snapshot(phase: phase, path: path))
        let t = ContinuousClock.now
        guard force || t - lastProgress > Self.progressInterval else { return }
        lastProgress = t
        continuation.yield(.progress(snapshot(phase: phase, path: path)))
    }

    private func snapshot(phase: ClutterProgress.Phase, path: String?) -> ClutterProgress {
        ClutterProgress(phase: phase, filesSeen: filesSeen, largeFound: large.count, oldFound: old.count,
                        duplicateCandidates: duplicateCandidateCount,
                        downloadsFound: downloads.count, currentPath: path, filesHashed: filesHashed,
                        imageCandidates: imagesToCompare ?? images.count, imagesCompared: imagesCompared,
                        duplicatePass: phase == .hashing ? duplicatePass : nil)
    }

    func isExcluded(_ name: String) -> Bool {
        let lower = name.lowercased()
        return request.excludedComponentSuffixes.contains { lower.hasSuffix($0) }
    }

    func isConsentGated(_ components: [String]) -> Bool {
        guard fullDiskAccess != .granted else { return false }
        return consentGated.contains { gate in components.count >= gate.count && Array(components.prefix(gate.count)) == gate }
    }

    /// Top-level items of ~/Downloads as the user sees them: files, folders and packages, each one row; symlinks,
    /// dataless and hidden items skipped. A folder's size is its subtree (bounded), its date the newest inside.
    func listDownloads(_ dir: borrowing DirHandle, root: AllowedRoot) {
        let entries: [DirectoryEntry]
        switch DirectoryLister.list(dir) {
        case .success(let e): entries = e
        case .failure(let e):
            issues.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: nil), path: root.canonicalPath)
            return
        }
        let limits = WalkLimits(maxEntries: 200_000, maxDepth: 32)
        for (offset, entry) in entries.enumerated() {
            if Task.isCancelled || (offset.isMultiple(of: 256) && request.session?.proceed() == false) { return }
            let childPath = root.canonicalPath + "/" + entry.name
            if entry.error != 0 {
                issues.record(ScanIssueKind(errno: entry.error, ownerIsCurrentUser: entry.ownerUID == getuid()), path: childPath)
                continue
            }
            if entry.name.hasPrefix(".") || entry.isDataless || request.ignore.isIgnored(path: childPath) { continue }
            let seen = Seen(path: childPath, relative: [entry.name], root: root, entry: entry)
            switch entry.kind {
            case .file:
                downloads.append(Download(seen: seen, allocatedBytes: entry.allocatedBytes, mtimeNanoseconds: entry.mtimeNanoseconds))
            case .directory:
                if entry.isMountPoint { continue }
                switch TreeSizer.size(child: entry.name, of: dir, limits: limits, isCancelled: { Task.isCancelled }) {
                case .failure(let e):
                    issues.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: entry.ownerUID == getuid()), path: childPath)
                case .success(let size):
                    issues.merge(size.issues)
                    downloads.append(Download(seen: seen, allocatedBytes: size.allocatedBytes,
                                              mtimeNanoseconds: max(size.newestMtimeNanoseconds, entry.mtimeNanoseconds)))
                }
            case .symlink, .other:
                continue
            }
            progress(phase: .walking, path: childPath)
        }
    }

    private func walk(_ dir: borrowing DirHandle, fsid: UInt64, root: AllowedRoot, relative: [String],
                      depth: Int, dirPath: String, scope: SafetyPolicy.DenyScope) {
        if Task.isCancelled || depth > 64 || request.session?.proceed() == false { return }
        let entries: [DirectoryEntry]
        switch DirectoryLister.list(dir) {
        case .success(let e): entries = e
        case .failure(let e):
            issues.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: nil), path: dirPath)
            return
        }
        // mtime is a scheduling hint only. A change deep in a tree need not modify
        // its parent, so still enumerate every directory and revalidate each file.
        let ordered: [DirectoryEntry]
        if depth <= 2, entries.count <= 4096, let cutoff = memo?.modifiedAfter {
            let recent: (DirectoryEntry) -> Bool = { $0.kind == .directory && $0.mtimeNanoseconds > cutoff }
            ordered = entries.filter(recent) + entries.filter { !recent($0) }
        } else { ordered = entries }
        for (offset, entry) in ordered.enumerated() {
            if Task.isCancelled || (offset.isMultiple(of: 256) && request.session?.proceed() == false) { return }
            if entry.error != 0 {
                issues.record(ScanIssueKind(errno: entry.error, ownerIsCurrentUser: entry.ownerUID == getuid()), path: dirPath + "/" + entry.name)
                continue
            }
            switch entry.kind {
            case .directory:
                if ["node_modules", ".build", "DerivedData", ".gradle", ".next", "Pods", ".venv"].contains(entry.name) {
                    request.session?.sawBuildFolder()
                    if request.skipBuildFolders { continue }
                }
                if depth == 0, request.focusCommonFolders, root.kind == .clutter(.home),
                   !ClutterRequest.commonFolders.contains(entry.name) { continue }
                let childPath = dirPath + "/" + entry.name
                if request.ignore.isIgnored(path: childPath) { continue }
                let decision = policy.denyMatch(child: entry.name, in: scope, parentPath: dirPath, diskMap: false)
                if let match = decision.match, match.match != .exact { continue }
                let started = ContinuousClock.now
                descend(dir, into: entry, path: childPath, fsid: fsid, root: root, relative: relative + [entry.name],
                        depth: depth, scope: decision.childScope)
                if depth == 0 { request.session?.record(entry.name, time: .now - started) }
            case .file:
                // Do not allocate a relative path, string key or Seen for the common tiny-file case.
                let checkPath = !request.ignore.rules.isEmpty
                if checkPath && request.ignore.isIgnored(path: dirPath + "/" + entry.name) { continue }
                filesSeen += 1
                if filesSeen.isMultiple(of: 2000) { progress(phase: .walking, path: dirPath + "/" + entry.name) }
                guard !entry.isDataless, entry.linkCount <= 1 else { continue }
                let big = entry.allocatedBytes >= request.largeThreshold
                let aged = entry.allocatedBytes >= request.oldMinimumBytes &&
                    max(entry.mtimeNanoseconds, entry.atimeNanoseconds, entry.birthtimeNanoseconds) < oldCutoffNs
                let duplicate = request.findDuplicates && entry.logicalBytes >= request.duplicateMinimumBytes
                let picture = SimilarImageRules.isCandidate(name: entry.name, logicalBytes: entry.logicalBytes,
                                                            isDataless: false, request: request)
                guard big || aged || duplicate || picture,
                      visitedFiles.insert(Identity(fsid: fsid, inode: entry.inode)).inserted else { continue }
                let seen = Seen(path: dirPath + "/" + entry.name, relative: relative + [entry.name], root: root, entry: entry)
                if big { large.append(seen) }
                if aged { old.append(seen) }
                if duplicate {
                    let count = bySize[entry.logicalBytes]?.count ?? 0
                    if count > 0 { duplicateCandidateCount += count == 1 ? 2 : 1 }
                    bySize[entry.logicalBytes, default: []].append(seen)
                }
                if picture { images.append(seen) }
            case .symlink, .other:
                continue
            }
        }
    }

    private func descend(_ dir: borrowing DirHandle, into entry: DirectoryEntry, path: String, fsid: UInt64, root: AllowedRoot,
                         relative: [String], depth: Int, scope: SafetyPolicy.DenyScope) {
        if entry.isDataless || isExcluded(entry.name) { return }
        if entry.name == ".Trash" || entry.name == ".Trashes" { return }   // already thrown away: the Trash category's business
        if fullDiskAccess != .granted && isConsentGated(EngineEnvironment.components(path)) { issues.record(.needsFullDiskAccess, path: path); return }
        switch dir.openChild(entry.name, beneath: true) {
        case .failure(let e):
            issues.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: entry.ownerUID == getuid()), path: path)
        case .success(let child):
            guard case .success(let csfs) = child.statfs(), Posix.fsid(csfs) == fsid else { return }
            walk(child, fsid: fsid, root: root, relative: relative, depth: depth + 1, dirPath: path, scope: scope)
        }
    }
}
