import GlintCore
import SwiftUI

/// 정리 review (DESIGN.md §4.7, §10.4–10.6, render cleanup-review-*): the selected total as the header numeral, the
/// groups → categories column on the left (row buttons, tri-state checkboxes beside them, groups fold, ↑ / ↓ steps
/// through the categories), and the chosen category's items in the system Table on the right (two-line cells,
/// badges, size and date columns) with the toolbar search, a select menu, a sort menu and Quick Look (Space, ⌘Y,
/// double-click). Finder and the ignore list act on the highlighted rows from the toolbar (CleanupScreen); the way back
/// to the results sits in the toolbar's `.navigation` placement (DESIGN.md §11, as 잡동사니's review), ⌘[ or Esc.
/// Row keys follow Finder: Space and double-click / Return preview (Quick Look), the checkbox column holds the checks.
/// Below `compactWidth` (a 900 pt window) the margins tighten, the table drops its date column and moves the badges to
/// the path line, and the panel header puts its numbers on a second line, so nothing that will be deleted is unreadable.
struct CleanupReviewView: View {
    @Binding var tableSelection: Set<LocationKey>
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The detail column's width (0 until measured: the default window is the regular layout).
    @State private var width: CGFloat = 0

    static let compactWidth: CGFloat = 800

    var body: some View {
        @Bindable var store = model.cleanup
        let selected = ByteCountText.split(store.selectedBytes)
        let compact = width > 0 && width < Self.compactWidth
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .bottom, spacing: GlintTheme.Space.xl) {
                VStack(alignment: .leading, spacing: 6) {
                    GlintEyebrow(ko: L("정리", "Cleanup"), en: "review")
                    Text(L("지울 항목 검토", "Review removals")).font(GlintTheme.Typography.titleLarge).foregroundStyle(p.textPrimary)
                    Text(L("카테고리를 고르고 항목을 확인하세요. 체크한 것만 지워요.", "Choose a category and review items. Only checked items will be removed."))
                        .font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                }
                Spacer(minLength: 0)
                // The tile numeral, as the render (cleanup-review-*): the lists below carry this screen, not its number.
                VStack(alignment: .trailing, spacing: 2) {
                    GlintNumeral(value: selected.value, unit: selected.unit, size: .tile)
                    // The found total is fixed; the selected item count beside it rolls with the numeral above.
                    Text(L("찾은 \(CleanupFormat.bytes(store.totalBytes)) 중 항목 \(CleanupFormat.count(store.selectedCount))개 선택", "\(CleanupFormat.count(store.selectedCount)) items selected from \(CleanupFormat.bytes(store.totalBytes)) found"))
                        .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).monospacedDigit()
                        .contentTransition(.numericText(value: Double(store.selectedCount)))
                }
                .accessibilityElement(children: .combine)
                // Every check, category, group or menu pick rolls the numbers over the 0.18 s the rows and the panel
                // header roll theirs, so the header never lags them (the change is the store's; only this moves).
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: store.selectedBytes)
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: store.selectedCount)
            }
            HStack(alignment: .top, spacing: compact ? GlintTheme.Space.l : GlintTheme.Space.xl) {
                // The column keeps its width (its names are one line); the item panel takes the rest.
                CleanupCategoryColumn()
                    .frame(width: GlintTheme.Size.reviewCategoryColumn)
                CleanupItemPanel(tableSelection: $tableSelection, compact: compact)
            }
            .padding(.top, GlintTheme.Space.xl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, compact ? GlintTheme.Space.xxl : GlintTheme.Space.contentInset)
        .padding(.top, GlintTheme.Space.s)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // Esc goes back to the results wherever the window's focus is (the sidebar keeps it after 모두 검토; an
        // .onExitCommand here only hears Esc from inside this view). Off while the search has text: the shortcut would
        // answer before the field, which clears its search on Esc first.
        .background {
            Button(L("정리 결과로", "Back to Results")) { store.showsReview = false }
                .keyboardShortcut(.cancelAction)
                .disabled(store.isSearching)
                .opacity(0)
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
        .searchable(text: $store.searchText, placement: .toolbar, prompt: Text(L("이름 또는 경로", "Name or path")))
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { store.showsReview = false } label: {
                    Label(L("정리 결과로", "Back to Results"), systemImage: "chevron.left")
                }
                .keyboardShortcut("[", modifiers: .command)
                .help(L("정리 결과로 돌아가요 (⌘[ · Esc)", "Back to cleanup results (⌘[ · Esc)"))
            }
        }
        .onChange(of: store.currentCategoryID) { _, _ in tableSelection = [] }
    }
}

