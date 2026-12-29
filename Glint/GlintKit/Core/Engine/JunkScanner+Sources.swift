// GlintCore engine · JunkScanner+Sources: the categories whose items are not simply the children of a catalog
// folder. Electron caches (roots derived from the installed Electron apps), folder-less tool rows (Time Machine
// local snapshots) and per-item metadata (device backups' Info.plist, iCloud-only trash items). Shared by the fake
// scanner where the rule is pure (row candidates, ownership, details).
import Foundation

extension JunkScanner {
    // MARK: Electron caches

    /// One Application Support folder of an installed Electron app, ready to open as a root.
    public struct ElectronRoot: Sendable, Hashable {
        public var app: ElectronApp
        public var folder: String
        public var kind: RootKind { .electronAppSupport(folder: folder) }

        public init(app: ElectronApp, folder: String) {
            self.app = app
            self.folder = folder
        }
    }

    /// Per app, the first folder candidate the policy can open (or refuses for a reason other than "absent"); apps
    /// without any are left out, and two apps never share a folder.
    func electronRoots() async -> [ElectronRoot] {
        guard let electronApps else { return [] }
        let policy = policy
        return Self.electronRoots(await electronApps.electronApps()) { folder in
            if case .failure(.vanished) = policy.makeRoot(.electronAppSupport(folder: folder)) { true } else { false }
        }
    }

    /// The rule both scanners use: per app, the first plain folder candidate that has not vanished; a folder two apps
    /// name goes to the first.
    public static func electronRoots(_ apps: [ElectronApp], isVanished: (String) -> Bool) -> [ElectronRoot] {
        var roots: [ElectronRoot] = []
        for app in apps {
            for folder in app.supportFolderCandidates where SafetyPolicy.isPlainFolderName(folder) {
                if isVanished(folder) { continue }
                if !roots.contains(where: { $0.folder.lowercased() == folder.lowercased() }) {
                    roots.append(ElectronRoot(app: app, folder: folder))
                }
                break
            }
        }
        return roots
    }

    /// The cache leaves of one Electron folder that no other category already offers.
    public static func electronCacheNames(listed: [String], folder: String) -> [String] {
        listed.filter { name in
            GlintJunkCatalog.electronCacheLeaves.contains(name)
                && !GlintJunkCatalog.isOwnedByAnotherCategory("~/Library/Application Support/\(folder)/\(name)",
                                                              excluding: GlintJunkCatalog.electronCachesID)
        }
    }

    // MARK: Folder-less tool rows

    /// A category whose only root is a tool listing (no folder to list): local snapshots.
    public static func isFolderlessTool(_ def: JunkCategoryDefinition) -> Bool {
        toolListing(of: def) != nil && def.roots.allSatisfy { if case .tool = $0 { true } else { false } }
    }

    /// The one path component naming a folder-less row: the snapshot's name, or a login item's name and id (two
    /// entries may share a name; "/" never appears in it).
    public static func folderlessRowKey(_ def: JunkCategoryDefinition, row: SimulatorDevice) -> String {
        guard toolListing(of: def) == .brokenLoginItems else { return row.name }
        let name = row.name.replacingOccurrences(of: "/", with: ":")
        return (name.isEmpty ? "#" : name + " #") + row.id
    }

    /// The synthetic candidate of a folder-less tool row. It names no file: the disposal engine runs its tool
    /// command (which re-lists right before acting) and never opens a path for it.
    public static func folderlessToolCandidate(_ def: JunkCategoryDefinition, row: SimulatorDevice) -> Candidate {
        let specIndex = def.roots.firstIndex { if case .tool = $0 { true } else { false } } ?? 0
        let listing = toolListing(of: def).map(\.rawValue) ?? "tool"
        let root = AllowedRoot(id: "tool.\(listing)", kind: .junk(category: def.id, specIndex: specIndex), canonicalPath: "",
                               fingerprint: Fingerprint(fsid: 0, inode: 0, fileType: 0, allocatedBytes: 0, mtimeNanoseconds: 0,
                                                        linkCount: 0, ownerUID: 0, flags: 0, birthtimeNanoseconds: 0),
                               volume: VolumeIdentity(fsid: 0, mountedFrom: "", fsTypeName: "", ignoresOwnership: false),
                               isCaseSensitive: false)
        let key = folderlessRowKey(def, row: row)
        let candidate = Candidate(id: "/" + key, origin: .junk(category: def.id), root: root,
                                  relativeComponents: [key], fingerprint: root.fingerprint, allocatedBytes: 0,
                                  cloud: .local, preferredDisposal: toolCommand(template: def.disposal, row: row),
                                  needsAdmin: false)
        return candidate
    }

