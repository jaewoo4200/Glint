import GlintCore
import SwiftUI

/// 앱 browsing (the main screen): groups on the left, the group's list in the middle, the highlighted app's (or
/// leftover group's) related files on the right. 설치 파일 uses one table across the middle and the right.
/// Toolbar search filters every list; the shell's bar acts on the current list's selection.
///
/// Motion (DESIGN.md §7, §17.6): the columns arrive staggered (group column, list, detail tiles) once per scan
/// (`.glintReveal` with AppsRevealTokens: a sidebar return shows them at rest); another kind of list plays its own
/// entrance the first time it opens; another group or app replaces its content with a short crossfade (the old and the
/// new overlap, nothing animates its layout); counts that follow the selection roll their digits.
///
/// Keyboard: one focus for both lists (`focusedList`). Another group swaps the rows inside the list, which keeps it;
/// another kind of list hands it to the list that replaces it. While the search field has the keys, the bar's ⌘⌫ is
/// off (`isEditingSearch`), so it edits the query.
///
/// Width (§11, the 900 × 600 minimum window): the columns follow the width they really get (`AppsColumnLayout`). Below
/// what three columns need, the group column folds into a menu in the list's header (`appsGroupsInMenu`) and the list
/// narrows a little, so the detail column never starves (it held a cut-off table and label-less buttons at 160 pt).
struct AppsBrowseView: View {
    var onAppAction: (InstalledApp, UninstallMode) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @FocusState private var focusedList: ApplicationsStore.SelectionKind?
    /// The list that takes the keys when it appears (the list that had them was replaced by another kind).
    @State private var listToFocus: ApplicationsStore.SelectionKind?
    /// The toolbar search field has the keys: the store hears it, so the bar's ⌘⌫ leaves the field its own ⌘⌫.
    @FocusState private var searchFocused: Bool
    /// The columns' row width (read, not animated): which columns show and how wide the list is.
    @State private var columnsWidth: CGFloat = 0

    static let groupColumnWidth: CGFloat = 150
    static let listColumnWidth: CGFloat = 270
    /// The grid gap (≥ 20) so a column's e1 shadow never lands on its neighbour (DESIGN.md §6, §17.2).
    static let columnGap: CGFloat = GlintTheme.Space.gridGap

