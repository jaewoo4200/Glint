import AppKit
import GlintCore
import SwiftUI

/// "로그인 · 백그라운드 항목": one `Table` on the frosted panel, a section per `LoginItem.kindOrder` kind. Rows follow
/// the two-line rule (name + badges, then the label or the program path, head-truncated). Locked rows (protected,
/// system scope, System Settings items) show a lock and a disabled checkbox that says why on hover. The Table takes
/// keyboard focus once, when the review arrives from a scan the user watched (`focusRequest`, raised by
/// PerformanceScreen on scanning → results), so arrows and Space work at once. Focus that arrives without a click (Tab,
/// that hand-over) highlights the first row when none is, so the focused Table always shows where it is (DESIGN.md
/// §17.4); a click picks its own row. Its highlighted row follows the design
/// system's Table-cell rule (GlintTableInk, read inside each cell's own view): on the focused Table's accent-filled
/// row every line of text is onAccent, on the grey row of a Table that lost focus the path line moves up to
/// textSecondary. It never takes focus on its own otherwise: not when it comes back after a search that matched
/// nothing (focus stays in the search field) and not on module entry (focus stays in the sidebar). A click on a row
/// highlights it (toolbar: Finder에서 보기), its checkbox picks it, and a checked row offers its allowed actions.
/// A search that matches nothing swaps the Table for the empty state, so Tab never stops on a Table that shows
/// nothing; a search that hides the highlighted row drops the highlight (PerformanceStore.searchText), so the rows come
/// back at the top, under the column header and never behind it. Column widths are ranges that fit the panel at the
/// 900 pt minimum: there (`narrow`) the 상태 column folds into the name cell's second line.
struct PerformanceLoginItemsPanel: View {
    /// One-shot: true from the scan's end until the Table (or, with no row to show, the empty state) spends it.
    @Binding var focusRequest: Bool
    /// Below PerformanceLayout.wideResultsWidth (PerformanceResultsView's `narrow`).
    var narrow = false
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @FocusState private var tableFocused: Bool
    /// The scan's hand-over asked for focus and the Table has not taken it yet (it may be made anew meanwhile).
    @State private var focusPending = false

    var body: some View {
        let store = model.performance
        let sections = store.sections.filter { !$0.items.isEmpty }
        VStack(alignment: .leading, spacing: 0) {
            header(store)
            if sections.isEmpty {
                let empty = PerformanceCopy.loginItemsEmpty(store)
                GlintEmptyState(symbol: empty.symbol, title: empty.text, compact: true)
                    // Nothing to focus: the request is spent here, so a later search that brings rows back never
                    // pulls focus out of the search field.
                    .onChange(of: focusRequest, initial: true) { _, wanted in
                        if wanted { focusRequest = false }
                    }
            } else {
                table(sections, store: store)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.panel, style: .continuous))
        .glintPanel()
        // Crossing the narrow breakpoint makes the Table anew (`.id(narrow)`); keyboard focus moves to the new one.
        .onChange(of: narrow) { _, _ in
            guard tableFocused || focusPending else { return }
            Task { tableFocused = true }
        }
    }

