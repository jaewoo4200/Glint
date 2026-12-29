// GlintFakes · FakeJunkScanner: the junk catalog applied to the fake world (Cleanup, Smart Care).
//
// Public API:
//   FakeJunkScanner(world:timing:)   JunkScanning. `catalog` is the sample's (GlintJunkCatalog). `scan` emits, per
//                                    requested category in catalog order, `categoryStarted`, one `progress` per item
//                                    found (one with zero items when there is none), `categoryFinished`; then
//                                    `finished`. Buffering `.unbounded`, like the live scanner.
//
// Mirrors the live JunkScanner: roots come from FakeSafetyPolicy.makeRoot (FDA, EACCES and vanished roots set
// `access`), every child (or glob match) goes through admit (ignored, other-owner and protected items land in
// `refused`), catalog `hidden` names are never offered, smart selection follows the catalog rules against the
// world (running apps, item age, Trash opt-in, items Glint itself trashed). Ignored categories come back empty,
// items whose owner bundle ID is ignored are skipped, Trash items carry `mustRemovePermanently`, and
// `mountedVolumeTrashes` is one `.volumeTrash(uuid)` root per volume registered through `updateVolumes`.
// Electron caches come from `sample.electronApps` (FakeElectronApps is the same list), iCloud trash items through the
// policy's narrow exception (dataless ones at 0 bytes with the iCloud-only line), device backups carry
// `sample.deviceBackups[path]`, and local snapshots are the folder-less tool rows of `sample.toolRows`.
import Foundation
import GlintCore

/// ElectronAppFinding over the sample: `sample.electronApps`.
public struct FakeElectronApps: ElectronAppFinding {
    let world: FakeWorld
    public init(world: FakeWorld) { self.world = world }
    public func electronApps() async -> [ElectronApp] { world.sample.electronApps }
}

public struct FakeJunkScanner: JunkScanning {
    let world: FakeWorld
    let timing: FakeTiming

    public init(world: FakeWorld, timing: FakeTiming = .instant) {
        self.world = world
        self.timing = timing
    }

    public var catalog: [JunkCategoryDefinition] { world.sample.catalog }

    public func scan(_ request: JunkScanRequest) -> AsyncStream<JunkScanEvent> {
        let scanner = self
        return FakeStream.make(world: world, timing: timing) { out in
            let startedAt = scanner.world.now
            let trashed = scanner.recentlyTrashed()
            var results: [JunkCategoryResult] = []
            for definition in scanner.definitions(for: request) {
                try await out.emit(.categoryStarted(definition.id), pause: 0.5)
                let result = scanner.result(for: definition, request: request, recentlyTrashed: trashed)
                if result.items.isEmpty {
                    let root = definition.roots.first?.rootPath.map(scanner.world.sample.path)
                    try await out.emit(.progress(JunkScanProgress(category: definition.id, itemsFound: 0, bytesFound: 0,
                                                                  currentPath: root)))
                }
                var bytes: ByteCount = 0
                for (index, item) in result.items.enumerated() {
                    bytes += item.allocatedBytes
                    try await out.emit(.progress(JunkScanProgress(category: definition.id, itemsFound: index + 1,
                                                                  bytesFound: bytes, currentPath: item.candidate.path)),
                                       pause: 0.3)
                }
                scanner.world.advance(by: .milliseconds(600))
                try await out.emit(.categoryFinished(result))
                results.append(result)
            }
            try await out.emit(.finished(JunkScanResult(categories: results, startedAt: startedAt,
                                                        finishedAt: scanner.world.now)))
        }
    }

    /// What the stream's `finished` event carries, computed at once (summaries, store tests). Does not move the clock.
    func result(for request: JunkScanRequest) -> JunkScanResult {
        let trashed = recentlyTrashed()
        let categories = definitions(for: request).map { result(for: $0, request: request, recentlyTrashed: trashed) }
        return JunkScanResult(categories: categories, startedAt: world.now, finishedAt: world.now)
    }

    func definitions(for request: JunkScanRequest) -> [JunkCategoryDefinition] {
        catalog.filter { request.categories.contains($0.id) }
    }

    // MARK: One category

    struct TrashedKey: Hashable { let fsid: UInt64; let inode: UInt64 }

