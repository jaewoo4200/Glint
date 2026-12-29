import AppKit
import GlintCore
import SwiftUI

/// 유사 이미지 tab: the panel header ("모든 사본 선택", the pictures the scan did not compare), then one section per
/// group: a pinned band (the keeper's name, "사진 N장 · 회수 가능", "사본 선택") over a grid of picture cards. The
/// keeper's card reads "보관" and has no checkbox (it is what "사본 선택" leaves); every other card has its checkbox.
/// "이 사진만 남기기" in a card's menu makes it the keeper and selects the rest, as the duplicates tab's "이 사본만
/// 남기기" does. The last unselected picture of a group cannot be selected (`ClutterStore.canSelect`).
///
/// Cards are buttons (GlintRowButtonStyle): a click highlights the card for the toolbar's Finder / ignore actions
/// (⌘-click adds or removes one, ⇧-click extends the range), Space opens Quick Look. The checkbox sits on the card as
/// its own button. The grid fits as many cards as the panel holds (three in the 900 pt window); a name wraps to two
/// lines and is cut in the middle only past that, so its start and extension stay visible.
struct ClutterSimilarPanel: View {
    @Binding var highlighted: Set<LocationKey>
    var reveal: ([ClutterFile]) -> Void
    var ignore: ([ClutterFile]) -> Void
    var quickLook: ([ClutterFile]) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The card a ⇧-click extends from.
    @State private var anchor: LocationKey?

    private var rollAnimation: Animation? { a.reduceMotion ? nil : .snappy(duration: GlintTheme.Motion.quick) }
    private static let columns = [GridItem(.adaptive(minimum: ClutterLayout.similarCardMin,
                                                     maximum: ClutterLayout.similarCardMax),
                                           spacing: GlintTheme.Space.m, alignment: .top)]

