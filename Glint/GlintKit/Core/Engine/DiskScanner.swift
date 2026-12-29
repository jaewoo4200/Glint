// GlintCore engine · DiskScanner: builds the FileTree arena for the disk map with one depth-first
// getattrlistbulk walk over open descriptors. Children are appended after their parent, so a single reverse pass
// sums directory sizes and propagates "contains protected". Symlinks are never followed; mount points are
// skipped (firmlinks crossed for the start-up disk); dataless iCloud folders are never entered.
import Darwin
import Foundation
import Synchronization

public struct DiskScanner: DiskScanning {
    private let policy: SafetyPolicy
    private let environment: EngineEnvironment
    private let now: @Sendable () -> Date

    public static let packageExtensions: Set<String> = [
        "app", "framework", "bundle", "kext", "plugin", "appex", "xpc", "pkg", "mpkg", "xcodeproj", "xcworkspace",
        "playground", "photoslibrary", "musiclibrary", "tvlibrary", "photolibrary", "aplibrary", "imovielibrary",
        "fcpbundle", "logicx", "band", "lrlibrary", "sparsebundle", "pbz",
    ]

    public init(policy: SafetyPolicy, now: @escaping @Sendable () -> Date = { Date() }) {
        self.policy = policy
        environment = policy.environment
        self.now = now
    }