// MARK: - Left column

/// Groups → categories (DESIGN.md §10.4): a ScrollView on a panel. A category row is a row button that shows its
/// items on the right; a group row folds its categories; each checkbox beside them selects or clears the category
/// (or group). With the column focused, ↑ / ↓ step through the listed categories and Space checks the current one.
/// The column's one keyboard stop sits behind the rows, not around them: a focusable ancestor lends its focus to every
/// row button inside it (each would ring), so only the current row draws the ring (§17.4).
struct CleanupCategoryColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// Folded groups (all open at first).
    @State private var collapsed: Set<String> = []
    @FocusState private var focused: Bool
    /// The current row's focus ring shows while the column's focus came from the keyboard (Tab in, ↑ / ↓, Space). A
    /// click focuses the column for ↑ / ↓ without drawing it, as native lists do; the next key press brings it back.
    @State private var keyboardFocus = false
    /// The focus change in flight was a click's (so it does not count as keyboard focus).
    @State private var clickFocusing = false

    var body: some View {
        let store = model.cleanup
        let current = store.currentCategoryID
        let visible = Set(store.visibleRows.map(\.id))
        let groups = store.groupRows.filter { g in g.categories.contains { visible.contains($0.id) } }
        let order = groups.flatMap { g in g.categories.filter { visible.contains($0.id) }.map(\.id) }
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        let rows = group.categories.filter { visible.contains($0.id) }
                        let expanded = !collapsed.contains(group.id)
                        if index > 0 {
                            GlintHairline().padding(.horizontal, 10).padding(.vertical, 6)
                        }
                        groupRow(group, rows: rows, expanded: expanded, current: current, store)
                        if expanded {
                            ForEach(rows) { row in
                                categoryRow(row, current: current, store)
                                    .id(row.id)
                                    .transition(a.reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
                            }
                        }
                    }
                    if store.emptyCategoryCount > 0 {
                        Text(L("찾은 항목이 없는 카테고리 \(store.emptyCategoryCount)개는 숨겼어요", "Hid \(store.emptyCategoryCount) empty categories"))
                            .font(GlintTheme.Typography.caption)
                            .foregroundStyle(p.textTertiary)
                            .padding(.horizontal, 10)
                            .padding(.top, GlintTheme.Space.m)
                    }
                }
                .padding(GlintTheme.Space.m)
                // Folding and the moving highlight animate inside this column only (never the table beside it).
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: collapsed)
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: current)
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .glintScrollFade(height: GlintTheme.Space.xl)
            .background {
                // A shape with a hit area: an empty Color.clear never takes focus.
                Rectangle().fill(Color.clear)
                    .contentShape(Rectangle())
                    .focusable()
                    .focused($focused)
                    .focusEffectDisabled()
                    .onKeyPress(.upArrow) { step(-1, in: order, store) }
                    .onKeyPress(.downArrow) { step(1, in: order, store) }
                    .onKeyPress(.space) {
                        guard let id = store.currentCategoryID else { return .ignored }
                        keyboardFocus = true
                        store.toggleCategory(id)
                        return .handled
                    }
                    .accessibilityHidden(true)
            }
            .onChange(of: focused) { _, isFocused in
                keyboardFocus = isFocused && !clickFocusing
                clickFocusing = false
            }
            .onChange(of: current, initial: true) { _, id in
                // The shown category is always in an open group and in view (results "검토" on a lower group,
                // ↑ / ↓, review remaining); scrolled once the row exists.
                guard let id else { return }
                if let group = store.definition(id)?.group, collapsed.contains(group) { collapsed.remove(group) }
                Task { proxy.scrollTo(id) }
            }
        }
        .glintPanel()
    }

    /// A group row folds its categories (the row button; chevron 0° / 90°, 펼침 / 접힘). Folded, it says how many
    /// categories it holds and takes the selected look while the shown category is inside it.
    private func groupRow(_ group: CleanupStore.GroupRow, rows: [CleanupStore.CategoryRow], expanded: Bool,
                          current: String?, _ store: CleanupStore) -> some View {
        let title = store.title(forGroup: group.id)
        let selectedCount = rows.filter { $0.selection != SelectionState.none }.count
        let subtitle = expanded ? nil : L("카테고리 \(rows.count)개 · \(selectedCount)개 선택", "\(rows.count) categories · \(selectedCount) selected")
        let size = CleanupFormat.bytes(group.totalBytes)
        let state = Self.check(group.selection)
        let isSelected = !expanded && rows.contains { $0.id == current }
        let fold = {
            if expanded { collapsed.insert(group.id) } else { collapsed.remove(group.id) }
        }
        // VoiceOver: show the group's first category without folding anything.
        let showItems = {
            guard let first = rows.first?.id else { return }
            collapsed.remove(group.id)
            store.selectedCategoryID = first
        }
        return ReviewCategoryRow(state: state, symbol: store.symbol(forGroup: group.id), title: title,
                                 subtitle: subtitle, size: size, isGroup: true, isSelected: isSelected,
                                 isExpanded: expanded, onToggle: { store.toggleGroup(group.id) }, onSelect: fold)
            // VoiceOver meets the row's two controls as they are drawn: the row button that folds the group, carrying
            // its 펼침 / 접힘 value, the hint and the "항목 보기" action (on the element VoiceOver lands on, never on a
            // nameless container whose role the hint would become), then the group's checkbox (§9, §17.7).
            // Laid out as drawn, so VoiceOver's cursor frames them where they are: the row, the checkbox at its lead.
            .accessibilityRepresentation {
                ZStack(alignment: .leading) {
                    Button(action: fold) {
                        Text([title, subtitle, size].compactMap { $0 }.joined(separator: ", "))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    .accessibilityValue(expanded ? L("펼침", "Expanded") : L("접힘", "Collapsed"))
                    .accessibilityHint(expanded ? L("카테고리를 접어요", "Collapse category") : L("카테고리를 펼쳐요", "Expand category"))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityAction(named: Text(L("\(title) 항목 보기", "View \(title) items")), showItems)
                    Button(title) { store.toggleGroup(group.id) }
                        .frame(width: GlintTheme.Size.checkbox, height: GlintTheme.Size.checkbox)
                        .padding(.leading, 10)
                        .accessibilityValue(state == .on ? L("선택됨", "Selected") : state == .mixed ? L("일부 선택됨", "Partly selected") : L("선택 안 됨", "Not selected"))
                        .accessibilityAddTraits(.isToggle)
                }
            }
    }

    private func categoryRow(_ row: CleanupStore.CategoryRow, current: String?, _ store: CleanupStore) -> some View {
        let isCurrent = row.id == current
        // The column owns keyboard focus (one stop for the whole list); the row draws its ring when it is the current one.
        return ReviewCategoryRow(state: Self.check(row.selection), symbol: store.symbol(forCategory: row.id),
                                 title: store.title(forCategory: row.id), subtitle: store.subtitle(for: row),
                                 size: CleanupFormat.bytes(row.totalBytes), isSelected: isCurrent, indent: 14,
                                 isFocused: focused && keyboardFocus && isCurrent,
                                 onToggle: { store.toggleCategory(row.id) },
                                 onSelect: {
                                     store.selectedCategoryID = row.id
                                     // ↑ / ↓ carry on from the clicked row, like a list (focus without the ring).
                                     keyboardFocus = false
                                     if !focused {
                                         clickFocusing = true
                                         focused = true
                                     }
                                 })
            .accessibilityAddTraits(isCurrent ? .isSelected : [])
    }

    private func step(_ delta: Int, in order: [String], _ store: CleanupStore) -> KeyPress.Result {
        guard !order.isEmpty else { return .ignored }
        keyboardFocus = true
        let index = store.currentCategoryID.flatMap { order.firstIndex(of: $0) } ?? (delta > 0 ? -1 : order.count)
        store.selectedCategoryID = order[min(max(index + delta, 0), order.count - 1)]
        return .handled
    }

    static func check(_ state: SelectionState) -> GlintCheckState {
        switch state {
        case .none: .off
        case .some: .mixed
        case .all: .on
        }
    }
}

