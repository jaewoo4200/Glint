import SwiftUI

// GlintFeatures · GlintReviewTableCells: the cells of GlintReviewTable, shared with module tables that keep their own
// columns (정리's sectioned and compact table). Moved out of GlintDesign.swift unchanged; the lock-in-checkbox mark, the
// section header and the date-in-size-column cell come from the 잡동사니 and 정리 modules' copies (Track D, 2026-11-15).

/// Where a locked row shows its lock.
enum GlintReviewLockMark: Sendable {
    /// In front of the row's name (the design system's table).
    case beforeName
    /// Inside the disabled checkbox (§10.6 보호: "행에 자물쇠"), so every name starts at the same x (잡동사니).
    case inCheckbox
}

/// The review table's fixed column widths: check, size, date (the name column takes the rest).
enum GlintReviewTableColumns {
    static let check: CGFloat = 22
    static let size: CGFloat = 70
    static let date: CGFloat = 92
}

/// A cell's text in the table inks (onAccent on a focused selected row).
struct GlintTableText: View {
    let text: String
    let font: Font
    let role: GlintTableInk.Role
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.glintPalette) private var p

    var body: some View {
        Text(text).font(font).foregroundStyle(GlintTableInk.color(role, p, prominence))
    }
}

/// Name and badges, then the full path truncated at the head. With `lockMark: .beforeName` a locked row's lock leads
/// the name; with `.inCheckbox` the name keeps the column's x.
struct GlintReviewNameCell<Item: GlintReviewItem>: View {
    let item: Item
    let highlighted: Bool
    var lockMark: GlintReviewLockMark = .beforeName
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.glintPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 6) {
                if item.locked && lockMark == .beforeName {
                    Image(systemName: "lock.fill").font(GlintTheme.Typography.glyphLock)
                        .foregroundStyle(GlintTableInk.color(.secondary, p, prominence))
                }
                Text(item.name)
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(GlintTableInk.color(item.checked && !item.locked ? .primary : .secondary, p, prominence))
                    .lineLimit(1)
                    .truncationMode(.middle)
                ForEach(item.badges, id: \.self) { b in
                    GlintBadge(text: b.text, symbol: b.symbol)
                }
            }
            Text(item.path)
                .font(GlintTheme.Typography.path)
                .foregroundStyle(GlintTableInk.color(.tertiary, p, prominence, highlighted: highlighted))
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.vertical, 3)
    }
}

/// On the accent fill every enabled box gets a 1 pt onAccent edge (an unchecked dark box is 2.8:1 against the fill,
/// a checked one merges with it); drawn inside the control's frame so it presses with the mark. With
/// `lockMark: .inCheckbox` a locked row's disabled box carries the lock (shape, not only the sunken fill).
struct GlintReviewCheckCell<Item: GlintReviewItem>: View {
    let item: Item
    var lockMark: GlintReviewLockMark = .beforeName
    let onToggle: (Item) -> Void
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.glintPalette) private var p

    var body: some View {
        TriStateCheckbox(state: item.checked ? .on : .off, label: item.name, disabled: item.locked,
                         size: GlintTheme.Size.itemCheckbox, accentEdge: prominence == .increased,
                         help: item.locked ? item.lockedReason : nil) {
            onToggle(item)
        }
        .overlay {
            if item.locked && lockMark == .inCheckbox {
                // The design system's lock glyph (§8), small enough for the 15 pt box at the symbol's small scale.
                Image(systemName: "lock.fill")
                    .font(GlintTheme.Typography.glyphLock)
                    .imageScale(.small)
                    .foregroundStyle(GlintTableInk.color(.secondary, p, prominence))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

/// The size column's cell. A row with no size (a tool row: a snapshot, a backup made by a tool) shows its short date
/// there instead (`showsDate`, with the date already in `sizeText`), and VoiceOver hears that it is a date.
struct GlintReviewSizeCell<Item: GlintReviewItem>: View {
    let item: Item
    var showsDate = false

    var body: some View {
        GlintTableText(text: item.sizeText, font: GlintTheme.Typography.bodyNumeral,
                       role: item.checked && !item.locked ? .primary : .secondary)
            .frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityLabel(GlintReviewSizeCell.accessibilityLabel(sizeText: item.sizeText, dateText: item.dateText,
                                                                       showsDate: showsDate))
    }
}

extension GlintReviewSizeCell {
    /// "날짜 10. 21." for a date shown in the size column, else the size as written.
    static func accessibilityLabel(sizeText: String, dateText: String, showsDate: Bool) -> String {
        showsDate ? L("날짜 \(dateText)", "Date \(dateText)") : sizeText
    }
}

/// A section's header row in a sectioned review table (one per group: a device's backups): a glyph, the group's title
/// beside its one-line detail ("마지막 백업 · 개수 · 크기"). Both stay one line; the title gives way last.
/// One VoiceOver header element.
struct GlintReviewSectionHeader: View {
    let symbol: String
    let title: String
    let detail: String
    let accessibilityLabel: String
    @Environment(\.glintPalette) private var p

    var body: some View {
        HStack(spacing: GlintTheme.Space.s) {
            Image(systemName: symbol).foregroundStyle(p.textSecondary).accessibilityHidden(true)
            Text(title)
                .font(GlintTheme.Typography.callout.weight(.semibold))
                .foregroundStyle(p.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)
            Text(detail)
                .font(GlintTheme.Typography.caption)
                .foregroundStyle(p.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityAddTraits(.isHeader)
    }
}