    private func header(_ store: PerformanceStore) -> some View {
        let broken = store.unpickedBrokenItems
        let checked = store.checkedItemCount
        return HStack(alignment: .center, spacing: GlintTheme.Space.m) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                Text(L("로그인 · 백그라운드 항목", "Login and background items")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(L("항목 \(PerformanceCopy.count(store.items.count))개 · 바꿀 수 있음 \(PerformanceCopy.count(store.actionableItemCount))개 · 선택 \(PerformanceCopy.count(checked))개", "\(PerformanceCopy.count(store.items.count)) items · \(PerformanceCopy.count(store.actionableItemCount)) editable · \(PerformanceCopy.count(checked)) selected"))
                    .font(GlintTheme.Typography.callout)
                    .monospacedDigit()
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .contentTransition(.numericText(value: Double(checked)))
                    .animation(PerformanceMotion.count(a.reduceMotion), value: checked)
            }
            Spacer(minLength: GlintTheme.Space.s)
            // Only the broken agents a user can remove and has not already chosen for 제거 (a protected one stays
            // locked, so it is never offered; once every one is chosen there is nothing left to pick).
            if !broken.isEmpty {
                Button {
                    store.selectBrokenItems()
                } label: {
                    Label(L("깨진 항목 선택 \(PerformanceCopy.count(broken.count))개", "Select \(PerformanceCopy.count(broken.count)) broken items"), systemImage: "wrench.adjustable")
                }
                .buttonStyle(GlintInlineButtonStyle())
                .help(L("프로그램이 없거나 빈 설정 파일인 항목을 제거하도록 골라요", "Select items with missing programs or empty configurations for removal"))
            }
        }
        .padding(.horizontal, GlintTheme.Space.xl)
        .padding(.top, GlintTheme.Space.m + GlintTheme.Space.xxs)
        .padding(.bottom, GlintTheme.Space.s)
    }

    private func table(_ sections: [PerformanceStore.Section], store: PerformanceStore) -> some View {
        let highlight = Binding<LoginItem.ID?>(
            get: { store.highlightedItemID },
            set: { id in store.highlight(id.flatMap { store.item(id: $0) }) }
        )
        let helper = model.helper.status
        // Widths are ranges whose ideals fit the narrowest panel of their layout (AppKit makes a table's columns at
        // their ideal widths and then only grows or shrinks them with the panel), so the Table never runs past its
        // panel; the name column takes what the others leave. A narrow window folds the 상태 column into the name
        // cell's second line; in a wide one the state badge gives way first (symbol, then capsule) before it clips.
        return Table(of: LoginItem.self, selection: highlight) {
            TableColumn("") { (item: LoginItem) in
                LoginItemCheckCell(item: item, store: store, helper: helper)
            }
            .width(22)
            if narrow {
                TableColumn(L("이름 · 위치", "Name · Location")) { (item: LoginItem) in
                    nameCell(item, store: store, helper: helper, showsState: true)
                }
                .width(min: 110, ideal: 140)
            } else {
                TableColumn(L("이름 · 위치", "Name · Location")) { (item: LoginItem) in
                    nameCell(item, store: store, helper: helper, showsState: false)
                }
                .width(min: 150, ideal: 150)
                TableColumn(L("상태", "Status")) { (item: LoginItem) in
                    LoginItemStateCell(state: item.state)
                }
                .width(min: 64, ideal: 88, max: 110)
            }
            TableColumn(L("동작", "Action")) { (item: LoginItem) in
                LoginItemActionCell(item: item, store: store, helper: helper)
            }
            .width(84)
        } rows: {
            ForEach(sections) { section in
                Section {
                    ForEach(section.items) { item in
                        TableRow(item)
                    }
                } header: {
                    sectionHeader(section)
                }
            }
        }
        .tableStyle(.inset(alternatesRowBackgrounds: false))
        .scrollContentBackground(.hidden)
        // A new Table when the column set changes: AppKit fits a table's columns to its width when it is made and
        // only by the difference on a resize after that, so the narrow columns are made at the narrow width.
        .id(narrow)
        .focused($tableFocused)
        .onChange(of: focusRequest, initial: true) { _, wanted in
            guard wanted else { return }
            focusRequest = false
            // One runloop hop: the AppKit table must be in the window before it can become first responder.
            focusPending = true
            Task {
                tableFocused = true
                focusPending = false
            }
        }
        // Focus without a highlighted row would show nowhere: Tab (or the scan's hand-over) lands on the first row. A
        // click is left alone: it highlights the row it hits, and a click on empty space picks nothing.
        .onChange(of: tableFocused) { _, focused in
            guard focused, store.highlightedItemID == nil, !Self.isMouseEvent(NSApp.currentEvent) else { return }
            if let first = store.sections.first(where: { !$0.items.isEmpty })?.items.first { store.highlight(first) }
        }
        .onKeyPress(.space) {
            guard let item = store.highlightedItem, store.canSelect(item) else { return .ignored }
            store.toggle(item)
            return .handled
        }
        .contextMenu(forSelectionType: LoginItem.ID.self) { ids in
            if let id = ids.first, let item = store.item(id: id), item.plistURL != nil || item.ownerAppURL != nil {
                Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") {
                    Task { await store.revealInFinder(item) }
                }
            }
        }
    }

    private static func isMouseEvent(_ event: NSEvent?) -> Bool {
        guard let type = event?.type else { return false }
        return [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp].contains(type)
    }

    private func nameCell(_ item: LoginItem, store: PerformanceStore, helper: HelperStatus, showsState: Bool) -> some View {
        let ignored = store.isIgnored(item)
        return LoginItemNameCell(item: item, badges: PerformanceCopy.badges(item, ignored: ignored),
                                 locked: !store.canSelect(item),
                                 lockReason: PerformanceCopy.lockReason(item, ignored: ignored, helper: helper),
                                 highlighted: store.highlightedItemID == item.id, state: showsState ? item.state : nil)
    }

    private func sectionHeader(_ section: PerformanceStore.Section) -> some View {
        let title = PerformanceCopy.kindTitle(section.id)
        let detail = PerformanceCopy.kindDetail(section.id, helperEnabled: model.performance.helperStatus.isEnabled)
        let count = section.checkedCount > 0
            ? L("\(PerformanceCopy.count(section.items.count))개 · 선택 \(PerformanceCopy.count(section.checkedCount))개", "\(PerformanceCopy.count(section.items.count)) · \(PerformanceCopy.count(section.checkedCount)) selected")
            : L("\(PerformanceCopy.count(section.items.count))개", "\(PerformanceCopy.count(section.items.count))")
        return HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
            Image(systemName: PerformanceCopy.kindSymbol(section.id))
                .font(GlintTheme.Typography.glyphInline)
                .foregroundStyle(p.textSecondary)
                .accessibilityHidden(true)
            Text(title)
                .font(GlintTheme.Typography.body.weight(.semibold))
                .foregroundStyle(p.textPrimary)
                .lineLimit(1)
                .layoutPriority(1)
            // The kind's detail only where it fits whole (the narrow window keeps the title and the count; the detail
            // is the header's hover text there).
            ViewThatFits(in: .horizontal) {
                Text(detail)
                    .font(GlintTheme.Typography.caption)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                Color.clear.frame(width: 0, height: 0)
            }
            Spacer(minLength: GlintTheme.Space.s)
            Text(count)
                .font(GlintTheme.Typography.captionNumeral)
                .foregroundStyle(p.textSecondary)
                .fixedSize()
                .contentTransition(.numericText(value: Double(section.checkedCount)))
                .animation(PerformanceMotion.count(a.reduceMotion), value: section.checkedCount)
        }
        .padding(.vertical, GlintTheme.Space.xxs)
        .help(detail)
        // VoiceOver hears the detail in every window, shown or not.
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title), \(detail), \(count)")
        .accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Cells