    var body: some View {
        @Bindable var store = model.applications
        let layout = AppsColumnLayout(width: columnsWidth)
        VStack(alignment: .leading, spacing: 0) {
            header(store)
            HStack(alignment: .top, spacing: Self.columnGap) {
                if layout.showsGroupColumn {
                    AppsGroupColumn()
                        .frame(width: Self.groupColumnWidth)
                        .glintReveal(index: 0, token: AppsRevealTokens.results(store))
                }
                // Another kind of list (apps / leftovers / installers) crossfades in place: the old and the new columns
                // overlap in this ZStack instead of sharing the row for the length of the fade.
                ZStack(alignment: .topLeading) {
                    kindColumns(store, listWidth: layout.listWidth)
                        .id(store.selectionKind)
                        .transition(.opacity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .animation(AppsMotion.swap, value: store.selectionKind)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnsWidth = $0 }
            .environment(\.appsGroupsInMenu, !layout.showsGroupColumn)
            .padding(.top, GlintTheme.Space.l)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, GlintTheme.Space.s)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .searchable(text: $store.searchText, placement: .toolbar, prompt: Text(L("이름 또는 개발사", "Name or developer")))
        .searchFocused($searchFocused)
        .onChange(of: searchFocused, initial: true) { _, focused in store.isEditingSearch = focused }
        .onDisappear { store.isEditingSearch = false }
        .onChange(of: store.selectionKind) { old, new in handOffFocus(from: old, to: new) }
        // A checkbox that changes the selection (Force Touch trackpads only; no cost at idle). Keyed on the list's kind
        // too, so switching between apps, leftovers and installers (another barCount, e.g. preselected leftovers) is
        // not felt as a toggle.
        .sensoryFeedback(.alignment, trigger: AppsSelectionTick(kind: store.selectionKind, count: store.barCount)) { old, new in
            old.kind == new.kind && old.count != new.count
        }
    }

    /// Another kind of list is another view: the list that had the keys hands them to the one replacing it (the
    /// installers table takes focus the system way, by a click or Tab).
    private func handOffFocus(from old: ApplicationsStore.SelectionKind, to new: ApplicationsStore.SelectionKind) {
        let hadKeys: Bool = focusedList == old
        listToFocus = hadKeys && new != .installers ? new : nil
    }

    @ViewBuilder private func kindColumns(_ store: ApplicationsStore, listWidth: CGFloat) -> some View {
        // The columns of one kind of list share a token: they enter with the screen, or the first time that kind opens,
        // and are at rest after that; a part swapped inside them (another app, another group) only crossfades.
        let token = AppsRevealTokens.part(store, "kind.\(store.selectionKind)")
        switch store.selectionKind {
        case .apps:
            HStack(alignment: .top, spacing: Self.columnGap) {
                AppsAppListPanel(focus: $focusedList, restoreFocus: $listToFocus)
                    .frame(width: listWidth)
                    .glintReveal(index: AppsRevealTokens.slot(1, later: 0, of: store), token: token)
                AppsSwap(key: store.highlightedAppID ?? "") {
                    if let app = store.highlightedApp {
                        // A Table inside: AppKit hosts it, so a SwiftUI blur would not reach it.
                        AppsResourcePanel(app: app, onAction: onAppAction)
                            .glintReveal(index: AppsRevealTokens.slot(2, later: 1, of: store), token: token, blurs: false)
                    } else {
                        AppsOverviewTiles(firstRevealIndex: AppsRevealTokens.slot(2, later: 1, of: store), token: token)
                    }
                }
            }
        case .leftovers:
            HStack(alignment: .top, spacing: Self.columnGap) {
                AppsLeftoverListPanel(focus: $focusedList, restoreFocus: $listToFocus)
                    .frame(width: listWidth)
                    .glintReveal(index: AppsRevealTokens.slot(1, later: 0, of: store), token: token)
                AppsSwap(key: store.highlightedLeftoverID ?? "") {
                    if let group = store.highlightedLeftover {
                        AppsLeftoverPanel(group: group)
                    } else {
                        leftoverNote(store).glintPanel()
                    }
                }
                .glintReveal(index: AppsRevealTokens.slot(2, later: 1, of: store), token: token, blurs: false)
            }
        case .installers:
            AppsInstallersPanel()
                .glintReveal(index: AppsRevealTokens.slot(1, later: 0, of: store), token: token, blurs: false)
        }
    }

    /// The leftover detail with no group to show. The store highlights the first visible group, so this is: nothing
    /// left, a search that hides every group (nothing on the left to choose, so the search miss, as the list says), or
    /// the moment before a highlight lands.
    @ViewBuilder private func leftoverNote(_ store: ApplicationsStore) -> some View {
        if store.leftovers.isEmpty, store.catalogFailed {
            AppsEmptyNote(L("잔여 파일을 확인하지 못했어요.", "Couldn’t check leftovers."), symbol: "exclamationmark.circle")
        } else if store.leftovers.isEmpty {
            AppsEmptyNote(L("지운 앱이 남긴 파일이 없어요.", "No app leftovers found."), symbol: "checkmark.circle")
        } else if store.visibleLeftovers.isEmpty {
            AppsEmptyNote.searchMiss(store.searchText, L("잔여 파일", "Leftovers"))
        } else {
            AppsEmptyNote(L("왼쪽에서 그룹을 고르면 파일이 보여요.", "Choose a group on the left to see its files."), symbol: "hand.point.left")
        }
    }

    /// Title, the four counts and (after a failed catalog) the failure line on the left; the reclaimable number on the
    /// right. The failure line sits under the counts rather than beside them, so at the 900 pt minimum width the counts
    /// compete only with the fixed-size number; when they still do not fit on one line they wrap after the apps.
    /// After a failed catalog the scan stopped before the unused apps, the leftovers and the installers: the line says
    /// they were not checked, never "0" (which reads as "none found").
    private func header(_ store: ApplicationsStore) -> some View {
        let failed = store.catalogFailed
        let apps = failed ? L("앱 \(AppsCopy.count(store.count(for: .all)))개", "\(AppsCopy.count(store.count(for: .all))) apps")
            : L("앱 \(AppsCopy.count(store.count(for: .all)))개 · 안 쓰는 앱 \(AppsCopy.count(store.unusedApps.count))개", "\(AppsCopy.count(store.count(for: .all))) apps · \(AppsCopy.count(store.unusedApps.count)) unused")
        let files = failed ? L("안 쓰는 앱 · 잔여 파일 · 설치 파일 \(AppsCopy.notChecked)", "Unused apps · Leftovers · Installers \(AppsCopy.notChecked)")
            : L("잔여 파일 \(AppsCopy.count(store.leftovers.count))그룹 · 설치 파일 \(AppsCopy.count(store.installers.count))개", "\(AppsCopy.count(store.leftovers.count)) groups of leftovers · \(AppsCopy.count(store.installers.count)) installers")
        return HStack(alignment: .bottom, spacing: GlintTheme.Space.l) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                GlintEyebrow(ko: Module.applications.plainTitle, en: Module.applications.eyebrowEnglish)
                Text(L("설치된 앱", "Installed apps")).font(GlintTheme.Typography.titleLarge).foregroundStyle(p.textPrimary)
                ViewThatFits(in: .horizontal) {
                    summaryLine(apps + " · " + files)
                    VStack(alignment: .leading, spacing: 2) {
                        summaryLine(apps)
                        summaryLine(files)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(apps + ", " + files)
                if store.failure != nil {
                    // A failure (§8: exclamationmark.circle.fill with dangerText; warning and failure differ by shape),
                    // as the 공간 지도 failure line: the catalog read really failed, though the list still works.
                    Label(L("앱 목록을 끝까지 읽지 못해 스캔을 멈췄어요. 크기와 서명 정보가 빠졌을 수 있고, 안 쓰는 앱 · 잔여 파일 · 설치 파일은 찾지 않았어요.", "Couldn’t read the complete app list. Sizes or signatures may be missing. Unused apps, leftovers and installers were skipped."),
                          systemImage: "exclamationmark.circle.fill")
                        .font(GlintTheme.Typography.caption.weight(.semibold))
                        .foregroundStyle(p.dangerText)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            reclaimable(store)
        }
    }

    private func summaryLine(_ text: String) -> some View {
        Text(text)
            .font(GlintTheme.Typography.body)
            .foregroundStyle(p.textSecondary)
            .monospacedDigit()
            .lineLimit(1)
    }

    /// The screen's one big number: what the module can reclaim (leftovers + installers), the same figure as the
    /// sidebar badge (DESIGN.md §12.2). It rolls when a run changes it. After a failed catalog nobody looked for
    /// either, so no number stands there (the sidebar shows no badge then either: it never shows 0 B).
    @ViewBuilder private func reclaimable(_ store: ApplicationsStore) -> some View {
        let parts = ByteCountText.split(store.reclaimableBytes)
        VStack(alignment: .trailing, spacing: 0) {
            if store.catalogFailed {
                Text(AppsCopy.notChecked)
                    .font(GlintTheme.Typography.title)
                    .foregroundStyle(p.textSecondary)
            } else {
                GlintNumeral(value: parts.value, unit: parts.unit, size: .tile)
            }
            Text(L("정리할 수 있음 · 잔여 파일과 설치 파일", "Reclaimable · Leftovers and installers"))
                .font(GlintTheme.Typography.caption)
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
        }
        .fixedSize()
        .animation(AppsMotion.count(reduceMotion: a.reduceMotion), value: store.reclaimableBytes)
        .accessibilityElement(children: .combine)
    }
}

/// Which browse columns show at a width, and how wide the list is (§11: every control reachable down to the 900 pt
/// minimum window). Three columns while the detail keeps `detailMinimum`; below that the group column folds into a menu
/// in the list's header and the list gives up what the detail needs (down to `narrowestList`), so the detail (the
/// related-files table with its name and size, the header's labelled 초기화 / 삭제, the overview tiles) keeps a usable
/// width. One split whatever the detail shows: the list never changes width under the pointer when an app is chosen.
struct AppsColumnLayout: Equatable {
    var showsGroupColumn: Bool
    var listWidth: CGFloat

    /// What the detail column needs: the related-files table's own minimum width (its fixed columns, 268 pt, plus the
    /// ~90 pt its name column never shrinks below; a 336 pt detail clipped the 수정일 column at the panel's edge,
    /// captured 2026-11-03), and more than a tile's title, caption and number need. At the 900 pt window (a ~606 pt
    /// row) this leaves the list its narrowest.
    static let detailMinimum: CGFloat = 356
    /// The narrowest list (the 900 pt window): every AppListRow fits it, its badge line included, with ~80 pt of name.
    static let narrowestList: CGFloat = 230

    /// `width`: the columns' row (0 = not measured yet: the three columns, as at the default window).
    init(width: CGFloat) {
        let gap = AppsBrowseView.columnGap
        let three = AppsBrowseView.groupColumnWidth + gap + AppsBrowseView.listColumnWidth + gap + Self.detailMinimum
        if width == 0 || width >= three {
            self.init(showsGroupColumn: true, listWidth: AppsBrowseView.listColumnWidth)
        } else {
            let list = min(AppsBrowseView.listColumnWidth, max(Self.narrowestList, width - gap - Self.detailMinimum))
            self.init(showsGroupColumn: false, listWidth: list.rounded(.down))
        }
    }

    init(showsGroupColumn: Bool, listWidth: CGFloat) {
        self.showsGroupColumn = showsGroupColumn
        self.listWidth = listWidth
    }
}

extension EnvironmentValues {
    /// The browse columns are too narrow for the group column: the list's header carries the groups as a menu.
    @Entry var appsGroupsInMenu = false
}

/// The group column as a menu (narrow windows): the current group's title with a chevron in the list's header; the
/// menu holds every row of the column, with its count, in the column's sections.
struct AppsGroupMenu: View {
    var font: Font = GlintTheme.Typography.headline
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    /// Groups the scan never looked for after a failed catalog (their counts read "–").
    static func notCheckedWhenFailed(_ group: AppGroup) -> Bool {
        switch group {
        case .unused, .leftovers, .installers: true
        default: false
        }
    }

    var body: some View {
        @Bindable var store = model.applications
        let current = AppsAppListPanel.title(store.group)
        Menu {
            Picker(L("보기", "View"), selection: $store.group) {
                item(.all, L("전체", "All"), store)
                item(.unused, L("안 쓰는 앱", "Unused apps"), store)
                item(.leftovers, L("잔여 파일", "Leftovers"), store)
                item(.installers, L("설치 파일", "Installers"), store)
                item(.selected, L("선택한 앱", "Selected apps"), store)
            }
            .pickerStyle(.inline)
            .labelsHidden()
            if !store.sourceGroups.isEmpty {
                Section(L("출처별", "By source")) {
                    Picker(L("출처별", "By source"), selection: $store.group) {
                        ForEach(store.sourceGroups, id: \.self) { item(.store($0), AppsCopy.sourceTitle($0), store) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
            if !store.topVendors.isEmpty {
                Section(L("개발사별", "By developer")) {
                    Picker(L("개발사별", "By developer"), selection: $store.group) {
                        ForEach(store.topVendors, id: \.self) { item(.vendor($0), $0, store) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
            }
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(current).font(font).foregroundStyle(p.textPrimary).lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(GlintTheme.Typography.glyphInline)
                    .foregroundStyle(p.textSecondary)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(L("목록 바꾸기", "Switch list"))
        .accessibilityLabel(L("목록", "List"))
        .accessibilityValue(current)
    }

    private func item(_ group: AppGroup, _ title: String, _ store: ApplicationsStore) -> some View {
        let count = store.catalogFailed && Self.notCheckedWhenFailed(group) ? "–" : AppsCopy.count(store.count(for: group))
        return Text("\(title) · \(count)").tag(group)
    }
}

/// The selection as the haptic sees it: a toggle changes `count` within one `kind`.
private struct AppsSelectionTick: Equatable {
    let kind: ApplicationsStore.SelectionKind
    let count: Int
}

/// Content that is replaced, not changed, when `key` changes (another app, another group): the old and the new overlap
/// and crossfade (Motion.quick), so nothing inside them animates its layout (rows, tables, scroll offsets).
private struct AppsSwap<Key: Hashable, Content: View>: View {
    let key: Key
    @ViewBuilder var content: Content

    var body: some View {
        ZStack(alignment: .topLeading) {
            content
                .id(key)
                .transition(.opacity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(AppsMotion.swap, value: key)
    }
}

// MARK: - Group column

/// 전체 · 안 쓰는 앱 · 잔여 파일 · 설치 파일 · 선택한 앱, then 출처별 and 개발사별 with counts (a ScrollView on a
/// panel). Every row is a row button (hover thickens the frost, press darkens it, the current group is accentSoft).
/// "선택한 앱" counts and opens the checked apps (not the checked leftover or installer files, which the bar counts).
/// After a failed catalog the unused, leftover and installer rows show "–": the scan never looked for them.
struct AppsGroupColumn: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.applications
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                row(.all, title: L("전체", "All"), symbol: "square.grid.2x2")
                row(.unused, title: L("안 쓰는 앱", "Unused apps"), symbol: "moon.zzz")
                row(.leftovers, title: L("잔여 파일", "Leftovers"), symbol: "folder.badge.questionmark")
                row(.installers, title: L("설치 파일", "Installers"), symbol: "shippingbox")
                row(.selected, title: L("선택한 앱", "Selected apps"), symbol: "checkmark.circle")
                if !store.sourceGroups.isEmpty {
                    sectionTitle(L("출처별", "By source"))
                    ForEach(store.sourceGroups, id: \.self) { source in
                        row(.store(source), title: AppsCopy.sourceTitle(source), symbol: AppsCopy.sourceSymbol(source))
                    }
                }
                if !store.topVendors.isEmpty {
                    sectionTitle(L("개발사별", "By developer"))
                    ForEach(store.topVendors, id: \.self) { vendor in
                        row(.vendor(vendor), title: vendor, symbol: "building.2")
                    }
                }
            }
            .padding(GlintTheme.Space.s)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .glintPanel()
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(GlintTheme.Typography.eyebrow)
            .foregroundStyle(p.textSecondary)
            .padding(.horizontal, 10)
            .padding(.top, GlintTheme.Space.m)
            .padding(.bottom, 2)
            .accessibilityAddTraits(.isHeader)
    }

    private func row(_ group: AppGroup, title: String, symbol: String) -> some View {
        let store = model.applications
        let isCurrent = store.group == group
        let count = store.count(for: group)
        let checked = !(store.catalogFailed && AppsGroupMenu.notCheckedWhenFailed(group))
        return Button {
            model.applications.group = group
        } label: {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(GlintTheme.Typography.glyphRow)
                    .foregroundStyle(isCurrent ? p.accentText : p.textSecondary)
                    .frame(width: 18)
                Text(title)
                    .font(GlintTheme.Typography.body.weight(isCurrent ? .semibold : .regular))
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 4)
                // 선택한 앱 follows the app checkboxes.
                Text(checked ? AppsCopy.count(count) : "–")
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(isCurrent ? p.textPrimary : p.textSecondary)
                    .appsRollingCount(count, reduceMotion: a.reduceMotion)
            }
            .padding(.horizontal, 10)
            .frame(height: GlintTheme.Space.rowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle(isSelected: isCurrent))
        .animation(AppsMotion.select, value: isCurrent)
        .help(title)   // vendor names truncate in the 150 pt column
        .accessibilityLabel(title)
        .accessibilityValue(checked ? L("\(count)개", "\(count)") : AppsCopy.notChecked)
        .accessibilityAddTraits(isCurrent ? [.isSelected] : [])
    }
}

// MARK: - App list

/// The group's apps as two-line rows: checkbox, icon, name (+ badges), version, size (provisional marked) and last
/// use. Clicking a row shows its related files on the right; the checkbox selects it for the bar's "삭제". Another
/// group swaps the rows inside the panel (AppsSwap), never the panel, so the list keeps the keyboard focus.
struct AppsAppListPanel: View {
    /// The browse screen's list focus (one for both lists) and the focus to take on appearing.
    var focus: FocusState<ApplicationsStore.SelectionKind?>.Binding
    @Binding var restoreFocus: ApplicationsStore.SelectionKind?
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @Environment(\.appsGroupsInMenu) private var groupsInMenu
    @Environment(\.appearsActive) private var appearsActive
    @GlintA11yState private var a
    @State private var keys = AppsListKeys()

    var body: some View {
        @Bindable var store = model.applications
        let rows = store.visibleAppRows
        let keyFocus = keys.showsRing(focus: focus.wrappedValue, list: .apps, windowActive: appearsActive)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
                if groupsInMenu {
                    AppsGroupMenu()
                } else {
                    Text(Self.title(store.group)).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                        .lineLimit(1)
                        .contentTransition(.opacity)
                        .animation(AppsMotion.swap, value: store.group)
                }
                Text(L("\(AppsCopy.count(rows.count))개", "\(AppsCopy.count(rows.count))")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    .monospacedDigit()
                    .appsRollingCount(rows.count, reduceMotion: a.reduceMotion)
                Spacer(minLength: 4)
                AppsSortMenu(selection: $store.sortKey,
                             options: [(AppSortKey.size, L("크기순", "By size")), (.name, L("이름순", "By name")), (.lastUsed, L("오래 안 쓴 순", "Least recently used"))])
            }
            .padding(.leading, GlintTheme.Space.l)
            .padding(.trailing, GlintTheme.Space.m)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            ScrollViewReader { proxy in
                // The focus stop wraps the swap: the rows of another group crossfade in under the same list.
                AppsSwap(key: store.group) {
                    if rows.isEmpty {
                        emptyNote(store)
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(rows) { app in
                                    let highlighted = store.highlightedAppID == app.id
                                    AppListRow(app: app, isHighlighted: highlighted, showsKeyFocus: highlighted && keyFocus,
                                               onActivate: { keys.clicked(focus: focus, list: .apps) })
                                        .id(app.id)
                                }
                            }
                            .padding(.vertical, GlintTheme.Space.xs)
                        }
                        .scrollEdgeEffectStyle(.soft, for: .bottom)
                    }
                }
                .appsListKeyboard(keys: keys, focus: focus, list: .apps, restore: $restoreFocus, store: store, proxy: proxy)
            }
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.panel, style: .continuous))
        .glintPanel()
    }

    static func title(_ group: AppGroup) -> String {
        switch group {
        case .all: L("전체 앱", "All apps")
        case .unused: L("안 쓰는 앱", "Unused apps")
        case .selected: L("선택한 앱", "Selected apps")
        case .leftovers: L("잔여 파일", "Leftovers")
        case .installers: L("설치 파일", "Installers")
        case .store(let source): AppsCopy.sourceTitle(source)
        case .vendor(let vendor): vendor
        }
    }

    @ViewBuilder private func emptyNote(_ store: ApplicationsStore) -> some View {
        if store.isSearching {
            AppsEmptyNote.searchMiss(store.searchText, L("앱", "Apps"))
        } else {
            switch store.group {
            case .unused where store.catalogFailed:
                AppsEmptyNote(L("안 쓰는 앱을 확인하지 못했어요.", "Couldn’t check unused apps."), symbol: "exclamationmark.circle")
            case .unused: AppsEmptyNote(L("\(store.unusedDays)일 넘게 안 쓴 앱이 없어요.", "No apps unused for over \(store.unusedDays) days."), symbol: "checkmark.circle")
            case .selected: AppsEmptyNote(L("아직 고른 앱이 없어요.", "No apps selected yet."), symbol: "tray")
            default: AppsEmptyNote(L("앱이 없어요.", "No apps."), symbol: "tray")
            }
        }
    }
}

/// One app: the whole row is a row button that shows its related files (GlintRowButtonStyle: hover, press, focus ring,
/// highlighted = accentSoft); the checkbox is its own button laid over the row's leading slot, never nested in it.
///
/// Width: the name column takes what the checkbox, icon and size leave (no spacer between them, whose 16 pt the name
/// needs at the narrow window), and the badge line gives way inside it (two badges, one, one without the version, its
/// symbol alone), so the row never grows past the narrowest list (230 pt) and stays aligned with its neighbours.
struct AppListRow: View {
    let app: InstalledApp
    var isHighlighted: Bool
    /// The list has keyboard focus and the keys moved here: the accentEdge ring marks the row the keys act on.
    var showsKeyFocus = false
    /// A click: the list takes keyboard focus, so ↑ ↓ / Space / Delete act from this row on.
    var onActivate: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.applications
        let selectable = store.canSelect(app)
        let size = AppsCopy.appSize(app, catalogFailed: store.catalogFailed)
        let lastUsed = AppsCopy.lastUsed(app)
        let badges = Self.badges(app, store: store)
        Button {
            store.highlight(app)
            onActivate()
        } label: {
            HStack(spacing: 8) {
                Color.clear.frame(width: ReviewItemRow.checkboxColumn, height: GlintTheme.Size.itemCheckbox)
                HStack(spacing: 10) {
                    AppsAppIcon(app: app)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(app.name)
                            .font(GlintTheme.Typography.body.weight(isHighlighted ? .semibold : .regular))
                            .foregroundStyle(p.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        // Version and up to two badges, fewer when the column is narrow (never pushing the size out);
                        // last, the first badge as its symbol alone (its words in the tooltip and the VoiceOver value).
                        ViewThatFits(in: .horizontal) {
                            detailLine(app, badges: Array(badges.prefix(2)), showVersion: true)
                            detailLine(app, badges: Array(badges.prefix(1)), showVersion: true)
                            detailLine(app, badges: Array(badges.prefix(1)), showVersion: false)
                            symbolLine(badges.first)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(size)
                            .font(GlintTheme.Typography.bodyNumeral)
                            .foregroundStyle(app.totalBytesIsProvisional ? p.textSecondary : p.textPrimary)
                            .lineLimit(1)
                        Text(lastUsed)
                            .font(GlintTheme.Typography.captionNumeral)
                            .foregroundStyle(p.textSecondary)
                            .lineLimit(1)
                    }
                    .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: AppsMetrics.listRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle(isSelected: isHighlighted, inset: 6))
        .glintFocusRing(RoundedRectangle(cornerRadius: GlintTheme.Radius.row, style: .continuous).inset(by: 10),
                        isFocused: showsKeyFocus)
        .animation(AppsMotion.select, value: isHighlighted)
        .accessibilityLabel(app.name)
        .accessibilityValue(L("\(size), 마지막 사용 \(lastUsed)\(badges.map { ", \($0.text)" }.joined())", "\(size), last used \(lastUsed)\(badges.map { ", \($0.text)" }.joined())"))
        .accessibilityHint(L("관련 파일 보기", "Related files"))
        .accessibilityAddTraits(isHighlighted ? [.isSelected] : [])
        .overlay(alignment: .leading) {
            TriStateCheckbox(state: store.isChecked(app) ? .on : .off, label: L("\(app.name) 선택", "Select \(app.name)"), disabled: !selectable,
                             size: GlintTheme.Size.itemCheckbox) {
                store.toggle(app)
            }
            .frame(width: ReviewItemRow.checkboxColumn)
            .padding(.leading, 12)
            .accessibilitySortPriority(1)
        }
        .accessibilityElement(children: .contain)
    }

    private func detailLine(_ app: InstalledApp, badges: [GlintBadgeSpec], showVersion: Bool) -> some View {
        HStack(spacing: 4) {
            if showVersion, let version = app.version {
                GlintRowDetailText(text: version, isSelected: isHighlighted, font: GlintTheme.Typography.captionNumeral)
                    .fixedSize()
            }
            ForEach(badges, id: \.self) { b in GlintBadge(text: b.text, symbol: b.symbol) }
        }
    }

    /// The narrowest badge line: the first badge's symbol in its capsule (a badge without a symbol gives way).
    @ViewBuilder private func symbolLine(_ badge: GlintBadgeSpec?) -> some View {
        if let badge, let symbol = badge.symbol {
            GlintBadge(text: "", symbol: symbol).help(badge.text)
        } else {
            Color.clear.frame(width: 0, height: 18)
        }
    }

    /// Row badges in priority order (the row shows two; the panel header shows them all).
    static func badges(_ app: InstalledApp, store: ApplicationsStore) -> [GlintBadgeSpec] {
        var out: [GlintBadgeSpec] = []
        switch app.removability {
        case .glintItself: out.append(GlintBadgeSpec(text: L("Glint 자신", "Glint itself"), symbol: "sparkle"))
        case .system: out.append(GlintBadgeSpec(text: L("시스템", "System"), symbol: "lock.fill"))
        default: break
        }
        if store.isUnused(app) { out.append(GlintBadgeSpec(text: L("안 씀", "Unused"), symbol: "moon.zzz")) }
        if app.removability == .needsAdmin { out.append(GlintBadgeSpec(text: L("관리자 필요", "Admin required"), symbol: "lock.shield")) }
        if app.source == .appStore || app.source == .iOSAppStore { out.append(GlintBadgeSpec(text: "App Store")) }
        return out
    }
}

// MARK: - Leftover list

/// 잔여 파일: one row per owner group (strength badge, file count, size), a tri-state checkbox for its files. The store
/// highlights the first group when the list opens, so the detail never starts empty.
struct AppsLeftoverListPanel: View {
    /// The browse screen's list focus (one for both lists) and the focus to take on appearing.
    var focus: FocusState<ApplicationsStore.SelectionKind?>.Binding
    @Binding var restoreFocus: ApplicationsStore.SelectionKind?
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @Environment(\.appsGroupsInMenu) private var groupsInMenu
    @Environment(\.appearsActive) private var appearsActive
    @GlintA11yState private var a
    @State private var keys = AppsListKeys()

    var body: some View {
        let store = model.applications
        let rows = store.visibleLeftovers
        let keyFocus = keys.showsRing(focus: focus.wrappedValue, list: .leftovers, windowActive: appearsActive)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
                if groupsInMenu {
                    AppsGroupMenu()
                } else {
                    Text(L("잔여 파일", "Leftovers")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                }
                Text(L("\(AppsCopy.count(rows.count))그룹 · \(AppsCopy.bytes(store.leftoversBytes))", "\(AppsCopy.count(rows.count)) groups · \(AppsCopy.bytes(store.leftoversBytes))"))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary).monospacedDigit()
                    .appsRollingCount(rows.count, reduceMotion: a.reduceMotion)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, GlintTheme.Space.l)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            ScrollViewReader { proxy in
                ZStack(alignment: .topLeading) {
                    if rows.isEmpty {
                        if store.isSearching {
                            AppsEmptyNote.searchMiss(store.searchText, L("잔여 파일", "Leftovers"))
                        } else if store.catalogFailed {
                            AppsEmptyNote(L("잔여 파일을 확인하지 못했어요.", "Couldn’t check leftovers."), symbol: "exclamationmark.circle")
                        } else {
                            AppsEmptyNote(L("지운 앱이 남긴 파일이 없어요.", "No app leftovers found."), symbol: "checkmark.circle")
                        }
                    } else {
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(rows) { group in
                                    let highlighted = store.highlightedLeftoverID == group.id
                                    AppsLeftoverRow(group: group, isHighlighted: highlighted,
                                                    showsKeyFocus: highlighted && keyFocus,
                                                    onActivate: { keys.clicked(focus: focus, list: .leftovers) })
                                        .id(group.id)
                                }
                            }
                            .padding(.vertical, GlintTheme.Space.xs)
                        }
                        .scrollEdgeEffectStyle(.soft, for: .bottom)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                // One focus stop whether or not a search left rows, so the keys stay with the list while it filters.
                .appsListKeyboard(keys: keys, focus: focus, list: .leftovers, restore: $restoreFocus, store: store,
                                  proxy: proxy)
            }
            strengthLegend
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.panel, style: .continuous))
        .glintPanel()
    }

    /// What the strength badges mean (the preselection rule is in the detail panel's warning line).
    private var strengthLegend: some View {
        HStack(spacing: GlintTheme.Space.m) {
            Text(L("흔적", "Confidence")).font(GlintTheme.Typography.caption.weight(.semibold))
            ForEach([LeftoverStrength.strong, .medium, .weak], id: \.self) { strength in
                Label(AppsCopy.strengthTitle(strength), systemImage: AppsStrengthBadge.symbol(strength))
                    .labelStyle(.titleAndIcon)
                    .font(GlintTheme.Typography.caption)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(p.textSecondary)
        .lineLimit(1)
        .padding(.horizontal, GlintTheme.Space.l)
        .padding(.vertical, GlintTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .top) { GlintHairline() }
        .help(L("흔적: 주인 앱이 이 Mac에서 사라졌다고 확신하는 정도", "Confidence that the original app is gone"))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("흔적 강함, 보통, 약함: 주인 앱이 사라졌다고 확신하는 정도", "Strong, medium or weak confidence that the app is gone"))
    }
}

/// One leftover group: a row button that shows its files, the tri-state checkbox laid over its leading slot.
struct AppsLeftoverRow: View {
    let group: LeftoverGroup
    var isHighlighted: Bool
    var showsKeyFocus = false
    var onActivate: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.applications
        let counts = store.leftoverCheckCounts(group)
        let state: GlintCheckState = counts.checked == 0 ? .off : counts.checked == counts.selectable ? .on : .mixed
        Button {
            store.highlight(group)
            onActivate()
        } label: {
            HStack(spacing: 8) {
                Color.clear.frame(width: ReviewItemRow.checkboxColumn, height: GlintTheme.Size.itemCheckbox)
                HStack(spacing: 10) {
                    GlintIconWell(symbol: "folder.badge.questionmark", size: GlintTheme.Size.iconWellRow, tint: p.textSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(group.displayName)
                            .font(GlintTheme.Typography.body.weight(isHighlighted ? .semibold : .regular))
                            .foregroundStyle(p.textPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        HStack(spacing: 4) {
                            AppsStrengthBadge(strength: group.strength)
                            GlintRowDetailText(text: L("파일 \(AppsCopy.count(group.resources.count))개", "\(AppsCopy.count(group.resources.count)) files"), isSelected: isHighlighted,
                                               font: GlintTheme.Typography.captionNumeral)
                        }
                    }
                    // The name column takes what the well and the size leave, as in the app list (AppListRow).
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Text(AppsCopy.bytes(group.totalBytes))
                        .font(GlintTheme.Typography.bodyNumeral)
                        .foregroundStyle(p.textPrimary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 12)
            .frame(height: AppsMetrics.listRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle(isSelected: isHighlighted, inset: 6))
        .glintFocusRing(RoundedRectangle(cornerRadius: GlintTheme.Radius.row, style: .continuous).inset(by: 10),
                        isFocused: showsKeyFocus)
        .animation(AppsMotion.select, value: isHighlighted)
        .accessibilityLabel(group.displayName)
        .accessibilityValue(L("\(AppsCopy.bytes(group.totalBytes)), 흔적 \(AppsCopy.strengthTitle(group.strength)), 파일 \(group.resources.count)개", "\(AppsCopy.bytes(group.totalBytes)), confidence \(AppsCopy.strengthTitle(group.strength)), \(group.resources.count) files"))
        .accessibilityHint(L("파일 보기", "View files"))
        .accessibilityAddTraits(isHighlighted ? [.isSelected] : [])
        .overlay(alignment: .leading) {
            TriStateCheckbox(state: state, label: L("\(group.displayName) 선택", "Select \(group.displayName)"), disabled: counts.selectable == 0,
                             size: GlintTheme.Size.itemCheckbox) {
                store.toggle(leftover: group)
            }
            .frame(width: ReviewItemRow.checkboxColumn)
            .padding(.leading, 12)
            .accessibilitySortPriority(1)
        }
        .accessibilityElement(children: .contain)
    }
}

/// 강함 / 보통 / 약함: the shape (full, half, empty circle) and the word carry the level, never colour.
struct AppsStrengthBadge: View {
    let strength: LeftoverStrength

    static func symbol(_ strength: LeftoverStrength) -> String {
        switch strength {
        case .strong: "circle.fill"
        case .medium: "circle.lefthalf.filled"
        case .weak: "circle.dashed"
        }
    }

    var body: some View {
        GlintBadge(text: AppsCopy.strengthTitle(strength), symbol: Self.symbol(strength))
            .accessibilityLabel(L("흔적 \(AppsCopy.strengthTitle(strength))", "Confidence \(AppsCopy.strengthTitle(strength))"))
    }
}

// MARK: - Overview tiles (no app highlighted)

/// The right column before an app is chosen: what the scan found, as three tiles that open their group, and (when the
/// window is tall enough) the projection of the current selection on the disk. The tiles grow to the column's height
/// (up to the 176 pt tile), so the column ends at the panels' baseline instead of leaving bare sky under it.
struct AppsOverviewTiles: View {
    /// The reveal slot of the first tile (the list column before it takes the earlier ones) and the token the tiles
    /// enter with (their list kind's).
    var firstRevealIndex = 0
    var token: String
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    /// Room for a tile's halo (14 pt outset) and its e1 shadow inside the short window's scroll view, cancelled
    /// outside it: a scroll view clips its content, and the halos stopped at a straight edge (§17.2). Never wider
    /// than the column gap, so the scroll view does not reach over the list beside it.
    static let haloRoom = (horizontal: AppsBrowseView.columnGap, vertical: GlintTheme.Space.l)

    var body: some View {
        let store = model.applications
        // Tall window: tiles + projection + hint; then tiles + hint; then the tiles alone at their minimum (the hint
        // gives way and the tiles' inner gap tightens, so the 900 × 652 window's column ends at the list's baseline
        // without scrolling); a shorter window scrolls the tiles.
        ViewThatFits(in: .vertical) {
            column(store, projection: true)
            column(store, projection: false)
            column(store, projection: false, compact: true)
            ScrollView {
                column(store, projection: false)
                    .padding(.horizontal, Self.haloRoom.horizontal)
                    .padding(.vertical, Self.haloRoom.vertical)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            // Out over the sides and the top, where the first tiles rest; the bottom stays on the panels' baseline,
            // where the scrolled tiles pass out of view (not 16 pt under it, in the bar's reserve).
            .padding(.horizontal, -Self.haloRoom.horizontal)
            .padding(.top, -Self.haloRoom.vertical)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// `compact`: no hint under the tiles, and the tiles' gap above their number at its least.
    @ViewBuilder private func column(_ store: ApplicationsStore, projection: Bool, compact: Bool = false) -> some View {
        let regenerable = store.leftovers.reduce(0) { $0 + $1.regenerableBytes }
        let i = firstRevealIndex
        // After a failed catalog the scan never looked for any of the three: "확인 못 함", never "0 B · 앱 0개".
        let failed = store.catalogFailed
        let notChecked = L("스캔이 멈춰 찾지 않았어요", "Scan stopped before checking")
        VStack(alignment: .leading, spacing: GlintTheme.Space.gridGap) {
            tile(id: "unused", group: .unused, symbol: "moon.zzz", title: L("안 쓰는 앱", "Unused apps"), bytes: failed ? nil : store.unusedBytes,
                 detail: failed ? notChecked : L("앱 \(AppsCopy.count(store.unusedApps.count))개 · \(store.unusedDays)일 넘게 안 씀", "\(AppsCopy.count(store.unusedApps.count)) apps · Unused for over \(store.unusedDays) days"),
                 caption: L("직접 골라 주세요", "Choose manually"), compact: compact)
                .glintReveal(index: i, token: token)
            tile(id: "leftovers", group: .leftovers, symbol: "folder.badge.questionmark", title: L("잔여 파일", "Leftovers"),
                 bytes: failed ? nil : store.leftoversBytes,
                 detail: failed ? notChecked
                     : L("\(AppsCopy.count(store.leftovers.count))그룹 · 다시 만들어지는 파일 \(AppsCopy.bytes(regenerable))", "\(AppsCopy.count(store.leftovers.count)) groups · \(AppsCopy.bytes(regenerable)) regenerable"),
                 caption: L("캐시 · 로그만 미리 골라요", "Only caches and logs preselected"), compact: compact)
                .glintReveal(index: i + 1, token: token)
            tile(id: "installers", group: .installers, symbol: "shippingbox", title: L("설치 파일", "Installers"),
                 bytes: failed ? nil : store.installersBytes,
                 detail: failed ? notChecked : L("파일 \(AppsCopy.count(store.installers.count))개 · 다운로드 · 데스크탑", "\(AppsCopy.count(store.installers.count)) files · Downloads · Desktop"),
                 caption: L("자동으로 고르지 않아요", "Nothing preselected"), compact: compact)
                .glintReveal(index: i + 2, token: token)
            if projection, let usage = model.startupDisk?.usage {
                // Moving to the Trash alone frees nothing, so the title says when the space appears. Stacked: the
                // panel's one-line header needs ~520 pt, this column is ~456 pt at the default window. Its own token:
                // the volume may be read after the tiles entered, and the panel then enters on its own, at once.
                GlintProjectionPanel(usedGB: Self.gb(usage.used), selectedGB: Self.gb(store.barBytes), freeGB: Self.gb(usage.free),
                                     purgeableGB: Self.gb(usage.purgeable), title: L("휴지통을 비우면", "After emptying Trash"), stacked: true)
                    .glintReveal(index: GlintRevealLedger.hasPlayed(token) ? 0 : i + 3,
                                 token: AppsRevealTokens.part(store, "projection"))
            }
            if !compact {
                HStack(spacing: 6) {
                    Image(systemName: "hand.point.left").font(GlintTheme.Typography.glyphInline)
                    Text(L("목록에서 앱을 고르면 관련 파일이 여기 보여요.", "Select an app to see its related files here."))
                }
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
                .padding(.leading, GlintTheme.Space.xs)
                .glintReveal(index: i + 4, token: token)
            }
        }
    }

    static func gb(_ bytes: ByteCount) -> Double { Double(bytes) / 1_000_000_000 }

    /// Well, title over caption (one line each), and "보기 ›" when `hint`.
    private func tileHeading(symbol: String, title: String, caption: String, hint: Bool) -> some View {
        HStack(alignment: .center, spacing: 10) {
            GlintIconWell(symbol: symbol, size: GlintTheme.Size.iconWellRow)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary).lineLimit(1)
                Text(caption).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            if hint { GlintTileReviewHint(title: L("보기", "View")) }
        }
    }

    /// `bytes` nil: the scan never looked (a failed catalog), and the tile says so instead of a number.
    private func tile(id: String, group: AppGroup, symbol: String, title: String, bytes: ByteCount?, detail: String,
                      caption: String, compact: Bool) -> some View {
        let parts = ByteCountText.split(bytes ?? 0)
        return Button {
            model.applications.group = group
        } label: {
            VStack(alignment: .leading, spacing: 0) {
                // "보기 ›" only while the title and caption keep their one line beside it.
                ViewThatFits(in: .horizontal) {
                    tileHeading(symbol: symbol, title: title, caption: caption, hint: true)
                    tileHeading(symbol: symbol, title: title, caption: caption, hint: false)
                }
                // The gap grows with the tile (up to its 176 pt); `compact` lets the tile reach its 122 pt minimum.
                Spacer(minLength: compact ? 2 : GlintTheme.Space.s)
                if bytes == nil {
                    Text(AppsCopy.notChecked)
                        .font(GlintTheme.Typography.title)
                        .foregroundStyle(p.textSecondary)
                } else {
                    GlintNumeral(value: parts.value, unit: parts.unit, size: .tile)
                }
                Text(detail)
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .monospacedDigit()
                    .lineLimit(1)
                    .padding(.top, 1)
            }
            .padding(AppsMetrics.tilePadding)
            .frame(maxWidth: .infinity, minHeight: AppsMetrics.tileMinHeight, maxHeight: AppsMetrics.tileMaxHeight,
                   alignment: .topLeading)
            .contentShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.tile, style: .continuous))
        }
        // The whole tile is the button: lift, lit rim, sheen and "보기 ›" nudge on hover, dip on press, focus ring.
        .buttonStyle(GlintTileButtonStyle(focusID: "tile.\(id)"))
        .animation(AppsMotion.count(reduceMotion: a.reduceMotion), value: bytes)
        .accessibilityLabel(bytes == nil ? "\(title) \(AppsCopy.notChecked)" : "\(title) \(parts.value) \(parts.unit)")
        .accessibilityValue(detail)
        .accessibilityHint(L("\(title) 목록 보기", "View \(title)"))
    }
}
