import Foundation
import GlintCore

// The review table's special rows: tool rows with no file behind them (Time Machine snapshots) and device backups
// grouped by device (DESIGN.md §10.5). The store decides; the table only draws what these return.

extension CleanupStore {
    /// The item is a file Finder can show and Quick Look can preview (a snapshot tool row is not).
    public func canReveal(_ item: JunkItem) -> Bool { !CleanupCopy.isToolRow(item) }

    /// Highlighted rows that Finder and Quick Look can act on (the toolbar's Finder button reads this).
    public func revealableItems(withIDs ids: Set<LocationKey>) -> [JunkItem] {
        items(withIDs: ids).filter(canReveal)
    }

    /// The review table's rows of a category split by device, or nil when no item of it carries device facts (the
    /// table stays one plain list). Rows keep the table's order (search and sort) inside each section.
    func tableSections(in category: String) -> [CleanupTableSection]? {
        let rows = tableRows(in: category)
        guard rows.contains(where: { $0.item.groupKey != nil }) else { return nil }
        return CleanupBackupSections.group(rows)
    }
}

/// One device's backups on the review table: its name, then "마지막 백업 · 개수 · 크기" under it.
nonisolated struct CleanupTableSection: Identifiable, Equatable {
    let id: String
    let title: String
    let detail: String
    let rows: [CleanupTableRow]

    var accessibilityLabel: String { "\(title), \(detail)" }

    static func == (a: CleanupTableSection, b: CleanupTableSection) -> Bool {
        a.id == b.id && a.title == b.title && a.detail == b.detail && a.rows.map(\.id) == b.rows.map(\.id)
            && a.rows.map(\.checked) == b.rows.map(\.checked)
    }
}

/// Groups device backups by `JunkItem.groupKey` (the device), in the order their first row appears. Backups whose
/// Info.plist could not be read (no key) come last under their own heading, never mixed into a device.
enum CleanupBackupSections {
    static let unnamedDevice = L("이름 없는 기기", "Unnamed device")
    static let unknownBackups = L("기기 정보를 읽지 못한 백업", "Backup with unreadable device info")
    private static let unknownKey = "unknown"

    /// Sections over plain items (tests and callers without cached rows); `checked` marks the selected ones.
    static func make(_ items: [JunkItem], checked: Set<LocationKey>) -> [CleanupTableSection] {
        group(items.map { CleanupTableRow.make($0, checked: checked.contains($0.id)) })
    }

    static func group(_ rows: [CleanupTableRow]) -> [CleanupTableSection] {
        var order: [String] = []
        var byKey: [String: [CleanupTableRow]] = [:]
        for row in rows {
            let key = row.item.groupKey ?? unknownKey
            if byKey[key] == nil { order.append(key) }
            byKey[key, default: []].append(row)
        }
        let known = order.filter { $0 != unknownKey }
        let keys = byKey[unknownKey] == nil ? known : known + [unknownKey]
        return keys.compactMap { key in byKey[key].map { section(key: key, rows: $0) } }
    }

    private static func section(key: String, rows: [CleanupTableRow]) -> CleanupTableSection {
        let bytes = rows.reduce(0) { $0 + $1.item.allocatedBytes }
        let tail = L("백업 \(CleanupFormat.count(rows.count))개 · \(CleanupFormat.bytes(bytes))", "\(CleanupFormat.count(rows.count)) backups · \(CleanupFormat.bytes(bytes))")
        guard key != unknownKey else {
            return CleanupTableSection(id: key, title: unknownBackups, detail: tail, rows: rows)
        }
        let infos = rows.compactMap(\.item.deviceBackup)
        let title = infos.lazy.compactMap(\.deviceName).first { !$0.isEmpty } ?? unnamedDevice
        let last = infos.compactMap(\.lastBackupDate).max()
        let detail = last.map { L("마지막 백업 \(CleanupFormat.date($0)) · \(tail)", "Last backup \(CleanupFormat.date($0)) · \(tail)") } ?? tail
        return CleanupTableSection(id: "device." + key, title: title, detail: detail, rows: rows)
    }
}

/// The review table's order. Snapshot tool rows have no size: the size column orders them by the date it shows,
/// newest first when descending, and the header's direction reverses them like any other row.
enum CleanupTableOrder {
    static func sorted(_ items: [JunkItem], by key: CleanupStore.SortKey, ascending: Bool) -> [JunkItem] {
        switch key {
        case .size:
            return items.sorted { a, b in
                if a.allocatedBytes != b.allocatedBytes { return ordered(a.allocatedBytes, b.allocatedBytes, ascending) }
                if CleanupCopy.isToolRow(a), CleanupCopy.isToolRow(b), a.modifiedAt != b.modifiedAt {
                    return ordered(a.modifiedAt ?? .distantPast, b.modifiedAt ?? .distantPast, ascending)
                }
                return a.id < b.id
            }
        case .name:
            return items.sorted { a, b in
                let order = a.displayName.localizedStandardCompare(b.displayName)
                if order != .orderedSame { return ascending ? order == .orderedAscending : order == .orderedDescending }
                return a.id < b.id
            }
        case .date:
            return items.sorted { a, b in
                let da = a.modifiedAt ?? .distantPast, db = b.modifiedAt ?? .distantPast
                if da != db { return ordered(da, db, ascending) }
                return a.id < b.id
            }
        }
    }

    private static func ordered<T: Comparable>(_ a: T, _ b: T, _ ascending: Bool) -> Bool {
        ascending ? a < b : a > b
    }
}
