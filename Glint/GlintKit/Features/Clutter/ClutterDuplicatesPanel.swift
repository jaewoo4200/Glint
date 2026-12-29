import AppKit
import GlintCore
import SwiftUI

/// Duplicates tab: the review header band (`ReviewTableHeader`, whose box selects every copy on screen or clears
/// them), then one section per group (a pinned header with copies · size each · reclaimable and "복사본 선택") and its
/// members as `ReviewItemRow`s. The first (oldest) member is the keeper ("유지", the copy "복사본 선택" leaves); the last
/// unselected member of a group cannot be selected (`ClutterStore.canSelect`), so every group always keeps one copy,
/// and that copy reads "남겨 둘 사본" here as in the other tabs (`ClutterCopy.pinBadge`). Groups come largest
/// reclaimable first, which is what the header's "크기" indicator says.
///
/// Rows are row buttons (`onSelect`, GlintRowButtonStyle): hover thickens the frost, a click highlights the row for the
/// toolbar's Finder / ignore actions (⌘-click adds or removes one, ⇧-click extends the range), and every row and its
/// checkbox stay reachable with the keyboard. The checkbox beside each row is its own button. Every column (the
/// header's titles, the group name, the hairlines between members) lines up through `ReviewItemRow`'s geometry.
struct ClutterDuplicatesPanel: View {
    @Binding var highlighted: Set<LocationKey>
    var reveal: ([ClutterFile]) -> Void
    var ignore: ([ClutterFile]) -> Void
    var quickLook: ([ClutterFile]) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The row a ⇧-click extends from.
    @State private var anchor: LocationKey?

