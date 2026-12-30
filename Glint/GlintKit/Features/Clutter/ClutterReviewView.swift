import AppKit
import GlintCore
import SwiftUI

/// One row of the large / old review table (system `Table` via `GlintReviewTable`).
nonisolated struct ClutterRow: GlintReviewItem {
    let file: ClutterFile
    nonisolated var name: String
    nonisolated var path: String
    nonisolated var sizeText: String
    nonisolated var sizeValue: Double
    nonisolated var dateText: String
    nonisolated var dateValue: Date
    nonisolated var checked: Bool
    nonisolated var locked: Bool
    nonisolated var badges: [GlintBadgeSpec]
    /// The checkbox's tooltip on a locked row (the last copy of a duplicate group, an iCloud file).
    nonisolated var lockedReason: String?
    nonisolated var id: LocationKey { file.id }
}

/// Sort choices of the panel header menu; the size column header sorts the same table.
nonisolated enum ClutterSort: String, CaseIterable, Identifiable {
    case size, date, name
    var id: String { rawValue }

    var title: String {
        switch self {
        case .size: L("크기순", "By size")
        case .date: L("오래된 순", "Oldest first")
        case .name: L("이름순", "By name")
        }
    }

    @MainActor var comparator: KeyPathComparator<ClutterRow> {
        switch self {
        case .size: Self.sizeComparator
        case .date: KeyPathComparator(\ClutterRow.dateValue, order: .forward)
        case .name: KeyPathComparator(\ClutterRow.name, comparator: .localizedStandard)
        }
    }

    /// The comparator the table's "크기" header shows its indicator for (`GlintReviewTable(sizeKey:)` sorts on this key path).
    static var sizeComparator: KeyPathComparator<ClutterRow> { KeyPathComparator(\ClutterRow.sizeValue, order: .reverse) }

    init(_ order: [KeyPathComparator<ClutterRow>]) {
        let key = order.first?.keyPath
        if key == \ClutterRow.dateValue { self = .date } else if key == \ClutterRow.name { self = .name } else { self = .size }
    }
}


