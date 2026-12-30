// GlintCore engine · JunkScanner: applies the junk catalog. Per category: derive each root through the safety
// policy, list its children (or expand the glob by fd walk), admit every child, size it, decide smart selection.
import Darwin
import Foundation

public struct JunkScanner: JunkScanning {
    public let catalog: [JunkCategoryDefinition]
    let policy: SafetyPolicy
    private let runningApps: any RunningAppsProviding
    private let deletionLog: (any DeletionLogging)?
    private let limits: WalkLimits
    private let now: @Sendable () -> Date
    let tools: (any ToolRunning)?
    let electronApps: (any ElectronAppFinding)?
    let privileged: (any PrivilegedRunning)?

    /// - Parameters:
    ///   - tools: lists simulators, runtimes and local snapshots for the tool-backed categories (`RootSpec.tool`);
    ///     without it those categories report their root as absent.
    ///   - electronApps: the installed Electron apps behind `RootSpec.electronCaches`; without it that category
    ///     reports its root as absent.
    ///   - privileged: sizes the children of a helper-backed category (system caches, system logs) that the user
    ///     cannot read, when the helper is enabled (JunkScanner+Helper); without it they keep the user's size.
    public init(catalog: [JunkCategoryDefinition], policy: SafetyPolicy,
                runningApps: any RunningAppsProviding = NoRunningApps(), deletionLog: (any DeletionLogging)? = nil,
                tools: (any ToolRunning)? = nil, electronApps: (any ElectronAppFinding)? = nil,
                privileged: (any PrivilegedRunning)? = nil,
                limits: WalkLimits = WalkLimits(), now: @escaping @Sendable () -> Date = { Date() }) {
        self.catalog = catalog
        self.policy = policy
        self.runningApps = runningApps
        self.deletionLog = deletionLog
        self.tools = tools
        self.electronApps = electronApps
        self.privileged = privileged
        self.limits = limits
        self.now = now
    }

    // MARK: Tool-backed rows

    /// A tool-backed category lists a folder (simulator devices, runtime volumes) but only the children a tool
    /// reports as junk become items, and each item carries the tool command that removes it.
    public static func toolListing(of def: JunkCategoryDefinition) -> ToolListing? {
        for spec in def.roots { if case .tool(let listing) = spec { return listing } }
        return nil
    }

    /// The row a child belongs to: simulator device folders by UDID, runtime disk images by "<image id>.dmg"
    /// (/Library/Developer/CoreSimulator/Images). A child no row claims is never an item.
    public static func toolRow(forChild name: String, listing: ToolListing, rows: [SimulatorDevice]) -> SimulatorDevice? {
        switch listing {
        case .unavailableSimulators, .previewSimulators: rows.first { $0.id.caseInsensitiveCompare(name) == .orderedSame }
        case .unusableRuntimes: rows.first { ($0.id + ".dmg").caseInsensitiveCompare(name) == .orderedSame }
        case .localSnapshots, .brokenLoginItems: nil
        }
    }

    /// The second line of a tool row: a simulator's runtime ("iOS 17.5"); a runtime image carries it in its name.
    public static func toolDetail(listing: ToolListing, row: SimulatorDevice) -> String? {
        switch listing {
        case .unavailableSimulators, .previewSimulators:
            let name = ToolOutputParser.runtimeDisplayName(row.runtime)
            return name.isEmpty ? nil : name
        case .unusableRuntimes, .localSnapshots: return nil
        case .brokenLoginItems: return ClassicLoginItemTarget.pointedPath(of: row)
        }
    }

    /// Only a runtime image may belong to root (simctl removes it itself); simulator devices must be the user's own.
    public static func allowsOtherOwner(_ listing: ToolListing) -> Bool { listing == .unusableRuntimes }

