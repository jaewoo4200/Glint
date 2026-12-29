import GlintCore
import SwiftUI

/// The review's item table: GlintReviewTable's columns, cells and look (a real SwiftUI `Table` straight on the
/// frosted panel, two-line cells: name + badges, then the full path cut at the head; size and date columns), plus a
/// compact form for a narrow panel (DESIGN.md §10.5, §11: the 900 pt window). Compact, the date column steps out and
/// the badges move to the path line, so the name keeps the whole first line and is never cut to a letter.
/// The check, size and date cells and the device section header are the design system's (GlintReviewTableCells); the
/// name cell (compact form, detail line, tooltip) and the sectioned / compact columns stay here until GlintReviewTable
/// offers them itself.
struct CleanupReviewTable: View {
    let items: [CleanupTableRow]
    /// Device backups split by device (CleanupStore.tableSections): one header row per device. nil: one plain list.
    var sections: [CleanupTableSection]? = nil
    @Binding var selection: Set<LocationKey>
    @Binding var sortOrder: [KeyPathComparator<CleanupTableRow>]
    var compact = false
    var onToggle: (CleanupTableRow) -> Void = { _ in }

    /// The comparator the "크기" column header shows its indicator for.
    nonisolated static func sizeComparator(order: SortOrder = .reverse) -> KeyPathComparator<CleanupTableRow> {
        KeyPathComparator(\CleanupTableRow.sizeValue, order: order)
    }

    var body: some View {
        Group {
            if let sections {
                // The size header still sorts, inside each device's section (devices keep their order).
                Table(of: CleanupTableRow.self, selection: $selection, sortOrder: $sortOrder) {
                    columns
                } rows: {
                    ForEach(sections) { section in
                        Section {
                            ForEach(section.rows.sorted(using: sortOrder)) { TableRow($0) }
                        } header: {
                            GlintReviewSectionHeader(symbol: "iphone.gen3", title: section.title, detail: section.detail,
                                                     accessibilityLabel: section.accessibilityLabel)
                        }
                    }
                }
            } else {
                Table(items.sorted(using: sortOrder), selection: $selection, sortOrder: $sortOrder) { columns }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
    }

    @TableColumnBuilder<CleanupTableRow, KeyPathComparator<CleanupTableRow>>
    private var columns: some TableColumnContent<CleanupTableRow, KeyPathComparator<CleanupTableRow>> {
        TableColumn("") { (item: CleanupTableRow) in
            GlintReviewCheckCell(item: item, onToggle: onToggle)
        }
        .width(GlintReviewTableColumns.check)
        TableColumn(L("이름 · 위치", "Name · Location")) { (item: CleanupTableRow) in
            CleanupReviewNameCell(item: item, highlighted: selection.contains(item.id), compact: compact)
        }
        .width(min: 120)
        // A snapshot row has no size: it shows its date here ("10. 21."), and VoiceOver hears that it is one.
        TableColumn(L("크기", "Size"), value: \CleanupTableRow.sizeValue) { (item: CleanupTableRow) in
            GlintReviewSizeCell(item: item, showsDate: item.isToolRow)
        }
        .width(GlintReviewTableColumns.size)
        if !compact {
            TableColumn(L("수정일", "Modified")) { (item: CleanupTableRow) in
                GlintTableText(text: item.dateText, font: GlintTheme.Typography.captionNumeral, role: .secondary)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
            .width(GlintReviewTableColumns.date)
        }
    }
}

/// Name (+ badges) over the path cut at the head; compact, the badges lead the path line instead.
private struct CleanupReviewNameCell: View {
    let item: CleanupTableRow
    let highlighted: Bool
    let compact: Bool
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.glintPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if item.locked {
                    Image(systemName: "lock.fill").font(GlintTheme.Typography.glyphLock)
                        .foregroundStyle(GlintTableInk.color(.secondary, p, prominence))
                }
                Text(item.name)
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(GlintTableInk.color(item.checked && !item.locked ? .primary : .secondary, p, prominence))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .layoutPriority(1)
                if !compact { badges }
            }
            HStack(spacing: 6) {
                if compact { badges }
                Text([item.item.detail, item.path].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(GlintTableInk.color(.tertiary, p, prominence, highlighted: highlighted))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.vertical, 3)
        .help([item.item.detail, item.isToolRow ? item.path : item.item.candidate.path].compactMap { $0 }.joined(separator: "\n"))
    }

    private var badges: some View {
        ForEach(item.badges, id: \.self) { b in
            GlintBadge(text: b.text, symbol: b.symbol)
        }
    }
}