    private var rollAnimation: Animation? { a.reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.quick) }

    var body: some View {
        let store = model.clutter
        let groups = store.visibleDuplicateGroups
        let order = groups.flatMap(\.files)
        VStack(alignment: .leading, spacing: 0) {
            header(store)
                .padding(.horizontal, GlintTheme.Space.xl)
                .padding(.top, GlintTheme.Space.l)
                .padding(.bottom, ClutterLayout.panelHeaderBottom)
            ZStack {
                if groups.isEmpty {
                    ClutterEmptyStates.fitting(emptyState(store)).transition(.opacity)
                } else {
                    VStack(spacing: 0) {
                        ReviewTableHeader(state: Self.headerState(store)) {
                            if store.allDuplicateCopiesSelected { store.clearDuplicateSelection() } else { store.selectAllDuplicateCopies() }
                        }
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                                ForEach(groups) { group in
                                    Section {
                                        ForEach(store.files(in: group)) { file in
                                            member(file, in: group, order: order, store: store)
                                            GlintHairline(leadingInset: ReviewItemRow.nameLeading)
                                        }
                                    } header: {
                                        groupHeader(group, store: store)
                                    }
                                }
                            }
                        }
                        .contentMargins(.bottom, GlintTheme.Space.s, for: .scrollContent)
                        .scrollEdgeEffectStyle(.soft, for: .bottom)
                        // Space: Quick Look of the highlighted rows, as in Finder and the other tabs.
                        .onKeyPress(.space) {
                            let files = highlightedFiles(store)
                            guard !files.isEmpty else { return .ignored }
                            quickLook(files)
                            return .handled
                        }
                    }
                    .transition(.opacity)
                }
            }
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: groups.isEmpty)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: GlintTheme.Radius.panel, style: .continuous))
        .glintPanel()
    }

    /// The header box over the groups on screen: on when every group has all its copies selected (the most the keeper
    /// rule allows), off when none of their files is, mixed otherwise. Pressing it selects every copy, or clears the
    /// groups when they are all selected already.
    static func headerState(_ store: ClutterStore) -> GlintCheckState {
        let files = store.visibleFiles(.duplicates)
        if !files.contains(where: store.isSelected) { return .off }
        return store.allDuplicateCopiesSelected ? .on : .mixed
    }

    private func header(_ store: ClutterStore) -> some View {
        let selCount = store.selectedCount(in: .duplicates)
        let reclaim = ClutterCopy.bytes(store.bytes(for: .duplicates))
        let summary = selCount > 0
            ? L("회수 가능 \(reclaim) · \(ClutterCopy.bytes(store.selectedBytes(in: .duplicates))) 선택", "\(reclaim) reclaimable · \(ClutterCopy.bytes(store.selectedBytes(in: .duplicates))) selected")
            : L("회수 가능 \(reclaim) · 그룹 \(store.count(for: .duplicates).formatted())개", "\(reclaim) reclaimable · \(store.count(for: .duplicates).formatted()) groups")
        return HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(L("중복", "Duplicates")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    Text(summary)
                        .font(GlintTheme.Typography.bodyNumeral)
                        .foregroundStyle(p.textSecondary)
                        .contentTransition(.numericText())
                        .animation(rollAnimation, value: selCount)
                }
                Text(L("내용이 똑같은 파일이에요. 사본을 하나 이상 남겨요. 행의 메뉴에서 보관할 사본을 지정할 수 있어요.", "These files have identical contents. Keep at least one copy. Choose it from the row menu."))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Button {
                store.selectAllDuplicateCopies()
            } label: {
                Label(L("모든 복사본 선택", "Select all copies"), systemImage: "checkmark.circle")
            }
            .buttonStyle(GlintInlineButtonStyle())
            .disabled(store.duplicateGroups.isEmpty || store.allDuplicateCopiesSelected)
            .accessibilityHint(L("그룹마다 보관할 사본은 남기고 나머지 복사본을 모두 골라요", "Select all extra copies while keeping one per group"))
        }
    }

    /// Pinned while its members scroll under it: an opaque sunken band (the review header's band, carrying the group's
    /// name, its numbers and "복사본 선택", which `GlintSectionBand(title:)` has no room for), so rows never show
    /// through. The glyph spans the members' checkbox and icon columns, so the name sits over their names.
    private func groupHeader(_ group: DuplicateGroup, store: ClutterStore) -> some View {
        let name = group.files.first.flatMap(store.file)?.candidate.name ?? ""
        return HStack(spacing: ReviewItemRow.columnSpacing) {
            Image(systemName: "doc.on.doc")
                .font(GlintTheme.Typography.glyphWell)
                .foregroundStyle(p.textSecondary)
                .frame(width: ClutterLayout.groupGlyphColumn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name)
                    .font(GlintTheme.Typography.body.weight(.semibold))
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(L("\(group.files.count)개 복사본 · 각 \(ClutterCopy.bytes(group.bytesEach)) · 회수 가능 \(ClutterCopy.bytes(group.reclaimableBytes))", "\(group.files.count) copies · \(ClutterCopy.bytes(group.bytesEach)) each · \(ClutterCopy.bytes(group.reclaimableBytes)) reclaimable"))
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
            }
            Spacer(minLength: 8)
            Button(L("복사본 선택", "Select copies")) { store.selectDuplicateCopies(in: group) }
                .buttonStyle(GlintInlineButtonStyle())
                .disabled(store.copiesSelected(in: group))
                .accessibilityLabel(L("\(name) 복사본 선택", "Select \(name) copies"))
                .accessibilityHint(L("보관할 사본을 남기고 나머지를 골라요. 행의 메뉴에서 보관할 사본을 바꿀 수 있어요.", "Select extras and keep one copy. Change which to keep in the row menu."))
        }
        .padding(.leading, ReviewItemRow.inset)
        .padding(.trailing, GlintTheme.Space.xl)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .background(p.sunken)
        .overlay(alignment: .top) { GlintHairline() }
        .overlay(alignment: .bottom) { GlintHairline() }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isHeader)
    }

    private func member(_ file: ClutterFile, in group: DuplicateGroup, order: [LocationKey], store: ClutterStore) -> some View {
        let checked = store.isSelected(file)
        let keeper = group.files.first == file.id
        let lastCopy = !checked && !store.canSelect(file)
        var badges: [GlintBadge] = []
        if let pin = ClutterCopy.pinBadge(keeper: keeper, lastCopy: lastCopy) {
            badges.append(GlintBadge(text: pin.text, symbol: pin.symbol))
        }
        if file.kinds.contains(.large) { badges.append(GlintBadge(text: L("큰 파일", "Large files"))) }
        if file.kinds.contains(.old) { badges.append(GlintBadge(text: L("오래된 파일", "Old files"))) }
        if file.candidate.cloud != .local { badges.append(GlintBadge(text: "iCloud", symbol: "icloud")) }
        if ClutterCopy.isInTrash(file.candidate) { badges.append(GlintBadge(text: L("휴지통에 있음", "In Trash"), symbol: "trash")) }
        let isHighlighted = highlighted.contains(file.id)
        return ReviewItemRow(checked: checked, symbol: Self.symbol(for: file.candidate.name), name: file.candidate.name,
                             path: ClutterCopy.displayPath(file.candidate),
                             size: ClutterCopy.bytes(file.candidate.allocatedBytes),
                             date: ClutterCopy.date(file.modifiedAt), badges: badges, locked: lastCopy,
                             // The checkbox's tooltip, as the large / old Table's cells give it (only while locked).
                             lockedReason: ClutterCopy.lastCopyReason,
                             isSelected: isHighlighted,
                             onToggle: { store.toggle(file) },
                             onSelect: { select(file, order: order) })
            .accessibilityAddTraits(isHighlighted ? [.isSelected] : [])
            .contextMenu {
                // The highlighted rows when this row is one of them, else this row alone (as in Finder).
                let targets = isHighlighted ? highlightedFiles(store) : [file]
                Button(L("이 사본만 남기기", "Keep only this copy"), systemImage: "pin") { store.keepOnly(file) }
                Divider()
                Button(L("훑어보기", "Quick Look"), systemImage: "eye") { quickLook(targets) }
                Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { reveal(targets) }
                Button(L("무시 목록에 추가", "Add to Ignore List"), systemImage: "eye.slash") { ignore(targets) }
                Divider()
                let allChecked = targets.allSatisfy(store.isSelected)
                Button(allChecked ? L("선택 해제", "Deselect") : L("선택", "Select"), systemImage: allChecked ? "square" : "checkmark.square") {
                    for f in targets { store.setSelected(f, !allChecked) }
                }
            }
    }

    /// Shown through `ClutterEmptyStates.fitting`, so it yields height in a short window.
    private func emptyState(_ store: ClutterStore) -> GlintEmptyState {
        if store.isSearching {
            return ClutterEmptyStates.searchMiss(store.searchText) { model.clutter.searchText = "" }
        }
        return GlintEmptyState(symbol: "checkmark.circle", title: L("내용이 똑같은 파일이 없어요", "No identical files"),
                               detail: L("\(ClutterCopy.threshold(mb: ClutterStore.duplicateMinimumMB)) 이상인 파일끼리 내용을 비교했어요.", "Compared the contents of files at least \(ClutterCopy.threshold(mb: ClutterStore.duplicateMinimumMB)) in size."))
    }

    // MARK: Highlight (row selection for the toolbar actions)

    private func highlightedFiles(_ store: ClutterStore) -> [ClutterFile] {
        store.visibleFiles(.duplicates).filter { highlighted.contains($0.id) }
    }

    /// Click = this row only, ⌘-click = add / remove it, ⇧-click = the range from the last clicked row (list order).
    private func select(_ file: ClutterFile, order: [LocationKey]) {
        let flags = NSEvent.modifierFlags
        if flags.contains(.command) {
            if highlighted.contains(file.id) { highlighted.remove(file.id) } else { highlighted.insert(file.id) }
            anchor = file.id
        } else if flags.contains(.shift), let anchor, let from = order.firstIndex(of: anchor),
                  let to = order.firstIndex(of: file.id) {
            highlighted = Set(order[min(from, to)...max(from, to)])
        } else {
            highlighted = [file.id]
            anchor = file.id
        }
    }

    static func symbol(for name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "mov", "mp4", "m4v", "avi", "mkv": "film"
        case "png", "jpg", "jpeg", "heic", "gif", "tiff": "photo"
        case "mp3", "m4a", "wav", "aiff", "flac": "music.note"
        case "zip", "rar", "7z", "gz", "tar": "doc.zipper"
        case "dmg", "iso": "opticaldisc"
        case "pkg": "shippingbox"
        case "pdf": "doc.richtext"
        default: "doc"
        }
    }
}