    /// The catalog's command template with the row's id filled in.
    public static func toolCommand(template: DisposalMethod, row: SimulatorDevice) -> DisposalMethod {
        guard case .tool(let command) = template else { return template }
        switch command {
        case .simctlDelete: return .tool(.simctlDelete(udids: [row.id]))
        case .simctlPreviewsDelete: return .tool(.simctlPreviewsDelete(udids: [row.id]))
        case .simctlRuntimeDelete(_, let dryRun): return .tool(.simctlRuntimeDelete(identifier: row.id, dryRun: dryRun))
        case .tmutilDeleteLocalSnapshot: return .tool(.tmutilDeleteLocalSnapshot(date: row.id))
        case .unregisterClassicLoginItem: return ClassicLoginItemTarget.command(for: row).map(DisposalMethod.tool) ?? template
        default: return template
        }
    }


    public func scan(_ request: JunkScanRequest) -> AsyncStream<JunkScanEvent> {
        AsyncStream(bufferingPolicy: .unbounded) { continuation in
            let task = Task.detached(priority: .utility) {
                await self.run(request, continuation: continuation)
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func run(_ request: JunkScanRequest, continuation: AsyncStream<JunkScanEvent>.Continuation) async {
        let startedAt = now()
        var results: [JunkCategoryResult] = []
        let recentlyTrashed = await recentlyTrashedKeys()
        let helper = HelperListingSession(privileged: privileged)
        for def in catalog where request.categories.contains(def.id) {
            if Task.isCancelled { break }
            continuation.yield(.categoryStarted(def.id))
            let result = await scanCategory(def, request: request, recentlyTrashed: recentlyTrashed, helper: helper,
                                            continuation: continuation)
            results.append(result)
            continuation.yield(.categoryFinished(result))
        }
        continuation.yield(.finished(JunkScanResult(categories: results, startedAt: startedAt, finishedAt: now(),
                                                    cancelled: Task.isCancelled)))
        continuation.finish()
    }

    private func recentlyTrashedKeys() async -> TrashProtection? {
        guard let deletionLog else { return nil }
        return TrashProtection(await deletionLog.readHistory(days: 30))
    }

    private func scanCategory(_ def: JunkCategoryDefinition, request: JunkScanRequest,
                              recentlyTrashed: TrashProtection?, helper: HelperListingSession,
                              continuation: AsyncStream<JunkScanEvent>.Continuation) async -> JunkCategoryResult {
        var items: [JunkItem] = []
        var issues = ScanIssues()
        var refused: [RefusedItem] = []
        var refusedCount = 0
        var access: RootAccess = .absent
        var redirectedTo: String?
        var totalBytes: ByteCount = 0
        if request.ignore.isIgnored(category: def.id) {
            return JunkCategoryResult(id: def.id, items: [], totalBytes: 0, smartSelectedBytes: 0, access: .readable,
                                      issues: issues, refused: [], refusedCount: 0)
        }
        let isTrash = def.group == "trash"
        // Tool-backed categories: only the rows the tool reports become items. Without a tool runner there is nothing
        // to show; the tool itself is asked lazily, once the folder turned out to exist and have children (no xcrun on
        // a Mac without developer tools, no CoreSimulatorService start for an empty folder).
        let toolListing = Self.toolListing(of: def)
        if toolListing != nil, tools == nil {
            return JunkCategoryResult(id: def.id, items: [], totalBytes: 0, smartSelectedBytes: 0, access: .absent,
                                      issues: issues, refused: [], refusedCount: 0)
        }
        if Self.isFolderlessTool(def) { return await scanFolderlessTool(def, request: request) }
        var toolRows: [SimulatorDevice]?

        for (spec, kind, electronOwner) in await scanRoots(def) {
            if Task.isCancelled { break }
            let root: AllowedRoot
            switch policy.makeRoot(kind) {
            case .failure(let refusal):
                switch refusal {
                case .needsFullDiskAccess: access = merge(access, .tccDenied)
                case .posix(let code) where code == EACCES: access = merge(access, .posixDenied)
                case .vanished: access = merge(access, .absent)
                default:
                    refusedCount += 1
                    if refused.count < 200 { refused.append(RefusedItem(candidateID: "", path: spec.rootPath ?? "\(kind)", refusal: refusal)) }
                }
                continue
            case .success(let r): root = r
            }
            access = merge(access, .readable)
            if let r = root.redirectedTo { redirectedTo = r }
            let matches = rootMatches(spec, kind: kind, root: root, issues: &issues)
            if let toolListing, let tools, toolRows == nil, !matches.isEmpty {
                do { toolRows = try await tools.list(toolListing) } catch {
                    // simctl could not be asked (licence, CoreSimulatorService, timeout): an issue, not "nothing found".
                    issues.record(.other, path: "xcrun simctl (\(toolListing))")
                    toolRows = []
                }
            }
            // Admission is cheap and sequential; sizing (a subtree walk per item) runs `width` at a time.
            var admitted: [(name: String, candidate: Candidate, row: SimulatorDevice?)] = []
            for relative in matches {
                if Task.isCancelled { break }
                let name = relative.last ?? ""
                if def.hidden.matches(name) { continue }
                var row: SimulatorDevice?
                if let toolListing {
                    guard let r = Self.toolRow(forChild: name, listing: toolListing, rows: toolRows ?? []) else { continue }
                    row = r
                }
                let url = URL(filePath: root.canonicalPath).appending(path: relative.joined(separator: "/"))
                let disposal = row.map { Self.toolCommand(template: def.disposal, row: $0) } ?? def.disposal
                // A runtime image is root-owned and simctl removes it itself; every other check still applies.
                let allowOtherOwner = def.requiresHelper || (toolListing.map { row != nil && Self.allowsOtherOwner($0) } ?? false)
                switch policy.admit(url, root: root, origin: .junk(category: def.id), disposal: disposal,
                                    ignore: request.ignore, allowOtherOwner: allowOtherOwner) {
                case .failure(let refusal):
                    refusedCount += 1
                    if refused.count < 200 {
                        refused.append(RefusedItem(candidateID: url.path(percentEncoded: false),
                                                   path: url.path(percentEncoded: false), refusal: refusal))
                    }
                case .success(var candidate):
                    candidate.ownerHint = electronOwner?.ownerHint ?? Self.ownerHint(forName: name, category: def)
                    candidate.mustRemovePermanently = isTrash
                    if row != nil { candidate.needsAdmin = false }   // the tool removes it, and asks for root itself
                    if let kind = def.helperKind { candidate.needsAdmin = true; candidate.helperKind = kind }
                    if candidate.ownerHint!.bundleIDs.contains(where: { request.ignore.isIgnored(bundleID: $0) }) { continue }
                    admitted.append((name, candidate, row))
                }
            }
            let userSizes = await sizeAll(admitted.map(\.candidate), width: 4, category: def.id, continuation: continuation)
            let sizes = await helperSized(def, root: root, candidates: admitted.map(\.candidate), sizes: userSizes,
                                          session: helper)
            for (index, entry) in admitted.enumerated() {
                if Task.isCancelled { break }
                var candidate = entry.candidate
                let name = entry.name
                let size = sizes[index]
                issues.merge(size.issues)
                candidate.allocatedBytes = size.allocatedBytes
                candidate.newestModification = size.newestModification
                if candidate.allocatedBytes < def.minimumBytes { continue }
                let (selected, reason) = await smartSelection(def, candidate: candidate, name: name,
                                                               request: request, recentlyTrashed: recentlyTrashed)
                let built = JunkItem(candidate: candidate, category: def.id, displayName: entry.row?.name ?? name,
                                     detail: toolListing.flatMap { l in entry.row.flatMap { Self.toolDetail(listing: l, row: $0) } },
                                     allocatedBytes: candidate.allocatedBytes, fileCount: size.fileCount,
                                     modifiedAt: size.newestModification, isSmartSelected: selected,
                                     uncheckedReason: reason, sizeTruncated: size.truncated)
                let item = Self.withItemInfo(built, def: def, backup: Self.backupReading(def, candidate: candidate))
                items.append(item)
                totalBytes += item.allocatedBytes
            }
        }
        items.sort { $0.allocatedBytes > $1.allocatedBytes }
        let smart = items.filter(\.isSmartSelected).reduce(0) { $0 + $1.allocatedBytes }
        return JunkCategoryResult(id: def.id, items: items, totalBytes: totalBytes, smartSelectedBytes: smart,
                                  access: access, issues: issues, refused: refused, refusedCount: refusedCount,
                                  redirectedTo: redirectedTo)
    }

    private func merge(_ a: RootAccess, _ b: RootAccess) -> RootAccess {
        // readable wins over any denial; a denial wins over absent.
        if a == .readable || b == .readable { return .readable }
        if a == .tccDenied || b == .tccDenied { return .tccDenied }
        if a == .posixDenied || b == .posixDenied { return .posixDenied }
        if a == .unreadable || b == .unreadable { return .unreadable }
        return .absent
    }

    /// Every (spec, root kind) pair to scan: catalog roots, one Trash root per registered writable volume, one
    /// Application Support folder per installed Electron app. Tool specs have no folder (their rows come from
    /// ToolRunning).
    private func scanRoots(_ def: JunkCategoryDefinition) async -> [(spec: RootSpec, kind: RootKind, owner: ElectronApp?)] {
        var roots: [(spec: RootSpec, kind: RootKind, owner: ElectronApp?)] = []
        for (index, spec) in def.roots.enumerated() {
            switch spec {
            case .mountedVolumeTrashes:
                for v in policy.writableVolumes { roots.append((spec, .volumeTrash(volumeUUID: v.uuid), nil)) }
            case .tool:
                continue
            case .electronCaches:
                for e in await electronRoots() { roots.append((spec, e.kind, e.app)) }
            default:
                roots.append((spec, .junk(category: def.id, specIndex: index), nil))
            }
        }
        return roots
    }

    /// The relative components beneath an opened root that the spec offers.
    private func rootMatches(_ spec: RootSpec, kind: RootKind, root: AllowedRoot, issues: inout ScanIssues) -> [[String]] {
        switch spec {
        case .children, .mountedVolumeTrashes:
            return listChildren(root: root, issues: &issues).map { [$0] }
        case .item(let path, _):
            let leaf = String(path.split(separator: "/", omittingEmptySubsequences: true).last ?? "")
            return listChildren(root: root, issues: &issues).contains(leaf) ? [[leaf]] : []
        case .glob(let pattern, _):
            return expandGlob(pattern, root: root, issues: &issues)
        case .electronCaches:
            guard case .electronAppSupport(let folder) = kind else { return [] }
            return Self.electronCacheNames(listed: listChildren(root: root, issues: &issues), folder: folder).map { [$0] }
        case .tool:
            return []
        }
    }

    private func listChildren(root: AllowedRoot, issues: inout ScanIssues) -> [String] {
        guard case .opened(let dir, _) = Posix.openComponents(root.canonicalPath) else {
            issues.record(.vanished, path: root.canonicalPath)
            return []
        }
        switch DirectoryLister.list(dir) {
        case .success(let entries): return entries.map(\.name).sorted()
        case .failure(let e):
            issues.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: true), path: root.canonicalPath)
            return []
        }
    }

    /// Expands the glob's components after the root prefix by listing directories beneath the root (fd walk,
    /// O_RESOLVE_BENEATH | O_NOFOLLOW_ANY for every intermediate step).
    private func expandGlob(_ pattern: String, root: AllowedRoot, issues: inout ScanIssues) -> [[String]] {
        let parts = pattern.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        let fixedCount = parts.prefix { !$0.contains("*") }.count
        let rest = Array(parts.dropFirst(fixedCount))
        guard !rest.isEmpty, case .opened(let rootDir, _) = Posix.openComponents(root.canonicalPath) else { return [] }
        var results: [[String]] = []
        func walk(_ dir: borrowing DirHandle, prefix: [String], depth: Int) {
            let component = rest[depth]
            let last = depth == rest.count - 1
            let entries: [DirectoryEntry]
            switch DirectoryLister.list(dir) {
            case .success(let e): entries = e
            case .failure(let e):
                issues.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: true), path: prefix.joined(separator: "/"))
                return
            }
            let pattern = NamePattern.glob(component)
            for entry in entries where pattern(entry.name) {
                let next = prefix + [entry.name]
                if last {
                    results.append(next)
                } else if entry.kind == .directory && !entry.isDataless {
                    if case .success(let child) = dir.openChild(entry.name, beneath: true) {
                        walk(child, prefix: next, depth: depth + 1)
                    }
                }
            }
        }
        walk(rootDir, prefix: [], depth: 0)
        return results
    }

    /// Sizes candidates `width` at a time, in input order, reporting progress as results land.
    private func sizeAll(_ candidates: [Candidate], width: Int, category: String,
                         continuation: AsyncStream<JunkScanEvent>.Continuation) async -> [TreeSize] {
        var sizes = [TreeSize](repeating: TreeSize(), count: candidates.count)
        var done = 0
        var bytes: ByteCount = 0
        await withTaskGroup(of: (Int, TreeSize).self) { group in
            var next = 0
            func enqueue() {
                guard next < candidates.count else { return }
                let i = next
                next += 1
                let candidate = candidates[i]
                group.addTask(priority: .utility) {
                    var issues = ScanIssues()
                    let size = self.sizeCandidate(candidate, issues: &issues)
                    var s = size
                    s.issues = issues
                    return (i, s)
                }
            }
            for _ in 0..<min(width, candidates.count) { enqueue() }
            for await (i, size) in group {
                sizes[i] = size
                done += 1
                bytes += size.allocatedBytes
                if done % 10 == 0 {
                    continuation.yield(.progress(JunkScanProgress(category: category, itemsFound: done,
                                                                  bytesFound: bytes, currentPath: candidates[i].path)))
                }
                enqueue()
            }
        }
        return sizes
    }

    private func sizeCandidate(_ candidate: Candidate, issues: inout ScanIssues) -> TreeSize {
        guard case .opened(let rootDir, _) = Posix.openComponents(candidate.root.canonicalPath) else { return TreeSize() }
        let parentComponents = candidate.relativeComponents.dropLast()
        let leaf = candidate.relativeComponents.last ?? ""
        let result: Result<TreeSize, PosixError>
        if parentComponents.isEmpty {
            result = TreeSizer.size(child: leaf, of: rootDir, limits: limits) { Task.isCancelled }
        } else {
            switch rootDir.openChild(parentComponents.joined(separator: "/"), beneath: true) {
            case .success(let parent): result = TreeSizer.size(child: leaf, of: parent, limits: limits) { Task.isCancelled }
            case .failure(let e): result = .failure(e)
            }
        }
        switch result {
        case .success(var size):
            issues.merge(size.issues)
            size.issues = ScanIssues()
            return size
        case .failure(let e):
            var unread = TreeSize()
            unread.record(ScanIssueKind(errno: e.code, ownerIsCurrentUser: true), path: candidate.path)
            issues.merge(unread.issues)
            unread.issues = ScanIssues()
            return unread
        }
    }

    private func smartSelection(_ def: JunkCategoryDefinition, candidate: Candidate, name: String,
                                request: JunkScanRequest, recentlyTrashed: TrashProtection?) async -> (Bool, UncheckedReason?) {
        if recentlyTrashed?.wasRestored(candidate.fingerprint) == true { return (false, .restoredRecently) }
        if candidate.root.redirectedTo != nil { return (false, .redirectedRoot) }
        if def.unchecked.matches(name) { return (false, name.lowercased().hasPrefix("com.apple.") ? .appleItem : .needsReview) }
        if def.risk == .high { return (false, .highRisk) }
        for rule in def.smartSelect {
            switch rule {
            case .always: continue
            case .never: return (false, .needsReview)
            case .notModifiedFor(let days):
                guard let m = candidate.newestModification else { continue }
                if now().timeIntervalSince(m) < Double(days) * 86_400 { return (false, .tooRecent) }
            case .ownerNotRunning:
                if let hint = candidate.ownerHint, await runningApps.runningOwner(matching: hint) != nil {
                    return (false, .ownerRunning)
                }
                if !def.skipWhileRunning.isEmpty,
                   await runningApps.runningOwner(matching: OwnerHint(bundleIDs: def.skipWhileRunning, executableNames: def.skipWhileRunning)) != nil {
                    return (false, .ownerRunning)
                }
            case .brokenAndOlderThan(let days):
                guard let check = def.brokenCheck, BrokenItemClassifier.isBroken(path: candidate.path, check: check) else {
                    return (false, .notBroken)
                }
                if let m = candidate.newestModification, now().timeIntervalSince(m) < Double(days) * 86_400 { return (false, .tooRecent) }
            case .unmodifiedSinceCreation:
                // Written once and never edited (mail attachments the user did not touch): the item's own mtime within
                // 2 s of its birth, and nothing inside a folder (Mail keeps each attachment in its own folder) modified
                // after the folder was born.
                let fp = candidate.fingerprint
                if abs(fp.mtimeNanoseconds - fp.birthtimeNanoseconds) > 2_000_000_000 { return (false, .userData) }
                if let newest = candidate.newestModification,
                   newest.timeIntervalSince1970 - Double(fp.birthtimeNanoseconds) / 1e9 > 2 {
                    return (false, .userData)
                }
            case .recommendedOptIn:
                if !request.includeTrashInRecommended { return (false, .optInRequired) }
            case .notTrashedByGlintWithin:
                guard let recentlyTrashed, recentlyTrashed.complete else { return (false, .needsReview) }
                if !recentlyTrashed.permits(candidate) {
                    return (false, .trashedByGlintRecently)
                }
            case .largerThan(let bytes):
                if candidate.allocatedBytes < bytes { return (false, .needsReview) }
            }
        }
        return (true, nil)
    }

    /// "com.google.Chrome" -> bundle id + vendor + app name; "Google" -> app/vendor name only.
    public static func ownerHint(forName name: String, category: JunkCategoryDefinition) -> OwnerHint {
        var hint = ownerHint(forName: name)
        hint.bundleIDs = Array(Set(hint.bundleIDs + category.skipWhileRunning)).sorted()
        hint.executableNames = Array(Set(hint.executableNames + category.skipWhileRunning)).sorted()
        return hint
    }

    public static func ownerHint(forName name: String) -> OwnerHint {
        // "com.foo.bar.plist" and the ByHost "com.foo.bar.<UUID>.plist" belong to com.foo.bar.
        var stem = name
        if stem.hasSuffix(".plist") { stem = String(stem.dropLast(6)) }
        if let last = stem.split(separator: ".").last, last.count == 36, UUID(uuidString: String(last)) != nil {
            stem = String(stem.dropLast(37))
        }
        let parts = stem.split(separator: ".").map(String.init)
        if parts.count >= 3, parts[0].count <= 4 {
            return OwnerHint(bundleIDs: [stem.lowercased()], vendorComponent: parts[1].lowercased(),
                             appNames: [parts.last!], executableNames: [parts.last!])
        }
        return OwnerHint(bundleIDs: [], vendorComponent: stem.lowercased(), appNames: [stem], executableNames: [stem])
    }
}

extension NamePattern {
    /// A tiny glob for one path component: "*" alone, "prefix*", "*suffix", "*mid*", or a literal.
    static func glob(_ component: String) -> (String) -> Bool {
        if component == "*" { return { _ in true } }
        let stars = component.filter { $0 == "*" }.count
        if stars == 0 { return { $0 == component } }
        if component.hasPrefix("*") && component.hasSuffix("*") && stars == 2 {
            let mid = String(component.dropFirst().dropLast())
            return { $0.contains(mid) }
        }
        if component.hasPrefix("*") { let suffix = String(component.dropFirst()); return { $0.hasSuffix(suffix) } }
        if component.hasSuffix("*") { let prefix = String(component.dropLast()); return { $0.hasPrefix(prefix) } }
        let pieces = component.split(separator: "*", omittingEmptySubsequences: false).map(String.init)
        return { name in
            guard pieces.count == 2 else { return name == component }
            return name.hasPrefix(pieces[0]) && name.hasSuffix(pieces[1]) && name.count >= pieces[0].count + pieces[1].count
        }
    }
}