// MARK: - Right panel

/// Panel header (category name, picked of found, the one-line reason, select and sort menus, Quick Look) over the
/// system Table, which keeps the frosted panel under it.
struct CleanupItemPanel: View {
    @Binding var tableSelection: Set<LocationKey>
    /// A narrow panel (900 pt window): the header's numbers take a second line, the table its compact form.
    var compact = false
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The Table's own sort state. Rows arrive already in the store's order (empty = keep it); a click on the size
    /// column header fills it and flips the store to size order, so the menu and the header stay one setting.
    @State private var sortOrder: [KeyPathComparator<CleanupTableRow>] = []

    var body: some View {
        let store = model.cleanup
        VStack(alignment: .leading, spacing: 0) {
            if let id = store.currentCategoryID, let row = store.row(id) {
                header(store, row)
                // The header ends flush on the Table's column band, so the band reads as the panel's own sunken strip.
                GlintHairline()
                // Listed items and their texts are kept by the store per result set; a check rebuilds only its flag.
                let rows = store.tableRows(in: id)
                if rows.isEmpty {
                    emptyState(store, row)
                } else {
                    CleanupReviewTable(items: rows, sections: store.tableSections(in: id), selection: $tableSelection,
                                       sortOrder: $sortOrder, compact: compact) { row in
                        store.toggle(row.item)
                    }
                    .contextMenu(forSelectionType: LocationKey.self) { ids in
                        contextMenu(store, ids)
                    } primaryAction: { ids in
                        quickLook(store, ids)   // double-click previews; it never checks or deletes anything
                    }
                    // Space previews the highlighted rows, as in Finder; the checkbox column keeps the checks.
                    .onKeyPress(.space) {
                        guard !tableSelection.isEmpty else { return .ignored }
                        quickLook(store, tableSelection)
                        return .handled
                    }
                }
            } else {
                GlintEmptyState(symbol: "tray", title: L("검토할 항목이 없어요", "Nothing to review"), detail: L("스캔에서 찾은 항목이 여기에 나와요.", "Scanned items will appear here."))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glintPanel(clipsContent: true)
        .onChange(of: sortOrder) { _, order in
            guard let first = order.first else { return }
            store.sortKey = .size
            store.sortAscending = first.order == .forward
        }
        // The size column shows its arrow whenever the store sorts by size (the recipe builds the comparator the
        // header recognises); any other key clears the table's own sort.
        .onChange(of: store.sortKey, initial: true) { _, key in
            sortOrder = key == .size ? [CleanupReviewTable.sizeComparator(order: store.sortAscending ? .forward : .reverse)] : []
        }
    }

    private func header(_ store: CleanupStore, _ row: CleanupStore.CategoryRow) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                // The category's name is never the part that gives way (§10.5).
                Text(store.title(forCategory: row.id))
                    .font(GlintTheme.Typography.title)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .layoutPriority(1)
                if !compact { numbers(row) }
                Spacer(minLength: GlintTheme.Space.s)
                selectMenu(store, row.id)
                sortMenu(store)
            }
            if compact { numbers(row) }
            HStack(alignment: .top, spacing: GlintTheme.Space.l) {
                Text(store.description(forCategory: row.id))
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button { quickLook(store, tableSelection) } label: {
                    Label(L("훑어보기", "Quick Look"), systemImage: "eye")
                }
                .buttonStyle(GlintInlineButtonStyle())
                .keyboardShortcut("y", modifiers: .command)
                .disabled(store.revealableItems(withIDs: tableSelection).isEmpty)
                .help(L("표에서 고른 줄을 훑어보기 (스페이스 바 · ⌘Y)", "Quick Look for selected rows (Space · ⌘Y)"))
                .accessibilityHint(L("표에서 고른 항목을 미리 봐요. 아무것도 지우지 않아요.", "Preview selected items without removing anything."))
                .fixedSize()
            }
        }
        .padding(.horizontal, GlintTheme.Space.panelPadding)
        .padding(.top, GlintTheme.Space.l)
        .padding(.bottom, GlintTheme.Space.m)
    }

    /// "4.7 GB 중 494 MB · 10개 중 3개": beside the name, or on its own line under it in a narrow panel.
    private func numbers(_ row: CleanupStore.CategoryRow) -> some View {
        Text(L("\(CleanupFormat.bytes(row.totalBytes)) 중 \(CleanupFormat.bytes(row.selectedBytes)) · \(CleanupFormat.count(row.itemCount))개 중 \(CleanupFormat.count(row.selectedCount))개", "\(CleanupFormat.bytes(row.selectedBytes)) of \(CleanupFormat.bytes(row.totalBytes)) · \(CleanupFormat.count(row.selectedCount)) of \(CleanupFormat.count(row.itemCount))"))
            .font(GlintTheme.Typography.body)
            .foregroundStyle(p.textSecondary)
            .monospacedDigit()
            .lineLimit(1)
            .contentTransition(.numericText())
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: row.selectedBytes)
    }

    private func quickLook(_ store: CleanupStore, _ ids: Set<LocationKey>) {
        let items = store.items(withIDs: ids)
        guard !items.isEmpty else { return }
        Task { await store.quickLook(items) }
    }

    private func selectMenu(_ store: CleanupStore, _ category: String) -> some View {
        Menu {
            Button(L("똑똑하게 고르기", "Smart Select")) { store.applySmartSelection(in: category) }
            Button(L("모두 선택", "Select All")) { store.selectAll(true, in: category) }
            Button(L("모두 해제", "Deselect All")) { store.selectAll(false, in: category) }
            Divider()
            Button(L("큰 것부터 5개", "Largest 5")) { store.selectLargest(5, in: category) }
            Button(L("큰 것부터 10개", "Largest 10")) { store.selectLargest(10, in: category) }
        } label: {
            Self.menuLabel(L("선택", "Select"))
        }
        .menuStyle(.button)
        .buttonStyle(GlintInlineButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L("이 카테고리에서 선택", "Select in this category"))
    }

    private func sortMenu(_ store: CleanupStore) -> some View {
        Menu {
            Picker(L("정렬", "Sort"), selection: Binding(get: { store.sortKey }, set: { store.setSort($0); sortOrder = [] })) {
                Text(L("크기순", "By size")).tag(CleanupStore.SortKey.size)
                Text(L("이름순", "By name")).tag(CleanupStore.SortKey.name)
                Text(L("수정일순", "By modification date")).tag(CleanupStore.SortKey.date)
            }
            .pickerStyle(.inline)
            .labelsHidden()
        } label: {
            Self.menuLabel(Self.sortTitle(store.sortKey))
        }
        .menuStyle(.button)
        .buttonStyle(GlintInlineButtonStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(L("정렬", "Sort"))
        .accessibilityValue(Self.sortTitle(store.sortKey))
    }

    /// Header menus wear the inline-button look of the panel's other controls (one control system per header), with
    /// their own chevron so they read as menus whichever way the system draws the indicator.
    static func menuLabel(_ title: String) -> some View {
        HStack(spacing: 4) {
            Text(title)
            Image(systemName: "chevron.down").imageScale(.small).accessibilityHidden(true)
        }
    }

    static func sortTitle(_ key: CleanupStore.SortKey) -> String {
        switch key {
        case .size: L("크기순", "By size")
        case .name: L("이름순", "By name")
        case .date: L("수정일순", "By modification date")
        }
    }

    @ViewBuilder
    private func contextMenu(_ store: CleanupStore, _ ids: Set<LocationKey>) -> some View {
        let items = store.items(withIDs: ids)
        if !items.isEmpty {
            // A snapshot row has no file: no preview and no Finder (only the files of a mixed pick are shown).
            if items.contains(where: store.canReveal) {
                Button(L("훑어보기", "Quick Look"), systemImage: "eye") { Task { await store.quickLook(items) } }
                Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { Task { await store.revealInFinder(items) } }
            }
            Button(L("무시 목록에 추가", "Add to Ignore List"), systemImage: "eye.slash") {
                tableSelection.subtract(ids)
                Task { await store.addToIgnoreList(items) }
            }
            Divider()
            let allChecked = items.allSatisfy(store.isSelected)
            Button(allChecked ? L("선택 해제", "Deselect") : L("선택", "Select"), systemImage: allChecked ? "square" : "checkmark.square") {
                for item in items { store.setSelected(item, !allChecked) }
            }
        }
    }

    @ViewBuilder
    private func emptyState(_ store: CleanupStore, _ row: CleanupStore.CategoryRow) -> some View {
        if store.isSearching {
            let query = store.searchText.trimmingCharacters(in: .whitespacesAndNewlines)
            GlintEmptyState(symbol: "magnifyingglass",
                            // "에" has one form: right after digits or a Latin word as after Hangul.
                            title: L("‘\(query)’에 맞는 항목이 없어요", "Nothing matches “\(query)”"),
                            detail: L("이름이나 경로의 일부로 찾아요.", "Search by name or path."), actionTitle: L("검색어 지우기", "Clear search"), actionSymbol: "xmark.circle",
                            action: { store.searchText = "" })
        } else if row.result?.access == .tccDenied {
            GlintEmptyState(symbol: "lock", title: L("전체 디스크 접근 권한이 필요해요", "Full Disk Access required"),
                            detail: L("권한이 있어야 이 카테고리를 읽을 수 있어요. 켠 다음 다시 스캔하면 보여 드릴게요.", "Allow access and rescan to see this category."),
                            actionTitle: L("시스템 설정 열기", "Open System Settings"), actionSymbol: "gearshape",
                            action: { Task { await store.openFullDiskAccessSettings() } })
        } else if row.result?.access == .posixDenied {
            GlintEmptyState(symbol: "lock", title: L("이 위치를 읽을 권한이 없어요", "No permission to read this location"),
                            detail: L("Glint는 읽을 수 없는 곳의 파일을 건드리지 않아요.", "Glint leaves unreadable locations untouched."))
        } else if row.result?.access == .unreadable {
            GlintEmptyState(symbol: "exclamationmark.triangle", title: L("목록을 읽지 못했어요", "Couldn’t read list"),
                            detail: L("다시 스캔하면 한 번 더 읽어 볼게요.", "Scan again to retry."))
        } else {
            GlintEmptyState(symbol: "checkmark.circle", title: L("남은 항목이 없어요", "Nothing left"))
        }
    }
}