    var body: some View {
        let store = model.clutter
        let groups = store.visibleSimilarGroups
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
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0, pinnedViews: [.sectionHeaders]) {
                            ForEach(groups) { group in
                                Section {
                                    cards(group, order: order, store: store)
                                } header: {
                                    groupHeader(group, store: store)
                                }
                            }
                        }
                    }
                    .contentMargins(.bottom, GlintTheme.Space.s, for: .scrollContent)
                    .scrollEdgeEffectStyle(.soft, for: .bottom)
                    .onKeyPress(.space) {
                        let files = highlightedFiles(store)
                        guard !files.isEmpty else { return .ignored }
                        quickLook(files)
                        return .handled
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

    // MARK: Header

    private func header(_ store: ClutterStore) -> some View {
        let selCount = store.selectedCount(in: .similar)
        let reclaim = ClutterCopy.bytes(store.bytes(for: .similar))
        let summary = selCount > 0
            ? L("회수 가능 \(reclaim) · \(ClutterCopy.bytes(store.selectedBytes(in: .similar))) 선택", "\(reclaim) reclaimable · \(ClutterCopy.bytes(store.selectedBytes(in: .similar))) selected")
            : L("회수 가능 \(reclaim) · 그룹 \(store.count(for: .similar).formatted())개", "\(reclaim) reclaimable · \(store.count(for: .similar).formatted()) groups")
        return HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(ClutterCopy.similarTitle).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    Text(summary)
                        .font(GlintTheme.Typography.bodyNumeral)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                        .contentTransition(.numericText())
                        .animation(rollAnimation, value: selCount)
                }
                // The full reason where it fits; the rule alone in a narrow panel (never a cut sentence).
                ViewThatFits(in: .horizontal) {
                    Text(ClutterCopy.similarReason).lineLimit(1)
                    Text(L("그룹마다 한 장은 보관해요.", "Keep one photo per group.")).lineLimit(1)
                }
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                if store.similarImagesNotCompared > 0 {
                    Label(ClutterCopy.notCompared(store.similarImagesNotCompared), systemImage: "info.circle")
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                }
                if store.similarImagesUnreadable > 0 {
                    Label(ClutterCopy.unreadable(store.similarImagesUnreadable), systemImage: "info.circle")
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
            Button {
                store.selectAllSimilarCopies()
            } label: {
                Label(L("모든 사본 선택", "Select all copies"), systemImage: "checkmark.circle")
            }
            .buttonStyle(GlintInlineButtonStyle())
            .fixedSize()
            .disabled(store.similarGroups.isEmpty || store.allSimilarCopiesSelected)
            .accessibilityHint(L("그룹마다 보관할 사진은 남기고 나머지 사진을 모두 골라요", "Keep one photo in each group and select the rest"))
        }
    }

    /// Pinned while its cards scroll under it: the opaque sunken band of the duplicates list, with the keeper's name,
    /// the group's numbers and "사본 선택".
    private func groupHeader(_ group: SimilarImageGroup, store: ClutterStore) -> some View {
        let name = group.files.first.flatMap(store.file)?.candidate.name ?? ""
        return HStack(spacing: ReviewItemRow.columnSpacing) {
            Image(systemName: ClutterCopy.kindSymbol(.similarImage))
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
                Text(ClutterCopy.similarGroupDetail(group))
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
            }
            Spacer(minLength: 8)
            Button(L("사본 선택", "Select copies")) { store.selectSimilarCopies(in: group) }
                .buttonStyle(GlintInlineButtonStyle())
                .fixedSize()
                .disabled(store.similarCopiesSelected(in: group))
                .accessibilityLabel(L("\(name) 그룹의 사본 선택", "Select copies in group \(name)"))
                .accessibilityHint(L("보관할 사진을 남기고 나머지를 골라요. 사진의 메뉴에서 보관할 사진을 바꿀 수 있어요.", "Keep one photo and select the others. Change which to keep in the photo menu."))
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

    private func cards(_ group: SimilarImageGroup, order: [LocationKey], store: ClutterStore) -> some View {
        LazyVGrid(columns: Self.columns, alignment: .leading, spacing: GlintTheme.Space.m) {
            ForEach(store.files(in: group)) { file in
                ClutterSimilarCard(file: file, isKeeper: group.files.first == file.id,
                                   isHighlighted: highlighted.contains(file.id),
                                   onSelect: { select(file, order: order) })
                    .contextMenu { menu(file, store: store) }
            }
        }
        .padding(.horizontal, GlintTheme.Space.xl)
        .padding(.vertical, GlintTheme.Space.m)
    }

    @ViewBuilder
    private func menu(_ file: ClutterFile, store: ClutterStore) -> some View {
        // The highlighted cards when this card is one of them, else this card alone (as in Finder).
        let targets = highlighted.contains(file.id) ? highlightedFiles(store) : [file]
        Button(L("이 사진만 남기기", "Keep only this photo"), systemImage: "pin") { store.keepSimilar(file) }
            .disabled(store.isSimilarKeeper(file) && store.similarGroup(of: file).map(store.similarCopiesSelected) == true)
        Divider()
        Button(L("훑어보기", "Quick Look"), systemImage: "eye") { quickLook(targets) }
        Button(L("Finder에서 보기", "Show in Finder"), systemImage: "folder") { reveal(targets) }
        Button(L("무시 목록에 추가", "Add to Ignore List"), systemImage: "eye.slash") { ignore(targets) }
        let pickable = targets.filter { !store.isSimilarKeeper($0) || store.isSelected($0) }
        if !pickable.isEmpty {
            Divider()
            let allChecked = pickable.allSatisfy(store.isSelected)
            Button(allChecked ? L("선택 해제", "Deselect") : L("선택", "Select"), systemImage: allChecked ? "square" : "checkmark.square") {
                for f in pickable { store.setSelected(f, !allChecked) }
            }
        }
    }

    /// Shown through `ClutterEmptyStates.fitting`, so it yields height in a short window.
    private func emptyState(_ store: ClutterStore) -> GlintEmptyState {
        if store.isSearching {
            return ClutterEmptyStates.searchMiss(store.searchText) { model.clutter.searchText = "" }
        }
        return GlintEmptyState(symbol: "checkmark.circle", title: L("비슷해 보이는 사진이 없어요", "No similar photos"),
                               detail: L("작은 사진과 iCloud에만 있는 사진은 건너뛰고 비교했어요.", "Small photos and cloud-only photos were skipped."))
    }

    // MARK: Highlight (card selection for the toolbar actions)

    private func highlightedFiles(_ store: ClutterStore) -> [ClutterFile] {
        store.visibleFiles(.similar).filter { highlighted.contains($0.id) }
    }

    /// Click = this card only, ⌘-click = add / remove it, ⇧-click = the range from the last clicked card (list order).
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
}