// Every cell is a view of its own, so it reads the row's `backgroundProminence` (`.increased` on the focused Table's
// accent-filled highlighted row) and hands it to GlintTableInk. That fill is AppKit's own derivation of the asset
// AccentColor (selectedContentBackgroundColor, darker than the asset), not the asset colour, and Increase Contrast does
// not swap it for the palette's IC accent (the asset has no high-contrast variant), so no exact ratio is claimed for
// it: every text role there is full onAccent white, never a dimmed one, and white only gains on a darker fill. With a
// user-chosen system accent (graphite and the like) the fill is the system's, with the system's own ink trade-off. A
// highlighted row of a Table that lost focus (inactive window, focus in the search field or the sidebar) is AppKit's
// grey instead, about #DCDCDC / #464646: there the path line moves up from textTertiary to textSecondary, the
// selected-row rule (DESIGN.md §3.3, §17.4).

/// The checkbox cell: the design system's checkbox look in a real Button. On the accent fill every enabled box gets a
/// 1 pt onAccent ring: a checked box (accentFill + accentEdge) would merge with the fill, and an unchecked dark box
/// (raised fill, controlStroke edge) falls under 3:1 against it. The ring is drawn by the button's own style, inside the
/// control's frame but around the mark, so it never covers the box's own edge or the off box's hover outline, and it
/// presses with the mark (LoginItemCheckEdge). A disabled box (sunken, hairlineStrong) stands off the fill already, gets
/// no ring, and says on hover why it is locked.
///
/// Why not `TriStateCheckbox(accentEdge:)` like the other review tables: its GlintCheckMark strokes the onAccent ring
/// last, on the mark's own edge, so on a focused highlighted row it hides the checked box's accentEdge and the off
/// box's hover outline. This cell moves to it once the design system draws that ring outside the mark (a request is
/// open: ring at Radius.checkbox + 1 in a frame of size + 2, pressing with the mark); until then 성능 keeps the copy.
private struct LoginItemCheckCell: View {
    let item: LoginItem
    let store: PerformanceStore
    let helper: HelperStatus
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.glintPalette) private var p

    private let size = GlintTheme.Size.itemCheckbox

    var body: some View {
        let checked = store.isChecked(item)
        let enabled = store.canSelect(item)
        Button {
            store.toggle(item)
        } label: {
            Color.clear.frame(width: size, height: size)
        }
        .buttonStyle(LoginItemCheckStyle(state: checked ? .on : .off, disabled: !enabled, size: size,
                                         edge: prominence == .increased && enabled ? p.onAccent : nil))
        .disabled(!enabled)
        .focusEffectDisabled()
        .help(enabled ? "" : PerformanceCopy.lockReason(item, ignored: store.isIgnored(item), helper: helper))
        .accessibilityLabel(item.name)
        .accessibilityValue(checked ? L("선택됨", "Selected") : L("선택 안 됨", "Not selected"))
        .accessibilityAddTraits(.isToggle)
    }
}