/// 잡동사니 results: the header with the selected size as the hero number, five tiles that act as tabs (large / old /
/// duplicates / similar images / downloads), the tab's review panel, and (when the column has room for it) the "휴지통을 비우면" projection that
/// ties the selection to the disk. Nothing is preselected; the bar (drawn by the shell) moves the selection to the
/// Trash after the confirm sheet.
///
/// Motion (§7, §17.6): the tiles, the panel and the projection reveal with the 35 ms stagger, once per scan
/// (`ClutterRevealToken.results`); a tab switch cross-fades the panel and the current-tile edge; every count that
/// follows the selection rolls (`.numericText()`, scoped to the number, off under Reduce Motion). Hover, press and
/// focus live in the design-system button styles. Haptics (Force Touch trackpads): a tab switch, and a selection that
/// changes by more than one file at once.
struct ClutterReviewView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @State private var highlighted: Set<LocationKey> = []
    @State private var sortOrder: [KeyPathComparator<ClutterRow>] = [ClutterSort.size.comparator]
    /// The height the detail column offers the screen's content (never the content's own height, which an empty
    /// state or the projection could grow) and the measured header, for the projection's room check.
    @State private var columnHeight: CGFloat = 0
    @State private var headerHeight: CGFloat = ClutterLayout.reviewHeaderHeight
    /// Width of the row of tab tiles: a narrow row (the 900 pt window) sets the tiles compact.
    @State private var tilesWidth: CGFloat = 0
    /// The last checkbox click in the table (a plain box, so noting a click redraws nothing).
    @State private var checkboxClick = ClutterCheckboxClick()
    /// The toolbar search field has the keys: the store hears it, so the bar's ⌘⌫ leaves the field its own ⌘⌫.
    @FocusState private var searchFocused: Bool

    /// Tab switch: the panel and the current-tile edge cross-fade (Reduce Motion: instant).
    private var switchAnimation: Animation? { a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick) }
    /// A count that follows the selection rolls to its new value (Reduce Motion: replaced).
    private var rollAnimation: Animation? { a.reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.quick) }

    var body: some View {
        @Bindable var store = model.clutter
        let token = ClutterRevealToken.results(store.result)
        VStack(alignment: .leading, spacing: 0) {
            header(store)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { headerHeight = $0 }
            HStack(spacing: GlintTheme.Space.gridGap) {
                let compact = Self.compactTiles(rowWidth: tilesWidth)
                ForEach(Array(ClutterStore.Tab.allCases.enumerated()), id: \.element) { index, tab in
                    ClutterTabTile(tab: tab, compact: compact)
                        .glintReveal(index: index, token: token)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { tilesWidth = $0 }
            .accessibilityElement(children: .contain)
            .accessibilityLabel(L("목록 종류", "List type"))
            .animation(switchAnimation, value: store.tab)
            // Ignoring files changes the tile numerals; they roll.
            .animation(rollAnimation, value: store.result?.files.count)
            .sensoryFeedback(.alignment, trigger: store.tab)
            .padding(.top, GlintTheme.Space.xl)
            ZStack {
                Group {
                    switch store.tab {
                    case .large, .old, .downloads: filePanel(store)
                    case .duplicates:
                        ClutterDuplicatesPanel(highlighted: $highlighted, reveal: reveal, ignore: ignore, quickLook: quickLook)
                    case .similar:
                        ClutterSimilarPanel(highlighted: $highlighted, reveal: reveal, ignore: ignore, quickLook: quickLook)
                    }
                }
                .id(store.tab)
                .transition(.opacity)
            }
            .animation(switchAnimation, value: store.tab)
            .frame(maxHeight: .infinity)
            // The large / old tabs hold a system Table, which AppKit draws: a SwiftUI blur would not reach it.
            .glintReveal(index: ClutterStore.Tab.allCases.count, token: token, blurs: false)
            .padding(.top, GlintTheme.Space.xl)
            if let usage = model.startupDisk?.usage,
               Self.showsProjection(columnHeight: columnHeight, headerHeight: headerHeight,
                                    longestList: Self.longestList(store)) {
                // Moving to the Trash frees nothing yet: the projection says what emptying it would give. Purgeable
                // space is its own segment, so the bar adds up to the sidebar footer's disk.
                GlintProjectionPanel(usedGB: Self.gb(usage.used), selectedGB: Self.gb(store.selectedBytes),
                                     freeGB: Self.gb(usage.free), purgeableGB: Self.gb(usage.purgeable),
                                     title: L("휴지통을 비우면", "After emptying Trash"))
                    .glintReveal(index: ClutterStore.Tab.allCases.count + 1, token: token)
                    .padding(.top, GlintTheme.Space.gridGap)
            }
        }
        // The column takes the height the detail offers, whatever its content asks: the panel absorbs a shortage (its
        // list scrolls, its empty state yields), so a short window never pushes the screen, the sidebar and the bar
        // out of the window. Measured here, the room check reads that offer, not a column its own content grew.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { columnHeight = $0 }
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, GlintTheme.Space.m)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .searchable(text: $store.searchText, placement: .toolbar, prompt: L("이름 또는 경로", "Name or path"))
        .searchFocused($searchFocused)
        .onChange(of: searchFocused, initial: true) { _, focused in store.isEditingSearch = focused }
        .onChange(of: store.tab) { highlighted = [] }
        // The downloads list opens in the store's order (largest first unless `downloadOrder` says oldest); the other
        // tabs open largest first. The menu and the size header then change it as they do elsewhere.
        .onChange(of: store.tab) { _, tab in sortOrder = [Self.comparator(for: tab, store: store)] }
        .onChange(of: store.downloadOrder) { _, _ in
            if store.tab == .downloads { sortOrder = [Self.comparator(for: .downloads, store: store)] }
        }
        // A selection that moves by more than one file at once (복사본 선택, 모든 복사본 선택, the header box,
        // 선택 해제, a context-menu pick of several rows); single checks stay silent. Read live: a finished run or a
        // new scan also changes the count.
        .sensoryFeedback(.alignment, trigger: store.selectedCount) { old, new in
            abs(new - old) > 1 && store.phase == .results
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button { store.startOver() } label: { Label(L("처음으로", "Start Over"), systemImage: "chevron.left") }
                    .help(L("처음 화면으로 돌아가요. 아무것도 지우지 않아요.", "Return to the start without deleting anything."))
            }
        }
        // Row actions go through the shell's module slot so they sit left of [기록][설정] (ModuleToolbar.swift).
        .onChange(of: highlighted, initial: true) { _, rows in
            model.setToolbarActions([
                ModuleToolbarAction(title: L("Finder에서 보기", "Show in Finder"), symbol: "folder", isEnabled: !rows.isEmpty) { reveal(highlightedFiles(store)) },
                ModuleToolbarAction(title: L("무시 목록에 추가", "Add to Ignore List"), symbol: "eye.slash", isEnabled: !rows.isEmpty) { ignore(highlightedFiles(store)) },
            ], for: .clutter)
        }
        .onDisappear {
            model.setToolbarActions([], for: .clutter)
            store.isEditingSearch = false
        }
    }

    static func gb(_ bytes: ByteCount) -> Double { Double(bytes) / 1e9 }

    /// The table order a tab opens with: the downloads tab follows the store's `downloadOrder`, the rest size.
    static func comparator(for tab: ClutterStore.Tab, store: ClutterStore) -> KeyPathComparator<ClutterRow> {
        tab == .downloads && store.downloadOrder == .oldest ? ClutterSort.date.comparator : ClutterSort.size.comparator
    }

    /// The "휴지통을 비우면" projection takes the review's spare height, never the list's: it shows when the panel keeps
    /// room for the longest list (up to five rows) below it, so a short list's empty panel turns into data and a long
    /// list keeps its rows until the window is tall enough for both. Judged on the longest of the three lists, so a tab
    /// switch never moves it. `columnHeight`: the height the detail offers the column (not the column's own height, so
    /// an empty state can never grow the column into a projection it then has no room for). `headerHeight`: the
    /// header as measured (the estimate until it is).
    static func showsProjection(columnHeight: CGFloat, headerHeight: CGFloat = ClutterLayout.reviewHeaderHeight,
                                longestList: Int) -> Bool {
        let header = headerHeight + GlintTheme.Space.xl
        let tiles = ClutterLayout.tabTileHeight + GlintTheme.Space.xl
        let projection = GlintTheme.Space.gridGap + ClutterLayout.projectionHeight
        let panelChrome = ClutterLayout.panelHeaderHeight + ReviewTableHeader.height
        let needed = panelChrome + CGFloat(min(longestList, 5)) * GlintTheme.Space.itemRowHeight
        return columnHeight - header - tiles - projection >= needed
    }

    /// Rows of the longest list: large or old files, the duplicates' group headers plus members (counted from the
    /// groups' own keys, so a render never resolves a member to its file), or the similar groups at their band and
    /// card's height in rows.
    static func longestList(_ store: ClutterStore) -> Int {
        max(store.count(for: .large), store.count(for: .old), store.count(for: .downloads),
            store.duplicateGroups.count + store.duplicateMemberCount,
            store.similarGroups.count * ClutterLayout.similarGroupRows)
    }

    // MARK: Header

    /// Title and the safety line on the left; the selected size as the hero number on the right (number first, as in
    /// 정리's review), with what the review lists under it ("목록", not "찾은": the sidebar badge's found total leaves the
    /// Downloads items out, so the word stays distinct from it). The iCloud note is a caption under the safety line.
    private func header(_ store: ClutterStore) -> some View {
        HStack(alignment: .bottom, spacing: GlintTheme.Space.xl) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                GlintEyebrow(ko: store.lastScanFocused ? L("잡동사니 · 빠른 검사", "Clutter · Quick scan") : L("잡동사니", "Clutter"), en: "review")
                HStack {
                    Text(L("살펴볼 파일", "Files to review"))
                        .font(GlintTheme.Typography.titleLarge)
                        .foregroundStyle(p.textPrimary)
                    if !store.session.slowFolders.isEmpty || store.session.reused > 0 {
                        ClutterTimings(session: store.session)
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "hand.raised.fill").font(GlintTheme.Typography.caption.weight(.semibold))
                        .foregroundStyle(p.warningText)
                        .accessibilityHidden(true)
                    Text(L("\(ClutterCopy.safety). 필요 없는 것만 직접 골라 주세요.", "\(ClutterCopy.safety). Select only what you no longer need."))
                }
                .font(GlintTheme.Typography.body)
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
                .padding(.top, 2)
                if store.lastError != nil {
                    Label(ClutterCopy.ignoreListNotice, systemImage: "exclamationmark.triangle")
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.warningText)
                        .lineLimit(1)
                        .help(L("설정의 무시 목록에서 목록을 다시 만들 수 있어요.", "Rebuild the list in Settings › Ignore List."))
                }
                if store.refusedCloudCount > 0 {
                    Label(L("iCloud 파일 \(store.refusedCloudCount.formatted())개는 보기만 할 수 있어 뺐어요", "Excluded \(store.refusedCloudCount.formatted()) view-only iCloud files"), systemImage: "icloud")
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                        .help(L("iCloud에 동기화되는 파일을 지우면 모든 기기에서 지워져요. 그래서 이 목록에 넣지 않아요.", "Removing an iCloud-synced file deletes it on every device. These files are excluded."))
                }
            }
            Spacer(minLength: 0)
            headerTotals(store)
        }
    }

    /// The header's right side: the selected size as the hero number, over what the review lists.
    private func headerTotals(_ store: ClutterStore) -> some View {
        let selected = ByteCountText.split(store.selectedBytes)
        return VStack(alignment: .trailing, spacing: 0) {
            GlintNumeral(value: selected.value, unit: selected.unit, size: .hero, dimmed: store.selectedCount == 0)
            Text(L("목록 \(ClutterCopy.bytes(store.listedBytes)) 중 선택", "Selected from \(ClutterCopy.bytes(store.listedBytes))"))
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .monospacedDigit()
                .contentTransition(.numericText())
        }
        .accessibilityElement(children: .combine)
        // Every check, copy pick or bar action rolls the numeral (the change is the store's; only this moves).
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: store.selectedBytes)
    }

    // MARK: Tabs

    /// Below this tile width the tiles are compact (`compactTiles(rowWidth:)`).
    static func compactTiles(rowWidth: CGFloat) -> Bool {
        rowWidth > 0 && tileWidth(rowWidth: rowWidth) < ClutterLayout.tabTileCompactWidth
    }

    static func tileWidth(rowWidth: CGFloat) -> CGFloat {
        let tiles = CGFloat(ClutterStore.Tab.allCases.count)
        return (rowWidth - (tiles - 1) * GlintTheme.Space.gridGap) / tiles
    }

    /// A tile's content width: a compact tile keeps the smaller inset, so the longest title still fits whole.
    static func tileInnerWidth(rowWidth: CGFloat) -> CGFloat {
        let inset = compactTiles(rowWidth: rowWidth) ? ClutterLayout.tabTileCompactInset : GlintTheme.Space.l
        return tileWidth(rowWidth: rowWidth) - 2 * inset
    }

    // MARK: Large / old panel

    private func filePanel(_ store: ClutterStore) -> some View {
        let tab = store.tab
        let rows = store.visibleFiles(tab).map { row($0, tab: tab, store: store) }
        return VStack(alignment: .leading, spacing: 0) {
            filePanelHeader(store, tab: tab)
            ZStack {
                if rows.isEmpty {
                    ClutterEmptyStates.fitting(emptyState(store, tab: tab))
                        .transition(.opacity)
                } else {
                    GlintReviewTable(items: rows, selection: $highlighted, sortOrder: $sortOrder,
                                     dateTitle: Self.dateTitle(tab), lockMark: Self.tableLockMark,
                                     sizeKey: \ClutterRow.sizeValue) { row in
                        checkboxClick.note(row.id)
                        store.toggle(row.file)
                    }
                    // Double-click / Return checks the rows (or unchecks them when all are checked). A double-click on
                    // a checkbox has already toggled it once per click, so the row action skips that echo.
                    .contextMenu(forSelectionType: LocationKey.self) { ids in
                        rowMenu(store.visibleFiles(tab).filter { ids.contains($0.id) }, store: store)
                    } primaryAction: { ids in
                        guard !checkboxClick.isEcho(of: ids) else { return }
                        toggleChecks(store.visibleFiles(tab).filter { ids.contains($0.id) }, store: store)
                    }
                    // Space: Quick Look, as in Finder.
                    .onKeyPress(.space) {
                        let files = highlightedFiles(store)
                        guard !files.isEmpty else { return .ignored }
                        quickLook(files)
                        return .handled
                    }
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                    .transition(.opacity)
                }
            }
            .animation(switchAnimation, value: rows.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.panel, style: .continuous))
        .glintPanel()
    }

    /// The panel's header band: title and summary, the reason line (two lines when the panel is narrow, never cut),
    /// the type and order menus, and on the downloads tab the age chips under it.
    @ViewBuilder
    private func filePanelHeader(_ store: ClutterStore, tab: ClutterStore.Tab) -> some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(ClutterCopy.kindTitle(Self.kind(of: tab)))
                        .font(GlintTheme.Typography.headline)
                        .foregroundStyle(p.textPrimary)
                    Text(panelSummary(store, tab: tab))
                        .font(GlintTheme.Typography.bodyNumeral)
                        .foregroundStyle(p.textSecondary)
                        .contentTransition(.numericText())
                        .animation(rollAnimation, value: store.selectedCount(in: tab))
                }
                Text(panelReason(store, tab: tab)).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    .lineLimit(ClutterLayout.panelReasonLines)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            filePanelMenus(store, tab: tab)
        }
        .padding(.horizontal, GlintTheme.Space.xl)
        .padding(.top, GlintTheme.Space.l)
        .padding(.bottom, tab == .downloads ? GlintTheme.Space.s : ClutterLayout.panelHeaderBottom)
        if tab == .downloads {
            // The chips take the panel's whole width (not the column beside the pickers): with "미완료" they need
            // about 410 pt, which the 900 pt window's panel (about 576 pt inside) has.
            ClutterAgeChips()
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, GlintTheme.Space.xl)
                .padding(.bottom, ClutterLayout.panelHeaderBottom)
        }
    }

    private func panelSummary(_ store: ClutterStore, tab: ClutterStore.Tab) -> String {
        let total = ClutterCopy.bytes(store.bytes(for: tab))
        let count = store.count(for: tab)
        let selCount = store.selectedCount(in: tab)
        let noun = tab == .downloads ? L("항목", "Items") : L("파일", "Files")
        return selCount > 0
            ? L("\(total) 중 \(ClutterCopy.bytes(store.selectedBytes(in: tab))) · \(count.formatted())개 중 \(selCount.formatted())개", "\(ClutterCopy.bytes(store.selectedBytes(in: tab))) of \(total) · \(selCount.formatted()) of \(count.formatted())")
            : L("\(total) · \(noun) \(count.formatted())개", "\(total) · \(noun) \(count.formatted())")
    }

    private func panelReason(_ store: ClutterStore, tab: ClutterStore.Tab) -> String {
        switch tab {
        case .downloads where store.incompleteOnly: ClutterCopy.incompleteReason
        case .large: L("\(ClutterCopy.threshold(mb: store.largeThresholdMB)) 이상인 파일이에요. 고른 파일만 휴지통으로 옮기고, 휴지통에서 되돌릴 수 있어요.", "Files of \(ClutterCopy.threshold(mb: store.largeThresholdMB)) or more. Only selected files move to Trash. You can restore them.")
        case .downloads: L("\(ClutterCopy.downloadsSubtitle)이에요. 크기와 받은 날을 보고 필요 없는 것만 골라 주세요.", "\(ClutterCopy.downloadsSubtitle). Review sizes and dates before selecting unneeded files.")
        default: L("\(ClutterCopy.months(store.oldMonths)) 이상 생성·수정·접근 기록이 없는 파일이에요. 아직 필요한지 확인하고 골라 주세요.", "Files with no creation, edit or access for at least \(ClutterCopy.months(store.oldMonths)). Review before selecting.")
        }
    }

    @ViewBuilder
    private func filePanelMenus(_ store: ClutterStore, tab: ClutterStore.Tab) -> some View {
        Picker(L("파일 종류", "File type"), selection: Binding(get: { store.fileType }, set: { store.fileType = $0 })) {
            ForEach(ClutterStore.FileType.allCases) { Text($0.title).tag($0) }
        }.pickerStyle(.menu).labelsHidden().fixedSize()
        if tab == .downloads {
            // Two orders the store knows (largest, longest held); the size header still sorts the table.
            @Bindable var store = store
            Picker(L("정렬", "Sort"), selection: $store.downloadOrder) {
                ForEach(ClutterStore.DownloadOrder.allCases) { Text(ClutterCopy.orderTitle($0)).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        } else {
            Picker(L("정렬", "Sort"), selection: Binding(get: { ClutterSort(sortOrder) }, set: { sortOrder = [$0.comparator] })) {
                ForEach(ClutterSort.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .fixedSize()
        }
    }

    /// An empty tab says why (§12.1): a search that matched nothing offers to clear it; a list the scan found empty
    /// has nothing left to do (a check, §8) and says where the criteria live. Shown through
    /// `ClutterEmptyStates.fitting`, so it yields height in a short window.
    private func emptyState(_ store: ClutterStore, tab: ClutterStore.Tab) -> GlintEmptyState {
        if store.isSearching {
            return ClutterEmptyStates.searchMiss(store.searchText) { model.clutter.searchText = "" }
        } else if tab == .downloads, store.incompleteOnly, store.downloads(olderThan: store.downloadAge).isEmpty {
            return GlintEmptyState(symbol: "checkmark.circle", title: L("덜 받은 항목이 없어요", "No incomplete downloads"),
                                   detail: L("브라우저가 받다 만 파일이 \(ClutterCopy.downloadsPlace)에 없어요.", "No incomplete downloads in \(ClutterCopy.downloadsPlace)."),
                                   actionTitle: L("모두 보기", "Show All"), actionSymbol: "xmark.circle") {
                model.clutter.incompleteOnly = false
            }
        } else if store.fileType != .all {
            return GlintEmptyState(symbol: "line.3.horizontal.decrease", title: L("조건에 맞는 \(store.fileType.title)이 없어요", "No matching \(store.fileType.title)"),
                                   detail: L("종류·날짜 조건을 바꾸면 다른 항목을 볼 수 있어요.", "Change the type or date filters to see other items."), actionTitle: L("모든 종류 보기", "Show all types"), actionSymbol: "xmark.circle") {
                model.clutter.fileType = .all
            }
        } else if tab == .downloads, let age = store.downloadAge {
            return GlintEmptyState(symbol: "calendar", title: L("\(ClutterCopy.ageChip(age)) 넘게 지난 항목이 없어요", "Nothing older than \(ClutterCopy.ageChip(age))"),
                                   detail: L("더 최근에 받은 항목만 있어요.", "Only newer downloads found."), actionTitle: L("모두 보기", "Show All"), actionSymbol: "xmark.circle") {
                model.clutter.downloadAge = nil
            }
        } else if tab == .downloads {
            return GlintEmptyState(symbol: "checkmark.circle", title: L("다운로드 폴더가 비어 있어요", "Downloads is empty"),
                                   detail: L("\(ClutterCopy.downloadsPlace)에 받은 항목이 없어요.", "Nothing downloaded on \(ClutterCopy.downloadsPlace)."))
        } else {
            return GlintEmptyState(symbol: "checkmark.circle",
                                   title: tab == .large ? L("\(ClutterCopy.threshold(mb: store.largeThresholdMB)) 이상인 파일이 없어요", "No files of \(ClutterCopy.threshold(mb: store.largeThresholdMB)) or more")
                                                        : L("\(ClutterCopy.months(store.oldMonths)) 이상 생성·수정·접근 기록이 없는 파일이 없어요", "No files without activity for \(ClutterCopy.months(store.oldMonths)) or longer"),
                                   detail: L("찾는 기준은 처음 화면에서 바꿀 수 있어요.", "Change criteria on the start screen."))
        }
    }

    /// Right-click menu of the review rows (large / old table and the duplicates list).
    @ViewBuilder
    private func rowMenu(_ files: [ClutterFile], store: ClutterStore) -> some View {
        if !files.isEmpty {
            Button(L("훑어보기", "Quick Look"), systemImage: "eye") { quickLook(files) }
            Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { reveal(files) }
            Button(L("무시 목록에 추가", "Add to Ignore List"), systemImage: "eye.slash") { ignore(files) }
            Divider()
            let allChecked = files.allSatisfy(store.isSelected)
            Button(allChecked ? L("선택 해제", "Deselect") : L("선택", "Select"), systemImage: allChecked ? "square" : "checkmark.square") {
                toggleChecks(files, store: store)
            }
        }
    }

    private func row(_ f: ClutterFile, tab: ClutterStore.Tab, store: ClutterStore) -> ClutterRow {
        let checked = store.isSelected(f)
        let arriving = store.isArriving(f)
        let lastCopy = !checked && !arriving && !store.canSelect(f)
        let cloud = f.candidate.cloud != .local
        var badges: [GlintBadgeSpec] = []
        if let download = f.download {
            // How far the browser got and which one; a row it may still be writing says so with its lock.
            badges.append(GlintBadgeSpec(text: ClutterCopy.incompleteBadge(download),
                                         symbol: arriving ? "hourglass" : ClutterCopy.kindSymbol(.incompleteDownload)))
        }
        if tab != .large, f.kinds.contains(.large) { badges.append(GlintBadgeSpec(text: L("큰 파일", "Large files"))) }
        if tab != .old, f.kinds.contains(.old) { badges.append(GlintBadgeSpec(text: L("오래된 파일", "Old files"))) }
        if f.duplicateGroup != nil {
            // The table has no "복사본 선택", so its keeper is a duplicate like the rest until the keeper rule pins it.
            badges.append(ClutterCopy.pinBadge(keeper: false, lastCopy: lastCopy) ?? GlintBadgeSpec(text: L("중복", "Duplicates"), symbol: "doc.on.doc"))
        }
        if cloud { badges.append(GlintBadgeSpec(text: "iCloud", symbol: "icloud")) }
        if ClutterCopy.isInTrash(f.candidate) { badges.append(GlintBadgeSpec(text: L("휴지통에 있음", "In Trash"), symbol: "trash")) }
        if tab == .downloads, let folder = ClutterCopy.folderBadge(f) { badges.insert(folder, at: 0) }
        // The downloads tab tells when an item arrived ("12일 전 받음", birth time; the modification date when the
        // scan had none) and sorts "오래된 순" on it; the other tabs show the modification date.
        let downloads = tab == .downloads
        let date = downloads ? ClutterStore.addedDate(f) : f.modifiedAt
        return ClutterRow(file: f, name: f.candidate.name, path: ClutterCopy.displayPath(f.candidate),
                          sizeText: ClutterCopy.bytes(f.candidate.allocatedBytes),
                          sizeValue: Double(f.candidate.allocatedBytes),
                          dateText: downloads ? ClutterCopy.received(days: store.daysSinceAdded(f)) : ClutterCopy.date(f.modifiedAt),
                          dateValue: date,
                          checked: checked, locked: lastCopy || cloud || arriving, badges: badges,
                          lockedReason: ClutterCopy.lockedReason(lastCopy: lastCopy, cloud: cloud, arriving: arriving))
    }

    /// The table's date column: the downloads tab dates each item by when it arrived ("받은 날", what its cells say:
    /// "12일 전 받음"), the other tabs by the modification date.
    static func dateTitle(_ tab: ClutterStore.Tab) -> String { tab == .downloads ? L("받은 날", "Downloaded") : L("수정일", "Modified") }

    /// A locked row's lock sits in its disabled checkbox (the name column keeps its room for the long file names).
    static let tableLockMark: GlintReviewLockMark = .inCheckbox

    /// The kind a tab lists (its symbol and title).
    static func kind(of tab: ClutterStore.Tab) -> ClutterKind {
        switch tab {
        case .large: .large
        case .old: .old
        case .duplicates: .duplicate
        case .similar: .similarImage
        case .downloads: .download
        }
    }

    // MARK: Actions

    private func highlightedFiles(_ store: ClutterStore) -> [ClutterFile] {
        store.visibleFiles(store.tab).filter { highlighted.contains($0.id) }
    }

    /// Checks every file, or unchecks them all when every one is already checked (the keeper rule still applies).
    private func toggleChecks(_ files: [ClutterFile], store: ClutterStore) {
        guard !files.isEmpty else { return }
        let allChecked = files.allSatisfy(store.isSelected)
        for f in files { store.setSelected(f, !allChecked) }
    }

    private func reveal(_ files: [ClutterFile]) {
        Task { await model.clutter.revealInFinder(files) }
    }

    private func quickLook(_ files: [ClutterFile]) {
        Task { await model.clutter.quickLook(files) }
    }

    private func ignore(_ files: [ClutterFile]) {
        Task {
            if await model.clutter.ignore(files) {
                highlighted.subtract(files.map(\.id))
                await model.ignoreList.load()
            }
        }
    }
}

/// The table's last checkbox click: a double-click on a row's checkbox reaches the table's double-click action too,
/// which must not toggle that row a third time. Not observed (nothing draws from it).
private final class ClutterCheckboxClick {
    private var id: LocationKey?
    private var at = Date.distantPast

    func note(_ id: LocationKey) {
        self.id = id
        at = Date()
    }

    /// The row action for exactly the row whose checkbox was clicked within the double-click interval, and only when
    /// the action comes from that mouse double-click: Return on the highlighted row right after a click on its
    /// checkbox is the user's own action and always runs.
    func isEcho(of ids: Set<LocationKey>) -> Bool {
        guard let event = NSApp.currentEvent, event.type == .leftMouseDown || event.type == .leftMouseUp,
              event.clickCount >= 2 else { return false }
        return ids.count == 1 && ids.first == id && Date().timeIntervalSince(at) <= NSEvent.doubleClickInterval
    }
}

/// The empty states the 잡동사니 panels share (the tabs' own "nothing found" lines stay with each panel).
enum ClutterEmptyStates {
    /// An empty state that yields height to its panel instead of setting it, and keeps its way forward as long as
    /// anything fits: the full state (well, title, detail, the action) when the panel has room for it; else the compact
    /// one stacked with its action; else one line (symbol, title, action: the 900 × 600 window's downloads panel under
    /// its age chips); else symbol and title only. Never taller than the panel offers, so a short window clips the
    /// last one's padding rather than pushing the screen, the sidebar and the bar out of the window. The design
    /// system's empty state sets its height (its outer padding sits outside its flexible frame) and its compact form
    /// drops the action; requested. "검색어 지우기" matters most in the 900 pt window, where the toolbar search folds
    /// into a button.
    static func fitting(_ state: GlintEmptyState) -> some View {
        let hasAction = state.actionTitle != nil && state.action != nil
        return ViewThatFits(in: .vertical) {
            state
            if hasAction {
                ClutterCompactEmptyState(state: state)
                ClutterCompactEmptyState(state: state, inline: true)
            }
            GlintEmptyState(symbol: state.symbol, title: state.title, compact: true)
        }
        .frame(minHeight: 0, maxHeight: .infinity)
        .clipped()
    }

    /// A search that matched nothing: a magnifier (§8), what was searched (trimmed, with the particle that fits it),
    /// and the one way forward, worded as 정리's review words it.
    static func searchMiss(_ query: String, clear: @escaping () -> Void) -> GlintEmptyState {
        GlintEmptyState(symbol: "magnifyingglass", title: ClutterCopy.searchMissTitle(query),
                        detail: L("이름이나 경로의 일부로 찾아요.", "Search by name or path."), actionTitle: L("검색어 지우기", "Clear search"), actionSymbol: "xmark.circle",
                        action: clear)
    }
}

/// `GlintEmptyState(compact: true)` with its way forward kept: symbol, title, then the action in the inline button
/// style; `inline`, all three on one line for a panel that has no height for the stack (the module's copy until the
/// design system's compact state can carry its action; requested).
private struct ClutterCompactEmptyState: View {
    let state: GlintEmptyState
    var inline = false
    @Environment(\.glintPalette) private var p

    var body: some View {
        let layout = inline ? AnyLayout(HStackLayout(spacing: GlintTheme.Space.m))
                            : AnyLayout(VStackLayout(spacing: GlintTheme.Space.s))
        layout {
            Image(systemName: state.symbol)
                .font(inline ? GlintTheme.Typography.glyphRow : GlintTheme.Typography.glyphEmpty)
                .foregroundStyle(p.textSecondary)
                .accessibilityHidden(true)
            Text(state.title).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                .multilineTextAlignment(.center)
                .lineLimit(inline ? 1 : nil)
                .truncationMode(.middle)
            if let title = state.actionTitle, let action = state.action {
                Button(action: action) {
                    if let symbol = state.actionSymbol { Label(title, systemImage: symbol) } else { Text(title) }
                }
                .buttonStyle(GlintInlineButtonStyle())
                .fixedSize()
            }
        }
        .padding(.horizontal, GlintTheme.Space.l)
        .padding(.vertical, inline ? GlintTheme.Space.xs : GlintTheme.Space.s)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
