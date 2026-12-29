import Foundation
import GlintCore

// ClutterStore: what the done screen tells (moved files per kind, names kept from the plan) and how rows leave the
// result (moved to the Trash, ignored): groups left with one member stop being groups.
extension ClutterStore {
    // MARK: Done

    /// Results of the last removal: everything that reached the Trash (or was removed).
    public var movedResults: [DisposalItemResult] {
        (report?.results ?? itemResults).filter { $0.outcome == .trashed || $0.outcome == .removed }
    }

    /// Items left where they were (skipped, failed, partly removed), named on the done screen.
    public var failedResults: [DisposalItemResult] {
        (report?.results ?? itemResults).filter { $0.outcome != .trashed && $0.outcome != .removed }
    }

    /// Bytes the last removal moved to the Trash plus any it unlinked.
    public var movedBytes: ByteCount { (report?.trashedBytes ?? 0) + (report?.freedBytes ?? 0) }

    /// Bytes now waiting in the Trash (still used until it is emptied).
    public var trashedBytes: ByteCount { report?.trashedBytes ?? 0 }

    /// Done screen "휴지통에서 보기": the moved files where they now are.
    public func revealTrashed() async {
        let urls = movedResults.compactMap(\.trashedPath).map { URL(filePath: $0) }
        guard !urls.isEmpty else { return }
        await services.workspace.revealInFinder(urls)
    }

    /// Moved files of one kind, in plan order (the done screen lists them under their kind).
    public func movedResults(of kind: ClutterKind) -> [DisposalItemResult] {
        movedResults.filter { removedSnapshot[$0.id]?.kind == kind }
    }

    /// What went where, per kind, in tab order. A file counts once (`primaryKind`).
    public var doneLines: [DoneLine] {
        var lines: [ClutterKind: DoneLine] = [:]
        for r in movedResults {
            guard let snap = removedSnapshot[r.id] else { continue }
            lines[snap.kind, default: DoneLine(kind: snap.kind, count: 0, bytes: 0)].count += 1
            lines[snap.kind]?.bytes += snap.bytes
        }
        return [ClutterKind.large, .old, .duplicate, .similarImage, .download].compactMap { lines[$0] }
    }

    /// The display name of a planned item (for failed rows), from the snapshot taken when the removal started.
    public func plannedName(_ id: LocationKey) -> String? { removedSnapshot[id]?.name }
    public func plannedBytes(_ id: LocationKey) -> ByteCount? { removedSnapshot[id]?.bytes }
    /// Where a planned item was when the removal started.
    public func plannedPath(_ id: LocationKey) -> String? { removedSnapshot[id]?.path }

    /// The item the running removal is on: the first of its plan with no result yet (the engine works in plan order,
    /// as the removing list shows it). Nil before a removal and once every item has its result.
    var movingItem: LocationKey? {
        guard phase == .removing else { return nil }
        let handled = Set(itemResults.map(\.id))
        return removingOrder.first { !handled.contains($0) }
    }

    /// One report for the done screen. Its dates span both runs (and the wait between them), so the screen reads the
    /// work time from `removalSeconds`, never from these dates.
    static func merge(_ old: DisposalReport, _ new: DisposalReport) -> DisposalReport {
        DisposalReport(runID: old.runID, module: old.module, startedAt: old.startedAt, finishedAt: new.finishedAt,
                       results: merge(old.results, new.results), freedBytes: old.freedBytes + new.freedBytes,
                       trashedBytes: old.trashedBytes + new.trashedBytes,
                       availableImportantBefore: old.availableImportantBefore,
                       availableImportantAfter: new.availableImportantAfter ?? old.availableImportantAfter)
    }

    /// Earlier results with the retried ones replaced in place; new items (none, for a retry) at the end.
    static func merge(_ old: [DisposalItemResult], _ new: [DisposalItemResult]) -> [DisposalItemResult] {
        let retried = Dictionary(new.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
        let known = Set(old.map(\.id))
        return old.map { retried[$0.id] ?? $0 } + new.filter { !known.contains($0.id) }
    }

    /// The kind a moved file is told under, each file once: duplicate copy, then large, then old, then similar image,
    /// then download.
    static func primaryKind(_ file: ClutterFile) -> ClutterKind {
        if file.duplicateGroup != nil { return .duplicate }
        if file.kinds.contains(.large) { return .large }
        if file.kinds.contains(.old) { return .old }
        if file.similarGroup != nil || file.kinds.contains(.similarImage) { return .similarImage }
        return file.kinds.contains(.download) ? .download : .large
    }

    /// Takes files out of the result, with whatever the result holds inside them (a Downloads folder takes the large
    /// or old files in it along): duplicate and similar groups left with one member stop being groups (that file loses
    /// its mark, and leaves the result when it was only that).
    func drop(_ removed: Set<LocationKey>) {
        guard !removed.isEmpty else { return }
        guard var res = result else { selected.subtract(removed); return }
        let gonePaths = Set(res.files.filter { removed.contains($0.id) }.map(\.candidate.path))
        var gone = removed
        if !gonePaths.isEmpty {
            for file in res.files where Self.ancestors(of: file.candidate.path).contains(where: gonePaths.contains) {
                gone.insert(file.id)
            }
        }
        selected.subtract(gone)
        res.files.removeAll { gone.contains($0.id) }
        let dissolved = Self.prune(&res.duplicateGroups, removing: gone)
        let dissolvedSimilar = Self.prune(&res.similarGroups, removing: gone)
        if !dissolved.isEmpty || !dissolvedSimilar.isEmpty {
            for i in res.files.indices {
                if let gid = res.files[i].duplicateGroup, dissolved.contains(gid) {
                    res.files[i].duplicateGroup = nil
                    res.files[i].kinds.remove(.duplicate)
                    selected.remove(res.files[i].id)
                }
                if let gid = res.files[i].similarGroup, dissolvedSimilar.contains(gid) {
                    res.files[i].similarGroup = nil
                    res.files[i].kinds.remove(.similarImage)
                    selected.remove(res.files[i].id)
                }
            }
            res.files.removeAll { $0.kinds.isEmpty }
        }
        result = res
    }

    /// Removes `gone` from every group; returns the ids of the groups left with fewer than two members (dropped).
    private static func prune<Group: ClutterGroupMembers>(_ groups: inout [Group], removing gone: Set<LocationKey>) -> Set<Int> {
        var dissolved: Set<Int> = []
        groups = groups.compactMap { group in
            var group = group
            group.files.removeAll { gone.contains($0) }
            if group.files.count > 1 { return group }
            dissolved.insert(group.id)
            return nil
        }
        return dissolved
    }
}

/// The two kinds of group a clutter result holds: an id and the members' keys, keeper first.
protocol ClutterGroupMembers {
    var id: Int { get }
    var files: [LocationKey] { get set }
}

extension DuplicateGroup: ClutterGroupMembers {}
extension SimilarImageGroup: ClutterGroupMembers {}