/// GlintCheckboxStyle's look (hover, focus ring, 0.90 press, state cross-fade) in a frame one ring wider on every side,
/// with the optional onAccent ring in that margin. The frame does not change with the ring, so a row's checkbox never
/// moves when the row is highlighted.
private struct LoginItemCheckStyle: ButtonStyle {
    let state: GlintCheckState
    let disabled: Bool
    let size: CGFloat
    let edge: Color?

    func makeBody(configuration: Configuration) -> some View {
        let outer = size + 2 * LoginItemCheckEdge.width
        ZStack {
            GlintCheckboxStyle(state: state, disabled: disabled, size: size).makeBody(configuration: configuration)
            if let edge {
                LoginItemCheckEdge(color: edge, size: outer, pressed: configuration.isPressed && !disabled)
            }
        }
        .frame(width: outer, height: outer)
    }
}

/// The 1 pt ring around a mark on the accent fill, concentric with it. It shrinks with the mark's press: the same
/// scale (Interaction.pressScaleMark) on the same curve at the same motion time scale the mark reads (the lab's slow
/// motion included), so the two never drift apart. Decorative and never hit-tested.
private struct LoginItemCheckEdge: View {
    static let width: CGFloat = 1
    let color: Color
    let size: CGFloat
    let pressed: Bool
    @Environment(\.glintMotionTimeScale) private var timeScale

