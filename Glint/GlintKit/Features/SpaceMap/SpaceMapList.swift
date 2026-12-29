import GlintCore
import SwiftUI

// MARK: - List

/// The size-ordered list of the level: every row (the bubbles fold small ones; the list never does). Pointing at a
/// bubble scrolls its row into view (only as far as needed). A level change crossfades the rows and starts at the top;
/// the rows of a new map arrive with the tile reveal (once per scan; rows scrolled in later appear at rest). "모두
/// 선택" (⌘A) picks every row of the level that select-all may take (local, selectable).
struct SpaceMapListPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    private static let topID = "spacemap.list.top"

    var body: some View {
        let store = model.spaceMap
        let rows = store.currentRows
        let maxBytes = rows.map(\.bytes).max() ?? 1
        let token = SpaceMapMapView.entranceToken(store)
        // The selected rows add up to "그중 선택" (§12.2), as their bubbles and the inspector write them.
        let sizes = store.selectionSizeTexts()
        VStack(spacing: 0) {
            HStack(spacing: GlintTheme.Space.s) {
                Text(L("크기순", "By size")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer(minLength: 0)
                GlintBadge(text: L("\(SpaceMapText.count(rows.count))개", "\(SpaceMapText.count(rows.count))"))
                    .contentTransition(.numericText())
                    // The count rolls with the level (Reduce Motion: at once).
                    .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: rows.count)
                Button { store.selectAllVisible(true) } label: { Text(L("모두 선택", "Select All")) }
                    .buttonStyle(GlintInlineButtonStyle())
                    .keyboardShortcut("a", modifiers: .command)
                    .disabled(!store.canSelectAllVisible)
                    .help(L("이 폴더에서 고를 수 있는 항목을 모두 골라요 (⌘A)", "Select all eligible items here (⌘A)"))
            }
            .padding(.horizontal, GlintTheme.Space.l)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 0) {
                        Color.clear.frame(height: 0).id(Self.topID)
                        // One ZStack so the old and the new level overlap while they crossfade instead of stacking.
                        ZStack(alignment: .top) {
                            LazyVStack(spacing: 2) {
                                ForEach(Array(rows.enumerated()), id: \.element.id) { index, node in
                                    SpaceMapListRow(node: node, ratio: maxBytes > 0 ? Double(node.bytes) / Double(maxBytes) : 0,
                                                    size: store.sizeText(node, in: sizes))
                                        .id(node.id)
                                        .glintReveal(index: index, token: token)
                                }
                            }
                            .padding(6)
                            .id(store.levelID)
                            .transition(.opacity)
                        }
                    }
                }
                .scrollEdgeEffectStyle(.soft, for: .bottom)
                .onChange(of: store.levelID) { _, _ in proxy.scrollTo(Self.topID, anchor: .top) }
                .onChange(of: store.hovered) { _, id in
                    guard let id, store.hoverOrigin == .map else { return }
                    // Pure view state (the scroll offset), so withAnimation is right here.
                    withAnimation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick)) { proxy.scrollTo(id) }
                }
            }
            .animation(.easeOut(duration: GlintTheme.Motion.standard), value: store.levelID)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .glintPanel()
    }
}