    /// (fsid, inode) of everything Glint moved to a Trash within the longest `notTrashedByGlintWithin` window.
    func recentlyTrashed() -> Set<TrashedKey> {
        let days = catalog.flatMap(\.smartSelect)
            .compactMap { if case .notTrashedByGlintWithin(let d) = $0 { d } else { nil } }.max() ?? 0
        guard days > 0 else { return [] }
        return Set(FakeDeletionLog.recent(days: days, in: world)
            .filter { $0.phase == .result && $0.outcome == .trashed }
            .map { TrashedKey(fsid: $0.fingerprint.fsid, inode: $0.fingerprint.inode) })
    }

    func result(for definition: JunkCategoryDefinition, request: JunkScanRequest,
                recentlyTrashed: Set<TrashedKey>) -> JunkCategoryResult {
        let safety = FakeSafetyPolicy(world: world)
        var items: [JunkItem] = []
        var refused: [RefusedItem] = []
        var refusedCount = 0
        var access: RootAccess = .absent
        var totalBytes: ByteCount = 0

        func refuse(_ path: String, id: String, _ refusal: Refusal) {
            refusedCount += 1
            if refused.count < 200 { refused.append(RefusedItem(candidateID: id, path: path, refusal: refusal)) }
        }
        // An ignored category comes back empty and readable (the live scanner's rule).
        if request.ignore.isIgnored(category: definition.id) {
            return JunkCategoryResult(id: definition.id, items: [], totalBytes: 0, smartSelectedBytes: 0,
                                      access: .readable, issues: ScanIssues(), refused: [], refusedCount: 0)
        }
        let isTrash = definition.group == GlintJunkCatalog.Group.trash
        let toolListing = JunkScanner.toolListing(of: definition)
        if JunkScanner.isFolderlessTool(definition) { return folderlessToolResult(definition, request: request) }
        var toolRows: [SimulatorDevice]?   // listed lazily once the folder has children, as the live scanner does
        var issues = ScanIssues()

        // Every (spec, root kind) pair: catalog roots, one Trash root per registered writable volume, one
        // Application Support folder per Electron app of the sample.
        var roots: [(spec: RootSpec, kind: RootKind, owner: ElectronApp?)] = []
        for (index, spec) in definition.roots.enumerated() {
            switch spec {
            case .mountedVolumeTrashes:
                roots += safety.writableVolumeUUIDs.map { (spec, RootKind.volumeTrash(volumeUUID: $0), nil) }
            case .tool:
                continue
            case .electronCaches:
                roots += electronRoots(safety).map { (spec, $0.kind, $0.app) }
            default:
                roots.append((spec, .junk(category: definition.id, specIndex: index), nil))
            }
        }

        for (spec, kind, electronOwner) in roots {
            let allowed: AllowedRoot
            switch safety.makeRoot(kind) {
            case .failure(let refusal):
                switch refusal {
                case .needsFullDiskAccess: access = Self.merge(access, .tccDenied)
                case .posix(let code) where code == EACCES: access = Self.merge(access, .posixDenied)
                case .vanished: access = Self.merge(access, .absent)
                default: refuse(spec.rootPath.map(world.sample.path) ?? "\(kind)", id: "", refusal)
                }
                continue
            case .success(let r): allowed = r
            }
            access = Self.merge(access, .readable)
            let children = world.children(of: allowed.canonicalPath).map(\.name).sorted()
            let matches: [[String]] = switch spec {
            case .glob(let pattern, _): expandGlob(world.sample.path(pattern), root: allowed.canonicalPath)
            case .item(let path, _): children.contains(FakePath.name(path)) ? [[FakePath.name(path)]] : []
            case .children, .mountedVolumeTrashes: children.map { [$0] }
            case .electronCaches:
                if case .electronAppSupport(let folder) = kind {
                    JunkScanner.electronCacheNames(listed: children, folder: folder).map { [$0] }
                } else { [] }
            case .tool: []
            }
            if let toolListing, toolRows == nil, !matches.isEmpty {
                if world.has(.toolFails) {   // FakeToolRunner.list throws: the live scanner records an issue
                    issues.record(.other, path: "xcrun simctl (\(toolListing))")
                    toolRows = []
                } else {
                    toolRows = world.toolRows.filter { $0.listing == toolListing }.map(\.device)
                }
            }
            for relative in matches {
                let name = relative.last ?? ""
                if definition.hidden.matches(name) { continue }
                var row: SimulatorDevice?
                if let toolListing {
                    guard let r = JunkScanner.toolRow(forChild: name, listing: toolListing, rows: toolRows ?? []) else { continue }
                    row = r
                }
                let path = allowed.canonicalPath + "/" + relative.joined(separator: "/")
                let disposal = row.map { JunkScanner.toolCommand(template: definition.disposal, row: $0) } ?? definition.disposal
                let allowOtherOwner = toolListing.map { row != nil && JunkScanner.allowsOtherOwner($0) } ?? false
                var candidate: Candidate
                switch safety.admit(URL(filePath: path), root: allowed, origin: .junk(category: definition.id),
                                    disposal: disposal, ignore: request.ignore, allowOtherOwner: allowOtherOwner) {
                case .failure(let refusal):
                    refuse(path, id: path, refusal)
                    continue
                case .success(let c):
                    candidate = c
                }
                let hint = electronOwner?.ownerHint ?? JunkScanner.ownerHint(forName: name, category: definition)
                candidate.ownerHint = hint
                candidate.mustRemovePermanently = isTrash
                if row != nil { candidate.needsAdmin = false }
                if hint.bundleIDs.contains(where: request.ignore.isIgnored(bundleID:)) { continue }
                if candidate.allocatedBytes < definition.minimumBytes { continue }
                let (selected, reason) = smartSelection(definition, candidate: candidate, name: name,
                                                        request: request, recentlyTrashed: recentlyTrashed)
                let files = world.totals(path)?.files ?? 0
                let built = JunkItem(candidate: candidate, category: definition.id, displayName: row?.name ?? name,
                                     detail: toolListing.flatMap { l in row.flatMap { JunkScanner.toolDetail(listing: l, row: $0) } },
                                     allocatedBytes: candidate.allocatedBytes, fileCount: files,
                                     modifiedAt: candidate.newestModification, isSmartSelected: selected,
                                     uncheckedReason: reason)
                let backup = definition.itemInfo == .deviceBackup ? world.sample.deviceBackups[path] : nil
                let item = JunkScanner.withItemInfo(built, def: definition, backup: backup.map { .info($0) } ?? .noInfo)
                items.append(item)
                totalBytes += item.allocatedBytes
            }
        }
        items.sort { $0.allocatedBytes != $1.allocatedBytes ? $0.allocatedBytes > $1.allocatedBytes : $0.id < $1.id }
        let smart = items.filter(\.isSmartSelected).reduce(0) { $0 + $1.allocatedBytes }
        return JunkCategoryResult(id: definition.id, items: items, totalBytes: totalBytes, smartSelectedBytes: smart,
                                  access: access, issues: issues, refused: refused, refusedCount: refusedCount)
    }