    var body: some View {
        RoundedRectangle(cornerRadius: GlintTheme.Radius.checkbox + Self.width, style: .continuous)
            .strokeBorder(color, lineWidth: Self.width)
            .frame(width: size, height: size)
            .scaleEffect(pressed ? GlintTheme.Interaction.pressScaleMark : 1)
            .animation(GlintTheme.Motion.press(timeScale: timeScale), value: pressed)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Name + badges, then the label or the program path (PerformanceCopy.detailLine), head-truncated; with `state` (the
/// 상태 column folded away in a narrow window) the state leads the second line. The name comes first (DESIGN.md
/// §10.5): the badges give way before it shortens (their symbols, then all but the first, then all of them; the hover
/// text and VoiceOver still name every one), and nothing draws past the column. `highlighted`: the row is the
/// Table's highlighted row (the path line follows GlintTableInk's selected-row rule).
private struct LoginItemNameCell: View {
    let item: LoginItem
    let badges: [GlintBadgeSpec]
    let locked: Bool
    let lockReason: String
    let highlighted: Bool
    let state: LoginItemState?
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.glintPalette) private var p

    var body: some View {
        let detail = PerformanceCopy.detailLine(item)
        VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
            ViewThatFits(in: .horizontal) {
                firstLine(badges, symbols: true)
                firstLine(badges, symbols: false)
                firstLine(Array(badges.prefix(1)), symbols: false)
                firstLine([], symbols: false)
            }
            HStack(spacing: GlintTheme.Space.xs) {
                if let state {
                    Text("\(PerformanceCopy.stateTitle(state)) ·")
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(ink(.secondary))
                        .fixedSize()
                }
                Text(detail)
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(ink(.tertiary))
                    .lineLimit(1)
                    .truncationMode(.head)
            }
        }
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .help(([badges.map(\.text).joined(separator: " · ")].filter { !$0.isEmpty } + [PerformanceCopy.help(item)])
            .joined(separator: "\n"))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(([item.name] + badges.map(\.text) + (state.map { [L("상태 ", "Status ") + PerformanceCopy.stateTitle($0)] } ?? [])
            + [detail]).joined(separator: ", "))
        .accessibilityHint(locked ? lockReason : "")
    }

    private func ink(_ role: GlintTableInk.Role) -> Color {
        GlintTableInk.color(role, p, prominence, highlighted: highlighted)
    }

    private func firstLine(_ shown: [GlintBadgeSpec], symbols: Bool) -> some View {
        HStack(spacing: GlintTheme.Space.xs + GlintTheme.Space.xxs) {
            if locked {
                Image(systemName: "lock.fill").font(GlintTheme.Typography.glyphLock).foregroundStyle(ink(.secondary))
                    .accessibilityHidden(true)
            }
            Text(item.name)
                .font(GlintTheme.Typography.body)
                .foregroundStyle(ink(locked ? .secondary : .primary))
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)
            ForEach(shown, id: \.self) { b in
                GlintBadge(text: b.text, symbol: symbols ? b.symbol : nil)
            }
        }
    }
}

/// The 상태 column (wide window): the state badge, its symbol dropped and then its capsule when the column is short,
/// so it never draws past the column. The badge keeps its own sunken capsule, so it reads the same on the accent fill.
private struct LoginItemStateCell: View {
    let state: LoginItemState
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.glintPalette) private var p

    var body: some View {
        let title = PerformanceCopy.stateTitle(state)
        ViewThatFits(in: .horizontal) {
            GlintBadge(text: title, symbol: PerformanceCopy.stateSymbol(state))
            GlintBadge(text: title)
            Text(title)
                .font(GlintTheme.Typography.caption)
                .foregroundStyle(GlintTableInk.color(.secondary, p, prominence))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .clipped()
        .help(title)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L("상태 \(title)", "Status \(title)"))
    }
}

/// A checked row's action: a menu when the item allows more than one, its title when it allows one, "보기만" on a
/// locked row. The menu is a system pop-up button and draws its own bezel on the accent fill.
private struct LoginItemActionCell: View {
    let item: LoginItem
    let store: PerformanceStore
    let helper: HelperStatus
    @Environment(\.backgroundProminence) private var prominence
    @Environment(\.glintPalette) private var p

    var body: some View {
        if let action = store.action(for: item) {
            let actions = item.availableActions
            if actions.count > 1 {
                Picker(L("동작", "Action"), selection: Binding(get: { store.action(for: item) ?? action },
                                                set: { store.setAction(item, $0) })) {
                    ForEach(actions, id: \.self) { choice in
                        Text(PerformanceCopy.actionTitle(choice, kind: item.kind)).tag(choice)
                    }
                }
                .pickerStyle(.menu)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
                .accessibilityLabel(L("\(item.name) 동작", "\(item.name) action"))
            } else {
                Text(PerformanceCopy.actionTitle(action, kind: item.kind))
                    .font(GlintTheme.Typography.body.weight(.semibold))
                    .foregroundStyle(GlintTableInk.color(.primary, p, prominence))
            }
        } else if !store.canSelect(item) {
            Text(L("보기만", "View only"))
                .font(GlintTheme.Typography.caption)
                .foregroundStyle(GlintTableInk.color(.secondary, p, prominence))
                .help(PerformanceCopy.lockReason(item, ignored: store.isIgnored(item), helper: helper))
        }
    }
}