/// One review table row over a JunkItem (DESIGN.md §10.5): name + badge, then the full path truncated at the head.
/// Nonisolated value (the Table sorts it off the main actor); every text is formatted by `make` on the main actor.
/// A tool row (a Time Machine snapshot: no file behind it) is named by its date, shows that date where a size would
/// be (it has no size to show) and its snapshot name on the path line.
nonisolated struct CleanupTableRow: GlintReviewItem {
    let item: JunkItem
    let checked: Bool
    let name: String
    let path: String
    let sizeText: String
    let dateText: String
    let badges: [GlintBadgeSpec]
    let sizeValue: Double
    let isToolRow: Bool

    var id: LocationKey { item.id }
    var locked: Bool { false }
}

extension CleanupTableRow {
    @MainActor
    static func make(_ item: JunkItem, checked: Bool) -> CleanupTableRow {
        let tool = CleanupCopy.isToolRow(item)
        let sizeText = tool ? item.modifiedAt.map(CleanupFormat.shortDate) ?? CleanupFormat.date(nil)
                            : CleanupFormat.bytes(item.allocatedBytes)
        let toolPath = CleanupCopy.loginItemTarget(item) ?? item.candidate.relativeComponents.joined(separator: "/")
        let path = tool ? toolPath : CleanupFormat.path(item.candidate.path)
        return CleanupTableRow(item: item, checked: checked, name: CleanupCopy.itemName(item), path: path,
                               sizeText: sizeText, dateText: CleanupFormat.date(item.modifiedAt),
                               badges: CleanupCopy.badge(for: item).map { [$0] } ?? [],
                               sizeValue: Double(item.allocatedBytes), isToolRow: tool)
    }

    /// The same row with another check (the texts are kept: CleanupStore.tableRows).
    func with(checked: Bool) -> CleanupTableRow {
        CleanupTableRow(item: item, checked: checked, name: name, path: path, sizeText: sizeText, dateText: dateText,
                        badges: badges, sizeValue: sizeValue, isToolRow: isToolRow)
    }
}