    /// The live scanner's rule: per app, the first folder candidate that is not absent; no folder is shared.
    func electronRoots(_ safety: FakeSafetyPolicy) -> [JunkScanner.ElectronRoot] {
        JunkScanner.electronRoots(world.sample.electronApps) { folder in
            if case .failure(.vanished) = safety.makeRoot(.electronAppSupport(folder: folder)) { true } else { false }
        }
    }

    /// Local snapshots: the sample's tool rows of the category's listing (an issue when `.toolFails`).
    func folderlessToolResult(_ definition: JunkCategoryDefinition, request: JunkScanRequest) -> JunkCategoryResult {
        var issues = ScanIssues()
        var rows: [SimulatorDevice] = []
        var access = RootAccess.readable
        if world.has(.toolFails) {
            issues.record(.other, path: "tool listing (\(JunkScanner.toolListing(of: definition).map(\.rawValue) ?? ""))")
            access = .unreadable
        } else {
            rows = JunkScanner.toolListing(of: definition).map { FakeToolRunner(world: world).rows($0) } ?? []
        }
        return JunkCategoryResult(id: definition.id, items: JunkScanner.folderlessToolItems(definition, rows: rows,
                                                                                          ignore: request.ignore),
                                  totalBytes: 0, smartSelectedBytes: 0, access: access, issues: issues,
                                  refused: [], refusedCount: 0)
    }