    /// "2026-10-21-093012" (tmutil) as a local date: the parser 성능 uses, so both screens show one time.
    public static func snapshotDate(_ id: String) -> Date? {
        ToolOutputParser.isSnapshotDate(id) ? LocalSnapshot.date(fromSnapshotDate: id) : nil
    }

    /// The rows of a folder-less tool category, newest first (login items: by name). A row whose typed command
    /// cannot be built is never offered.
    public static func folderlessToolItems(_ def: JunkCategoryDefinition, rows: [SimulatorDevice],
                                           ignore: IgnoreMatcher) -> [JunkItem] {
        let listing = toolListing(of: def)
        return rows.compactMap { row -> JunkItem? in
            if listing == .brokenLoginItems, ClassicLoginItemTarget.command(for: row) == nil { return nil }
            let candidate = folderlessToolCandidate(def, row: row)
            if ignore.isIgnored(path: candidate.path) { return nil }
            let date = listing == .localSnapshots ? snapshotDate(row.id) : nil
            return JunkItem(candidate: candidate, category: def.id, displayName: row.name,
                            detail: listing.flatMap { toolDetail(listing: $0, row: row) }, allocatedBytes: 0, fileCount: 0,
                            modifiedAt: date, isSmartSelected: false,
                            uncheckedReason: def.risk == .high ? .highRisk : .needsReview)
        }
        .sorted { a, b in
            if a.modifiedAt != b.modifiedAt { return (a.modifiedAt ?? .distantPast) > (b.modifiedAt ?? .distantPast) }
            return a.displayName.localizedStandardCompare(b.displayName) == .orderedAscending
        }
    }

    func scanFolderlessTool(_ def: JunkCategoryDefinition, request: JunkScanRequest) async -> JunkCategoryResult {
        var issues = ScanIssues()
        guard let tools, let listing = Self.toolListing(of: def) else {
            return JunkCategoryResult(id: def.id, items: [], totalBytes: 0, smartSelectedBytes: 0, access: .absent,
                                      issues: issues, refused: [], refusedCount: 0)
        }
        var rows: [SimulatorDevice] = []
        var access = RootAccess.readable
        do { rows = try await tools.list(listing) } catch {
            // A listing that failed is not "no snapshots": the row says it could not read them.
            Log.scan.error("tool listing \(listing.rawValue, privacy: .private) failed: \(String(describing: error), privacy: .private)")
            issues.record(.other, path: "tool listing (\(listing))")
            access = .unreadable
        }
        let items = Self.folderlessToolItems(def, rows: rows, ignore: request.ignore)
        return JunkCategoryResult(id: def.id, items: items, totalBytes: 0, smartSelectedBytes: 0, access: access,
                                  issues: issues, refused: [], refusedCount: 0)
    }

    // MARK: Per-item metadata

    /// Device backup metadata and the iCloud-only line, applied to an item the scanner just built.
    public static func withItemInfo(_ item: JunkItem, def: JunkCategoryDefinition,
                                    backup: DeviceBackupReader.Reading?) -> JunkItem {
        var out = item
        if item.isCloudOnly {
            out.allocatedBytes = 0
            out.candidate.allocatedBytes = 0
            out.detail = GlintJunkCatalog.cloudOnlyDetail
        }
        guard def.itemInfo == .deviceBackup else { return out }
        switch backup {
        case .info(let info):
            out.deviceBackup = info
            out.groupKey = info.deviceKey
            out.detail = info.deviceName ?? out.detail
        case .unreadable:
            out.detail = out.detail ?? GlintJunkCatalog.backupUnreadableDetail
        case .noInfo?, nil:
            break
        }
        return out
    }

    /// Reads the per-item metadata the category asks for (nil when it asks for none).
    static func backupReading(_ def: JunkCategoryDefinition, candidate: Candidate) -> DeviceBackupReader.Reading? {
        guard def.itemInfo == .deviceBackup, candidate.relativeComponents.count == 1 else { return nil }
        return DeviceBackupReader.read(backup: candidate.name, beneath: candidate.root)
    }
}