    public func scan(_ request: ScanRequest) -> AsyncStream<DiskScanEvent> {
        AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let task = Task.detached(priority: .userInitiated) {
                let totals = ProgressTotals(continuation: continuation, interval: request.progressInterval)
                let builder = Builder(request: request, policy: policy, environment: environment, now: now,
                                      continuation: continuation, totals: totals)
                await builder.run(width: request.width)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func makeSession(_ tree: FileTree, scanRoot: AllowedRoot, ignore: IgnoreMatcher) -> any MapBrowsing {
        MapSession(tree: tree, root: scanRoot, policy: policy, ignore: ignore)
    }

    // MARK: Progress shared by the parallel subtree walkers

    final class ProgressTotals: Sendable {
        private struct State { var files = 0; var directories = 0; var bytes: Int64 = 0; var unreadable = 0; var last: ContinuousClock.Instant }
        private let state: Mutex<State>
        private let continuation: AsyncStream<DiskScanEvent>.Continuation
        private let interval: Duration
        private let started = ContinuousClock.now

        init(continuation: AsyncStream<DiskScanEvent>.Continuation, interval: Duration) {
            self.continuation = continuation
            self.interval = interval
            state = Mutex(State(last: ContinuousClock.now))
        }

        /// Adds a walker's increments and emits a progress event at most every `interval`.
        func add(files: Int, directories: Int, bytes: Int64, unreadable: Int, force: Bool = false) {
            let snapshot: ScanProgress? = state.withLock { st in
                st.files += files; st.directories += directories; st.bytes += bytes; st.unreadable += unreadable
                let now = ContinuousClock.now
                guard force || now - st.last >= interval else { return nil }
                st.last = now
                return ScanProgress(files: st.files, directories: st.directories, allocatedBytes: st.bytes,
                                    unreadable: st.unreadable, elapsed: now - started)
            }
            if let snapshot { continuation.yield(.progress(snapshot)) }
        }
    }

    /// A directory handed to a parallel walker: where it hangs in the main arena and what it needs to walk.
    private struct SplitJob: Sendable {
        let nodeID: FileTree.NodeID
        let path: String
        let components: [String]
        let fsid: UInt64
        let crossFirmlinks: Bool
        let scope: SafetyPolicy.DenyScope
    }

    /// A finished subtree from a parallel walker; node 0 is the job directory itself.
    private struct SubtreeResult: Sendable {
        let job: SplitJob
        let nodes: ContiguousArray<FileTree.Node>
        let names: ContiguousArray<UInt8>
        let fileIDs: ContiguousArray<UInt64>
        let synthetic: [FileTree.NodeID: FileTree.Synthetic]
        let issues: ScanIssues
        let hardLinkDuplicates: Int
    }

    // MARK: Builder

    private final class Builder: @unchecked Sendable {
        let request: ScanRequest
        let policy: SafetyPolicy
        let environment: EngineEnvironment
        let now: @Sendable () -> Date
        let continuation: AsyncStream<DiskScanEvent>.Continuation
        let totals: ProgressTotals
        /// Directories at depth < splitDepth are not walked here but handed to parallel walkers.
        var splitDepth = 0
        var pendingJobs: [SplitJob] = []
        // Increments not yet pushed to `totals`.
        var pendingFiles = 0, pendingDirectories = 0, pendingUnreadable = 0
        var pendingBytes: Int64 = 0

        var nodes = ContiguousArray<FileTree.Node>()
        var names = ContiguousArray<UInt8>()
        var fileIDs = ContiguousArray<UInt64>()
        var synthetic: [FileTree.NodeID: FileTree.Synthetic] = [:]
        var cloudSyncedRoots = Set<FileTree.NodeID>()
        var issues = ScanIssues()
        var hardLinkDuplicates = 0
        var seenLinks = Set<HardLinkKey>()
        var files = 0, directories = 0
        var bytes: Int64 = 0
        var unreadable = 0
        let started: ContinuousClock.Instant
        var lastProgress: ContinuousClock.Instant
        var consentGated: [[String]]
        var rootComponents: [String] = []

        struct HardLinkKey: Hashable { let fsid: UInt64; let inode: UInt64 }

        init(request: ScanRequest, policy: SafetyPolicy, environment: EngineEnvironment, now: @escaping @Sendable () -> Date,
             continuation: AsyncStream<DiskScanEvent>.Continuation, totals: ProgressTotals) {
            self.request = request
            self.policy = policy
            self.environment = environment
            self.now = now
            self.continuation = continuation
            self.totals = totals
            started = ContinuousClock.now
            lastProgress = started
            consentGated = request.boundary.consentGatedPrefixes.map { EngineEnvironment.components(environment.expand($0)) }
        }

        func run(width: Int) async {
            let rootPath: String
            switch request.root {
            case .startupDisk: rootPath = "/"
            case .volume(let url), .folder(let url): rootPath = url.path(percentEncoded: false)
            }
            let rootDir: DirHandle
            let canonical: String
            switch Posix.openComponents(rootPath) {
            case .opened(let h, let c): rootDir = h; canonical = c
            case .redirected:
                continuation.yield(.failed(.rootUnreadable(posixCode: ELOOP)))
                return
            case .failed(let e, _):
                continuation.yield(.failed(.rootUnreadable(posixCode: e.code)))
                return
            }
            guard case .success(let sfs) = rootDir.statfs(), case .success(let rst) = rootDir.stat() else {
                continuation.yield(.failed(.rootUnreadable(posixCode: errno)))
                return
            }
            rootComponents = EngineEnvironment.components(canonical)
            let rootID = append(name: canonical == "/" ? "/" : String(canonical.split(separator: "/").last ?? ""),
                                parent: FileTree.none, kind: .directory, fileID: rst.st_ino)
            let crossFirmlinks: Bool = if case .startupDisk = request.root { true } else { false }
            hasIgnoreRules = !request.ignore.rules.isEmpty
            let scope = policy.denyScope(forDirectory: canonical, diskMap: true)
            // Levels 0 and 1 are walked here; every directory at depth 2 becomes a job for the parallel walkers.
            splitDepth = width > 1 ? 2 : 0
            walk(rootDir, nodeID: rootID, fsid: Posix.fsid(sfs), components: rootComponents, depth: 0,
                 crossFirmlinks: crossFirmlinks, scope: scope)
            flushProgress()
            if !pendingJobs.isEmpty && !Task.isCancelled {
                await runJobs(width: max(1, width))
            }
            if Task.isCancelled {
                continuation.yield(.failed(.cancelled))
                return
            }
            finish(rootID: rootID, rootPath: canonical)
        }

        /// Walks the pending jobs `width` at a time and merges each finished subtree into the arena.
        func runJobs(width: Int) async {
            let jobs = pendingJobs
            pendingJobs = []
            let request = self.request, policy = self.policy, environment = self.environment, now = self.now
            let continuation = self.continuation, totals = self.totals, hasIgnore = self.hasIgnoreRules
            await withTaskGroup(of: SubtreeResult?.self) { group in
                var next = 0
                func enqueue() {
                    guard next < jobs.count else { return }
                    let job = jobs[next]
                    next += 1
                    group.addTask(priority: .userInitiated) {
                        if Task.isCancelled { return nil }
                        let sub = Builder(request: request, policy: policy, environment: environment, now: now,
                                          continuation: continuation, totals: totals)
                        sub.hasIgnoreRules = hasIgnore
                        sub.rootComponents = job.components
                        guard case .opened(let dir, _) = Posix.openComponents(job.path) else { return nil }
                        let subRoot = sub.append(name: job.components.last ?? "", parent: FileTree.none, kind: .directory, fileID: 0)
                        sub.walk(dir, nodeID: subRoot, fsid: job.fsid, components: job.components, depth: 2,
                                 crossFirmlinks: job.crossFirmlinks, scope: job.scope)
                        sub.flushProgress()
                        return SubtreeResult(job: job, nodes: sub.nodes, names: sub.names, fileIDs: sub.fileIDs,
                                             synthetic: sub.synthetic, issues: sub.issues,
                                             hardLinkDuplicates: sub.hardLinkDuplicates)
                    }
                }
                for _ in 0..<min(width, jobs.count) { enqueue() }
                for await result in group {
                    if let result { merge(result) }
                    enqueue()
                }
            }
        }

        /// Hangs a finished subtree under its job node: node 0 of the subtree IS the job node.
        func merge(_ r: SubtreeResult) {
            guard r.nodes.count > 1 else { issues.merge(r.issues); return }
            let offset = FileTree.NodeID(nodes.count) - 1          // sub id i (>= 1) -> offset + i
            let nameBase = UInt32(names.count)
            let hook = r.job.nodeID
            func map(_ id: FileTree.NodeID) -> FileTree.NodeID {
                if id == FileTree.none { return FileTree.none }
                return id == 0 ? hook : id + offset
            }
            names.append(contentsOf: r.names)
            for i in 1..<r.nodes.count {
                var n = r.nodes[i]
                n.parent = map(n.parent)
                n.firstChild = map(n.firstChild)
                n.nextSibling = map(n.nextSibling)
                n.nameOffset += nameBase
                nodes.append(n)
                fileIDs.append(r.fileIDs[i])
            }
            nodes[Int(hook)].firstChild = map(r.nodes[0].firstChild)
            nodes[Int(hook)].kind.formUnion(r.nodes[0].kind)
            for (id, kind) in r.synthetic { synthetic[map(id)] = kind }
            issues.merge(r.issues)
            hardLinkDuplicates += r.hardLinkDuplicates
        }

        func flushProgress(force: Bool = false) {
            totals.add(files: pendingFiles, directories: pendingDirectories, bytes: pendingBytes,
                       unreadable: pendingUnreadable, force: force)
            pendingFiles = 0; pendingDirectories = 0; pendingBytes = 0; pendingUnreadable = 0
        }

        func append(name: String, parent: FileTree.NodeID, kind: NodeKind, fileID: UInt64, bytes: Int64 = 0,
                    extra: NodeExtra = [], itemCount: UInt32 = 0) -> FileTree.NodeID {
            let id = FileTree.NodeID(nodes.count)
            let utf8 = Array(name.utf8)
            let offset = UInt32(names.count)
            names.append(contentsOf: utf8)
            nodes.append(FileTree.Node(allocatedBytes: bytes, parent: parent, firstChild: FileTree.none,
                                       nextSibling: FileTree.none, nameOffset: offset,
                                       nameLength: UInt16(clamping: utf8.count), kind: kind, extra: extra,
                                       itemCount: itemCount))
            fileIDs.append(fileID)
            if parent != FileTree.none {
                // Prepend to the parent's child list (order is irrelevant: the session sorts by size).
                nodes[Int(id)].nextSibling = nodes[Int(parent)].firstChild
                nodes[Int(parent)].firstChild = id
            }
            return id
        }

        func isPackage(_ name: String) -> Bool {
            guard request.collapsePackages, let dot = name.lastIndex(of: "."), dot != name.startIndex else { return false }
            return DiskScanner.packageExtensions.contains(name[name.index(after: dot)...].lowercased())
        }

        func isConsentGated(_ components: [String]) -> Bool {
            guard request.fullDiskAccess != .granted else { return false }
            return consentGated.contains { gate in components.count >= gate.count && Array(components.prefix(gate.count)) == gate }
        }

        var hasIgnoreRules = false

        func progress(force: Bool = false) {
            let nowInstant = ContinuousClock.now
            if force || nowInstant - lastProgress >= request.progressInterval {
                lastProgress = nowInstant
                flushProgress(force: force)
            }
        }

        /// Lists `dir` into children of `nodeID`. `components` is the directory's absolute path split.
        func walk(_ dir: borrowing DirHandle, nodeID: FileTree.NodeID, fsid: UInt64, components: [String], depth: Int,
                  crossFirmlinks: Bool, scope: SafetyPolicy.DenyScope) {
            if Task.isCancelled { return }
            if depth > 200 { return }
            let entries: [DirectoryEntry]
            switch DirectoryLister.list(dir) {
            case .success(let e): entries = e
            case .failure(let e):
                issues.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: nil), path: "/" + components.joined(separator: "/"))
                unreadable += 1
                pendingUnreadable += 1
                nodes[Int(nodeID)].kind.insert(.unreadable)
                return
            }
            directories += 1
            pendingDirectories += 1
            var fileEntries = LargestFiles(limit: request.topFilesPerDirectory)
            var limit = request.maxEntriesPerDirectory ?? Int.max
            let parentPath = "/" + components.joined(separator: "/")
            for (index, entry) in entries.enumerated() {
                if index.isMultiple(of: 256), Task.isCancelled { return }
                if limit <= 0 { break }
                limit -= 1
                if entry.error != 0 {
                    unreadable += 1
                    pendingUnreadable += 1
                    issues.record(ScanIssueKind(errno: entry.error, ownerIsCurrentUser: entry.ownerUID == getuid()),
                                  path: "/" + (components + [entry.name]).joined(separator: "/"))
                    continue
                }
                let childComponents = components + [entry.name]
                var kind: NodeKind = []
                var extra: NodeExtra = []
                let deny = policy.denyMatch(child: entry.name, in: scope, parentPath: parentPath, diskMap: true)
                if deny.match != nil { kind.insert(.protected) }
                if hasIgnoreRules, request.ignore.isIgnored(path: parentPath + "/" + entry.name) { kind.insert(.protected) }
                switch entry.kind {
                case .directory:
                    kind.insert(.directory)
                    if entry.isMountPoint {
                        kind.insert(.mountPoint)
                        _ = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, extra: extra)
                        continue
                    }
                    if entry.isDataless {
                        kind.insert(.dataless)
                        _ = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, extra: extra)
                        issues.record(.notDownloaded, path: "/" + childComponents.joined(separator: "/"))
                        continue
                    }
                    if isPackage(entry.name) {
                        kind.insert(.package)
                        if case .success(let child) = dir.openChild(entry.name, beneath: true) {
                            let size = TreeSizer.size(contentsOf: child, limits: WalkLimits(crossFirmlinks: false)) { Task.isCancelled }
                            let s = (try? size.get()) ?? TreeSize()
                            files += s.fileCount
                            bytes += s.allocatedBytes
                            pendingFiles += s.fileCount
                            pendingBytes += s.allocatedBytes
                            issues.merge(s.issues)
                            _ = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode,
                                       bytes: s.allocatedBytes, extra: extra, itemCount: UInt32(clamping: s.fileCount))
                        } else {
                            kind.insert(.unreadable)
                            unreadable += 1
                            _ = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, extra: extra)
                        }
                        continue
                    }
                    if depth < 4, isConsentGated(childComponents) {
                        extra.insert(.needsFullDiskAccess)
                        _ = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, extra: extra)
                        issues.record(.needsFullDiskAccess, path: "/" + childComponents.joined(separator: "/"))
                        continue
                    }
                    switch dir.openChild(entry.name, beneath: true) {
                    case .failure(let e):
                        kind.insert(.unreadable)
                        unreadable += 1
                        issues.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: entry.ownerUID == getuid()),
                                      path: "/" + childComponents.joined(separator: "/"))
                        _ = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, extra: extra)
                    case .success(let child):
                        // fstatfs only where the volume can change: firmlinks (mount points were skipped above).
                        var childFsid = fsid
                        if entry.isFirmlink {
                            guard case .success(let csfs) = child.statfs() else { continue }
                            childFsid = Posix.fsid(csfs)
                        }
                        if childFsid != fsid {
                            if crossFirmlinks {
                                extra.insert(.firmlink)
                                let childID = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, extra: extra)
                                walk(child, nodeID: childID, fsid: childFsid, components: childComponents, depth: depth + 1,
                                     crossFirmlinks: crossFirmlinks, scope: deny.childScope)
                            } else {
                                kind.insert(.mountPoint)
                                _ = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, extra: extra)
                            }
                            continue
                        }
                        let childID = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, extra: extra)
                        // Direct children of the home folder (whatever the scan root) may be iCloud-synced
                        // (Desktop & Documents): marked so the map shows them as view-only.
                        if components == homeComponents,
                           let ubiquitous = try? URL(filePath: "/" + childComponents.joined(separator: "/"))
                               .resourceValues(forKeys: [.isUbiquitousItemKey]).isUbiquitousItem, ubiquitous {
                            cloudSyncedRoots.insert(childID)
                        }
                        if depth + 1 >= splitDepth && splitDepth > 0 && depth + 1 == splitDepth {
                            // Walked later by a parallel worker (opened again by path: a read-only scan).
                            pendingJobs.append(SplitJob(nodeID: childID, path: "/" + childComponents.joined(separator: "/"),
                                                        components: childComponents, fsid: fsid,
                                                        crossFirmlinks: crossFirmlinks, scope: deny.childScope))
                            continue
                        }
                        walk(child, nodeID: childID, fsid: fsid, components: childComponents, depth: depth + 1,
                             crossFirmlinks: crossFirmlinks, scope: deny.childScope)
                    }
                case .file, .symlink, .other:
                    if entry.kind == .symlink { kind.insert(.symlink) }
                    if entry.isDataless { kind.insert(.dataless) }
                    var size = entry.allocatedBytes
                    if entry.linkCount > 1 {
                        extra.insert(.hardLinked)
                        if !seenLinks.insert(HardLinkKey(fsid: fsid, inode: entry.inode)).inserted {
                            hardLinkDuplicates += 1
                            size = 0
                        }
                    }
                    var e = entry
                    e.allocatedBytes = size
                    files += 1
                    bytes += size
                    pendingFiles += 1
                    pendingBytes += size
                    if kind.contains(.protected) || kind.contains(.dataless) || extra.contains(.hardLinked) {
                        _ = append(name: entry.name, parent: nodeID, kind: kind, fileID: entry.inode, bytes: size, extra: extra, itemCount: 1)
                    } else {
                        fileEntries.insert(e)
                    }
                }
            }
            // Top files stay as nodes; the rest fold into one aggregate node.
            for f in fileEntries.ranked {
                var kind: NodeKind = []
                if f.kind == .symlink { kind.insert(.symlink) }
                _ = append(name: f.name, parent: nodeID, kind: kind, fileID: f.inode, bytes: f.allocatedBytes, itemCount: 1)
            }
            if fileEntries.otherCount > 0 {
                let sum = fileEntries.otherBytes
                let id = append(name: "", parent: nodeID, kind: .aggregate, fileID: 0, bytes: sum,
                                extra: .synthetic, itemCount: UInt32(clamping: fileEntries.otherCount))
                synthetic[id] = .otherFiles
            }
            progress()
        }

        lazy var homeComponents: [String] = EngineEnvironment.components(environment.homePath)

        /// Reverse pass: sizes and item counts up the tree, containsProtected up the tree.
        func finish(rootID: FileTree.NodeID, rootPath: String) {
            for i in stride(from: nodes.count - 1, through: 1, by: -1) {
                let p = Int(nodes[i].parent)
                guard p >= 0, nodes[i].parent != FileTree.none else { continue }
                nodes[p].allocatedBytes += nodes[i].allocatedBytes
                nodes[p].itemCount &+= nodes[i].itemCount
                if nodes[i].kind.contains(.protected) || nodes[i].extra.contains(.containsProtected) {
                    nodes[p].extra.insert(.containsProtected)
                }
            }
            flushProgress(force: true)
            let tree = FileTree(root: rootID, rootPath: rootPath, nodes: nodes, names: names, fileIDs: fileIDs,
                                cloudSyncedRoots: cloudSyncedRoots, synthetic: synthetic, issues: issues,
                                hardLinkDuplicates: hardLinkDuplicates, scannedAt: now())
            continuation.yield(.finished(tree))
        }
    }
}