    static func merge(_ a: RootAccess, _ b: RootAccess) -> RootAccess {
        if a == .readable || b == .readable { return .readable }
        if a == .tccDenied || b == .tccDenied { return .tccDenied }
        if a == .posixDenied || b == .posixDenied { return .posixDenied }
        if a == .unreadable || b == .unreadable { return .unreadable }
        return .absent
    }

    /// Expands the components after the root's literal prefix against the tree (never entering dataless folders).
    func expandGlob(_ pattern: String, root: String) -> [[String]] {
        let parts = FakePath.components(pattern)
        let rest = Array(parts.drop { !$0.contains("*") })
        guard !rest.isEmpty else { return [] }
        var results: [[String]] = []
        func walk(_ path: String, prefix: [String], depth: Int) {
            let matches = Self.glob(rest[depth])
            for child in world.children(of: path) where matches(child.name) {
                let next = prefix + [child.name]
                if depth == rest.count - 1 {
                    results.append(next)
                } else if child.isContainer && child.cloud != .dataless {
                    walk(child.path, prefix: next, depth: depth + 1)
                }
            }
        }
        walk(root, prefix: [], depth: 0)
        return results
    }

    /// One path component: "*", "prefix*", "*suffix", "*mid*", "a*b" or a literal (the live scanner's rules).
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
            return name.hasPrefix(pieces[0]) && name.hasSuffix(pieces[1])
                && name.count >= pieces[0].count + pieces[1].count
        }
    }

    /// The live scanner's smart-selection order: redirected root, unchecked names, high risk, then the rules.
    func smartSelection(_ definition: JunkCategoryDefinition, candidate: Candidate, name: String,
                        request: JunkScanRequest, recentlyTrashed: Set<TrashedKey>) -> (Bool, UncheckedReason?) {
        if candidate.root.redirectedTo != nil { return (false, .redirectedRoot) }
        if definition.unchecked.matches(name) {
            return (false, name.lowercased().hasPrefix("com.apple.") ? .appleItem : .needsReview)
        }
        if definition.risk == .high { return (false, .highRisk) }
        let running = world.runningApps
        for rule in definition.smartSelect {
            switch rule {
            case .always: continue
            case .never: return (false, .needsReview)
            case .notModifiedFor(let days):
                guard let modified = candidate.newestModification else { continue }
                if world.now.timeIntervalSince(modified) < Double(days) * 86_400 { return (false, .tooRecent) }
            case .ownerNotRunning:
                if let hint = candidate.ownerHint, FakeRunningApps.owner(matching: hint, in: running) != nil {
                    return (false, .ownerRunning)
                }
                if !definition.skipWhileRunning.isEmpty,
                   FakeRunningApps.owner(matching: OwnerHint(bundleIDs: definition.skipWhileRunning,
                                                             executableNames: definition.skipWhileRunning),
                                         in: running) != nil {
                    return (false, .ownerRunning)
                }
            case .brokenAndOlderThan:
                return (false, .notBroken)   // the sample world holds no broken plists
            case .unmodifiedSinceCreation:
                // The live rule: the item's own mtime within 2 s of its birth, and nothing inside modified after it.
                let fp = candidate.fingerprint
                if abs(fp.mtimeNanoseconds - fp.birthtimeNanoseconds) > 2_000_000_000 { return (false, .userData) }
                if let newest = candidate.newestModification,
                   newest.timeIntervalSince1970 - Double(fp.birthtimeNanoseconds) / 1e9 > 2 {
                    return (false, .userData)
                }
            case .recommendedOptIn:
                if !request.includeTrashInRecommended { return (false, .optInRequired) }
            case .notTrashedByGlintWithin:
                if recentlyTrashed.contains(TrashedKey(fsid: candidate.fingerprint.fsid,
                                                       inode: candidate.fingerprint.inode)) {
                    return (false, .trashedByGlintRecently)
                }
            case .largerThan(let bytes):
                if candidate.allocatedBytes < bytes { return (false, .needsReview) }
            }
        }
        return (true, nil)
    }
}