/// One list row (ReviewItemRow anatomy, one line + ratio bar): the whole row is a row button (GlintRowButtonStyle:
/// hover frost, press, row focus ring, selected = accentSoft) and the row's one control for VoiceOver and the keyboard:
/// it carries the label, the value and the toggle (and selected) traits, as its bubble does. The checkbox at the
/// leading edge is a mouse target only (a Button with the checkbox look, hover and press; SpaceMapBoxTargetStyle),
/// never read by VoiceOver and never a stop in the key loop; it takes the mouse's click on the box (only when the row
/// may be selected; protected rows show a lock and why). Then icon, name, size, and a 3 pt bar ∝ size (selected =
/// accentFill, else controlStroke). Same click rule as the bubbles: a folder is inspected by a click and opened by a
/// double click (or Return), a click on its box toggles it; a file toggles on a click; Space / VoiceOver toggle, or
/// open a folder that cannot be selected. The row its bubble points at is marked. A row that can be neither selected
/// nor opened (protected, 기타) still shows hover and moves the inspector, but VoiceOver reads it as a plain element,
/// not as a button that does nothing. Columns are the review row's (ReviewItemRow checkbox / icon columns and
/// spacing), one line plus the ratio bar.
private struct SpaceMapListRow: View {
    let node: MapNode
    let ratio: Double
    /// The row's size as the map writes it (`SpaceMapStore.sizeText`).
    let size: String
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.spaceMap
        let selected = store.isSelected(node)
        let covered = store.isCoveredBySelection(node)
        let on = selected || covered
        let press = store.pressAction(node)
        let openable = store.canOpen(node)
        let locked = SpaceMapStore.isProtectedRow(node)
        // The bubble under the pointer (or keyboard focus) is this row's: mark it, so map and list agree.
        let pointed = store.hovered == node.id && store.hoverOrigin == .map
        let name = store.displayName(node)
        let row = HStack(spacing: ReviewItemRow.columnSpacing) {
            Color.clear.frame(width: ReviewItemRow.checkboxColumn, height: SpaceMapMetrics.listCheckbox)
            content(name: name, on: on, locked: locked, covered: covered)
        }
        .padding(.horizontal, SpaceMapMetrics.listRowInset)
        .frame(height: GlintTheme.Space.itemRowHeight)
        Button { store.activate(node, clickCount: SpaceMapClick.count) } label: { row }
            .buttonStyle(GlintRowButtonStyle(isSelected: on))
            .background {
                ConcentricRectangle(corners: .concentric(minimum: .fixed(GlintTheme.Radius.row)))
                    .fill(p.sunken)
                    .opacity(pointed && !on ? 1 : 0)
            }
            .onHover { if $0 { store.hover(node.id) } }
            .onKeyPress(.return) {
                guard openable else { return .ignored }
                store.open(node)
                return .handled
            }
            .accessibilityLabel("\(name), \(size)")
            .accessibilityValue(value(locked: locked, covered: covered, selected: selected, press: press))
            .accessibilityHint(SpaceMapHint.text(press: press, selected: on, openable: openable))
            .accessibilityAddTraits(press == .toggle ? (selected ? [.isToggle, .isSelected] : .isToggle) : [])
            .accessibilityRemoveTraits(press == .none ? .isButton : [])
            // VoiceOver's press is the keyboard rule (toggle, else open), never a click count read from a stale event.
            .accessibilityAction { store.activate(node, clickCount: 0) }
            .accessibilityActions {
                if openable { Button(L("들어가기", "Open")) { store.open(node) } }
            }
            .overlay(alignment: .leading) {
                // The mouse's target for the box (the whole checkbox column, row high): a click on a folder row
                // inspects it, a click here toggles it. Not GlintCheckboxPicture (that is for a row that is itself the
                // toggle under the mouse too): this box is a mouse target of its own, so it is a real Button styled
                // with the checkbox look and keeps the checkbox's hover and press (DESIGN.md §17.4, control states
                // come from a ButtonStyle). Hidden from VoiceOver and out of the key loop, so VoiceOver and Full
                // Keyboard Access still meet one control per row: the row. A row that cannot be toggled lets the
                // click through to the row.
                Button {
                    store.hover(node.id)
                    store.toggle(node)
                } label: {
                    Color.clear.frame(width: SpaceMapMetrics.listCheckbox, height: SpaceMapMetrics.listCheckbox)
                }
                .buttonStyle(SpaceMapBoxTargetStyle(state: on ? .on : .off, disabled: press != .toggle,
                                                    size: SpaceMapMetrics.listCheckbox))
                .focusable(false)
                .focusEffectDisabled()
                .allowsHitTesting(press == .toggle)
                .accessibilityHidden(true)
                .padding(.leading, SpaceMapMetrics.listRowInset)
            }
            // The row's include toggle: background, ratio bar and size ink cross over 0.18 s (Reduce Motion: at once).
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: on)
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.micro), value: pointed)
            .accessibilityElement(children: .contain)
    }

    private func nameText(_ name: String) -> some View {
        Text(name)
            .font(GlintTheme.Typography.body)
            .foregroundStyle(p.textPrimary)
            .lineLimit(1)
            .truncationMode(.middle)
    }

    @ViewBuilder private func badge(locked: Bool, covered: Bool) -> some View {
        if covered {
            GlintBadge(text: L("위 폴더에 포함", "Included in parent"))
        } else if locked, let text = SpaceMapText.protectionBadge(node) {
            GlintBadge(text: text, symbol: "lock.fill")
        }
    }

    private func content(name: String, on: Bool, locked: Bool, covered: Bool) -> some View {
        HStack(spacing: GlintTheme.Space.s) {
            Image(systemName: locked ? "lock.fill" : SpaceMapText.symbol(node))
                .font(GlintTheme.Typography.glyphRow)
                .foregroundStyle(p.textSecondary)
                .frame(width: ReviewItemRow.iconColumn)
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    // The badge says why a row is locked; when the name needs the room, the lock glyph says it alone.
                    // A name the map writes itself ("스캔하지 못한 공간") takes its short form before it is cut
                    // (a narrow list at the minimum window); a file name is cut in the middle.
                    let short = SpaceMapText.bubbleForms(node).dropFirst().last
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            nameText(name).fixedSize()
                            badge(locked: locked, covered: covered)
                        }
                        if let short {
                            nameText(name).fixedSize()
                            nameText(short)
                        } else {
                            nameText(name)
                        }
                    }
                    Spacer(minLength: 6)
                    Text(size)
                        .font(GlintTheme.Typography.bodyNumeral)
                        .foregroundStyle(on ? p.textPrimary : p.textSecondary)
                        .fixedSize()
                }
                // A scaled capsule instead of a GeometryReader per row: cheaper, and the width animates.
                Capsule()
                    .fill(on ? p.accentFill : p.controlStroke)
                    .frame(maxWidth: .infinity)
                    .frame(height: 3)
                    .scaleEffect(x: min(max(ratio, 0.015), 1), y: 1, anchor: .leading)
            }
        }
        .contentShape(Rectangle())
    }

    /// The row's state as VoiceOver reads it: a row that toggles always says whether it is selected.
    private func value(locked: Bool, covered: Bool, selected: Bool, press: SpaceMapStore.PressAction) -> String {
        if covered { return L("위 폴더에 포함", "Included in parent") }
        if locked { return SpaceMapText.protectionBadge(node) ?? L("보호됨", "Protected") }
        if selected { return L("선택됨", "Selected") }
        return press == .toggle ? L("선택 안 됨", "Not selected") : ""
    }
}

/// GlintCheckboxStyle's look (hover, 0.90 press, state cross-fade) as the list row's mouse target for its box: the mark
/// at the table-cell size, centred in the row's checkbox column. The hit area is the mark itself, as TriStateCheckbox
/// and ReviewItemRow have it (LoginItemCheckStyle composes the same style in 최적화), so hover and press always agree
/// and the rest of the column stays the row's. Its focus ring never shows: the box is never focused (the row is,
/// SpaceMapListRow).
private struct SpaceMapBoxTargetStyle: ButtonStyle {
    let state: GlintCheckState
    let disabled: Bool
    let size: CGFloat

    func makeBody(configuration: Configuration) -> some View {
        // The hit area is the mark's own shape, as TriStateCheckbox and ReviewItemRow have it: the strip above and
        // below the mark stays the row's (a click there inspects a folder, a double click opens it), and hover and
        // press always agree.
        Group {
            if disabled && state != .off {
                SpaceMapIncludedMark(state: state, size: size)
            } else {
                GlintCheckboxStyle(state: state, disabled: disabled, size: size).makeBody(configuration: configuration)
            }
        }
        .frame(width: ReviewItemRow.checkboxColumn)
    }
}

/// A box that is on but cannot be changed here: a row inside a selected folder ("위 폴더에 포함"), whose bubble the
/// map draws selected (DESIGN.md §10.8). The disabled box's sunken fill and strong hairline, with the check in
/// secondary ink, so the row reads "included, not changeable here" instead of an empty box beside its own accent bar.
/// Stands in for a disabled + on state of `GlintCheckMark`, which draws every disabled box empty (requested).
private struct SpaceMapIncludedMark: View {
    let state: GlintCheckState
    let size: CGFloat
    @Environment(\.glintPalette) private var p

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: GlintTheme.Radius.checkbox, style: .continuous)
        ZStack {
            shape.fill(p.sunken)
            shape.strokeBorder(p.hairlineStrong, lineWidth: 1)
            Image(systemName: state == .mixed ? "minus" : "checkmark")
                .font(.system(size: size * 0.58, weight: .bold))
                .foregroundStyle(p.textSecondary)
        }
        .frame(width: size, height: size)
        .contentShape(shape)
    }
}
