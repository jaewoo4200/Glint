import AppKit
import GlintCore
import SwiftUI

// MARK: - Bubble field

/// The bubble field: the level's layout from the store (cached per level, rows and size) filling the field, scaled from
/// an 8 pt-quantized layout space so the cache stays warm while the window resizes: every argument of the cache key is
/// quantized (the label radius is passed unscaled; the scale is never under 1, so drawn bubbles stay at least that
/// big). Plain SwiftUI views placed in a ZStack (no Canvas), so every bubble is a real Button for VoiceOver and the
/// keyboard.
///
/// Motion (DESIGN.md §7, §17.6): the first map of a scan arrives bubble by bubble (`.glintReveal(style: .grow)`: from
/// 85 %, once per scan through GlintRevealLedger). A level change replaces the whole field in one transaction keyed on
/// `levelID`: going into a folder, the new level grows out of that folder's bubble; going up, it settles back around
/// the folder that was left; a jump crossfades. Reduce Motion: a plain fade. Nothing animates on resize (the animation
/// is keyed on the level only).
///
/// Keyboard: arrow keys move focus through the bubbles in size order (the list's and VoiceOver's order), the
/// inspector follows focus, Return opens a folder, Space toggles the selection. When the level changes while a bubble
/// has focus (Return, ⌘[, ⌘↑), focus moves to the first bubble of the new level instead of being lost with the old one.
struct SpaceMapBubbleField: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a
    @FocusState private var focused: String?
    /// The level on screen while a bubble had focus; kept when that focus goes away with its level.
    @State private var focusLevel: FileTree.NodeID?

    /// The 8 pt-quantized layout space for a field of `size`, and the scale (≥ 1) that fills the field from it.
    static func layoutSpace(for size: CGSize) -> (width: Double, height: Double, scale: Double) {
        let width = max(Double(size.width), 1), height = max(Double(size.height), 1)
        let layoutWidth = max((width / 8).rounded(.down) * 8, 8)
        let layoutHeight = max((height / 8).rounded(.down) * 8, 8)
        return (layoutWidth, layoutHeight, max(min(width / layoutWidth, height / layoutHeight), 1))
    }

    var body: some View {
        let store = model.spaceMap
        let token = SpaceMapMapView.entranceToken(store)
        GeometryReader { geo in
            let width = max(geo.size.width, 1), height = max(geo.size.height, 1)
            let space = Self.layoutSpace(for: geo.size)
            let layoutWidth = space.width, layoutHeight = space.height, scale = space.scale
            // Unscaled label radius: the cache key only changes every 8 pt (scale ≥ 1 keeps drawn radii ≥ 30).
            let bubbles = store.bubbles(width: layoutWidth, height: layoutHeight,
                                        minRadius: GlintTheme.Size.minLabelledBubbleRadius)
            // Read after `bubbles`: a move out pivots on a bubble of the level just laid out.
            let pivot = store.levelPivot().map { UnitPoint(x: $0.x, y: $0.y) } ?? .center
            // The selected bubbles add up to "그중 선택" (§12.2), as their rows and the inspector write them.
            let sizes = store.selectionSizeTexts()
            ZStack(alignment: .topLeading) {
                if bubbles.isEmpty {
                    emptyState(store)
                        .frame(width: layoutWidth * scale, height: layoutHeight * scale)
                }
                ForEach(Array(bubbles.enumerated()), id: \.element.id) { index, bubble in
                    SpaceMapBubbleButton(bubble: bubble, shade: index, radius: bubble.r * scale,
                                         size: bubble.node.map { store.sizeText($0, in: sizes) } ?? SpaceMapText.size(bubble.bytes))
                        .focused($focused, equals: bubble.id)
                        .frame(width: bubble.r * 2 * scale, height: bubble.r * 2 * scale)
                        .glintReveal(index: index, token: token, style: .grow)
                        .position(x: bubble.x * scale, y: bubble.y * scale)
                        .onAppear { if index == 0 { carryFocus(to: bubble.id) } }
                }
            }
            .frame(width: layoutWidth * scale, height: layoutHeight * scale)
            .id(store.levelID)
            .transition(levelTransition(store.levelMotion.direction, pivot: pivot))
            .position(x: width / 2, y: height / 2)
        }
        // Scoped to the level: selection, hover and resize never animate the field.
        .animation(.easeInOut(duration: GlintTheme.Motion.standard), value: store.levelID)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
            // ⌘↑ is 상위 폴더 (a shortcut); only plain arrows move between bubbles (arrow keys always carry the
            // function / numeric-pad flags, so only the command-like modifiers count).
            guard press.modifiers.isDisjoint(with: [.command, .option, .control]) else { return .ignored }
            return moveFocus(back: press.key == .leftArrow || press.key == .upArrow)
        }
        .onChange(of: focused) { _, id in
            inspect(id)
            if id != nil {
                focusLevel = model.spaceMap.levelID
            } else if focusLevel == model.spaceMap.levelID {
                // Focus left the field on this level (not with an old level's bubbles): nothing to carry.
                focusLevel = nil
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("거품 지도", "Bubble map"))
    }

    /// A level without a drawn bubble says why, with the one way forward (§12.1): an empty folder offers its parent; a
    /// level of small items points at the list, which shows every row.
    @ViewBuilder private func emptyState(_ store: SpaceMapStore) -> some View {
        if store.currentRows.isEmpty {
            GlintEmptyState(symbol: "circle.hexagongrid", title: L("이 폴더는 비어 있어요", "This folder is empty"),
                            actionTitle: store.canGoUp ? L("상위 폴더", "Parent folder") : nil, actionSymbol: "arrow.up",
                            action: store.canGoUp ? { store.goUp() } : nil)
        } else {
            GlintEmptyState(symbol: "circle.hexagongrid", title: L("그릴 만큼 큰 항목이 없어요", "No items large enough to draw"),
                            detail: L("오른쪽 목록에서 하나씩 볼 수 있어요", "Review individual items in the right-hand list"))
        }
    }

    /// The first bubble of a new level takes the focus the old level's bubble had.
    private func carryFocus(to id: String) {
        guard let level = focusLevel, level != model.spaceMap.levelID else { return }
        focusLevel = model.spaceMap.levelID
        // Focus can only move to a view that is in the hierarchy: after this appearance's update.
        Task { focused = id }
    }

    /// The new level's entrance. The old level always just fades: a removed view keeps the transition it had when it
    /// was last drawn, before the direction of this change was known.
    private func levelTransition(_ direction: LevelDirection, pivot: UnitPoint) -> AnyTransition {
        guard !a.reduceMotion else { return .opacity }
        switch direction {
        case .into:
            return .asymmetric(insertion: AnyTransition.scale(scale: 0.6, anchor: pivot).combined(with: .opacity), removal: .opacity)
        case .outOf:
            return .asymmetric(insertion: AnyTransition.scale(scale: 1.4, anchor: pivot).combined(with: .opacity), removal: .opacity)
        case .jump:
            return .opacity
        }
    }

    private func moveFocus(back: Bool) -> KeyPress.Result {
        let ids = model.spaceMap.cachedBubbles().map(\.id)
        guard !ids.isEmpty else { return .ignored }
        let current = focused.flatMap { ids.firstIndex(of: $0) }
        let next = current.map { min(max($0 + (back ? -1 : 1), 0), ids.count - 1) } ?? 0
        focused = ids[next]
        return .handled
    }

    /// The inspector follows keyboard focus as it follows the pointer.
    private func inspect(_ id: String?) {
        let store = model.spaceMap
        guard let id, let bubble = store.cachedBubbles().first(where: { $0.id == id }) else { return }
        if let node = bubble.node { store.hover(node.id, from: .map) } else { store.hoverSmallItems() }
    }
}

// MARK: - Bubble

/// One bubble as a real button (GlintBubbleButtonStyle: the real pressed state and the circular focus ring; the hover
/// lift, sheen and pointer are GlintBubble's own). Click semantics (DESIGN.md §10.8, store `activate`): a folder is
/// inspected by a click and opened by a double click; a file toggles on a click. Space / VoiceOver toggle (a folder
/// that cannot be selected opens instead), Return and the "들어가기" action open. The inspector target (what the
/// pointer last rested on) is drawn emphasized, as §10.8 defines it, and lifted above its neighbours. The drawn radius
/// comes from the layout, so the bubble needs no GeometryReader of its own.
private struct SpaceMapBubbleButton: View {
    let bubble: MapBubble
    let shade: Int
    let radius: CGFloat
    /// The bubble's size as the map writes it (`SpaceMapStore.sizeText`).
    let size: String
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a

    var body: some View {
        let store = model.spaceMap
        let look = appearance(store)
        let name = Self.label(look.forms, radius: radius)
        let openable = bubble.node.map { store.canOpen($0) } ?? false
        let press = bubble.node.map { store.pressAction($0) } ?? .none
        let selectable = press == .toggle
        Button { activate(store, clickCount: SpaceMapClick.count) } label: {
            GlintBubble(name: name, value: drawnValue(shortName: name != look.forms[0]),
                        kind: look.kind, emphasized: look.emphasized, shade: shade, radius: radius)
                // Selecting is the map's include toggle: fill, edge and check cross over 0.18 s (Reduce Motion: at once).
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: look.kind)
        }
        .buttonStyle(GlintBubbleButtonStyle())
        .zIndex(look.emphasized ? 1 : 0)
        .onHover { inside in
            // Moves the inspector (sticky store state, DESIGN.md §4.5); the hover look is GlintBubble's own.
            guard inside else { return }
            if let node = bubble.node { store.hover(node.id, from: .map) } else { store.hoverSmallItems() }
        }
        .onKeyPress(.return) {
            guard let node = bubble.node, openable else { return .ignored }
            store.open(node)
            return .handled
        }
        .accessibilityLabel(look.name)
        .accessibilityValue(look.value)
        .accessibilityHint(bubble.node == nil ? L("목록에서 하나씩 볼 수 있어요", "Review individual items in the list")
                           : SpaceMapHint.text(press: press, selected: look.kind == .selected, openable: openable))
        .accessibilityAddTraits(selectable ? (look.kind == .selected ? [.isToggle, .isSelected] : .isToggle) : [])
        // A bubble that can be neither selected nor opened (protected, 기타, 작은 항목) is read as what it is, not as
        // a button that does nothing.
        .accessibilityRemoveTraits(selectable || openable ? [] : .isButton)
        // VoiceOver's press is the keyboard rule (toggle, else open), never a click count read from a stale event.
        .accessibilityAction { activate(store, clickCount: 0) }
        .accessibilityActions {
            if openable, let node = bubble.node {
                Button(L("들어가기", "Open")) { store.open(node) }
            }
        }
    }

    private func activate(_ store: SpaceMapStore, clickCount: Int) {
        guard let node = bubble.node else { store.hoverSmallItems(); return }
        store.activate(node, clickCount: clickCount, from: .map)
    }

    /// What the bubble draws: the name VoiceOver reads (`name`), or for the names the map writes itself a shorter
    /// form when the long one would be cut on the bubble's one line (`forms`, longest first).
    private func appearance(_ store: SpaceMapStore)
        -> (name: String, forms: [String], kind: GlintBubbleKind, emphasized: Bool, value: String) {
        let size = self.size
        switch bubble.content {
        case .small(let count, let ids):
            let forms = SpaceMapText.smallItemsForms(count: count)
            // Its members can be selected one by one in the list, or all at once through a selected ancestor: the
            // bubble says so, like any other bubble (map and list agree, §10.8).
            let covered = store.breadcrumbs.contains { store.selected.contains($0.id) }
            let picked = covered ? ids.count : ids.filter { store.selected.contains($0) }.count
            if picked > 0, picked == ids.count {
                return (forms[0], forms, .selected, store.isSmallHovered, L("\(size), 선택됨", "\(size), selected"))
            }
            if picked > 0 {
                return (forms[0], forms, .other, store.isSmallHovered, L("\(size), 그중 \(SpaceMapText.count(picked))개 선택", "\(size), including \(SpaceMapText.count(picked)) selected"))
            }
            return (forms[0], forms, .other, store.isSmallHovered, size)
        case .node(let node):
            let name = store.displayName(node)
            let own = SpaceMapText.bubbleForms(node)
            let forms = own.isEmpty ? [name] : own
            let emphasized = store.hovered == node.id
            if store.isSelected(node) || store.isCoveredBySelection(node) {
                return (name, forms, .selected, emphasized, L("\(size), 선택됨", "\(size), selected"))
            }
            if node.kind.contains(.aggregate) || node.synthetic != nil { return (name, forms, .other, emphasized, size) }
            if SpaceMapStore.isProtectedRow(node) {
                return (name, forms, .protected, emphasized, L("\(size), \(SpaceMapText.protectionBadge(node) ?? "보호됨")", "\(size), \(SpaceMapText.protectionBadge(node) ?? "Protected")"))
            }
            return (name, forms, .normal, emphasized, size)
        }
    }

    /// The size line. A "작은 항목" bubble that had to drop its count from the name ("작은 항목 13개" → "작은 항목")
    /// carries it on the size line instead ("13개 · 6.7 GB") when that fits the line (DESIGN.md §10.8: the bubble
    /// says what it holds); else the size alone, and the inspector and VoiceOver keep the count.
    private func drawnValue(shortName: Bool) -> String {
        guard shortName, case .small(let count, _) = bubble.content else { return size }
        return Self.value([L("\(SpaceMapText.count(count))개 · \(size)", "\(SpaceMapText.count(count)) · \(size)"), size], radius: radius)
    }

    /// The longest form of the size line that fits it (GlintBubble: 11.5 pt digits, 12 above a 70 pt radius, inside
    /// r × 0.2 of side padding, one line).
    static func value(_ forms: [String], radius r: CGFloat) -> String {
        let font = NSFont.monospacedDigitSystemFont(ofSize: r > 70 ? 12 : 11.5, weight: .regular)
        return SpaceMapText.longestFitting(forms, width: Double(r * 1.6 - 1)) { text in
            Double((text as NSString).size(withAttributes: [.font: font]).width)
        } ?? forms[forms.count - 1]
    }

    /// The longest form that fits the bubble's label line: GlintBubble writes the name in 12 pt semibold (13 above a
    /// 70 pt radius) inside r × 0.2 of side padding, one line under a 56 pt radius and two from there (DESIGN.md
    /// §10.8: every drawn bubble carries a readable name). A single form is returned as it is (a file name is cut
    /// in the middle by the bubble, on purpose).
    static func label(_ forms: [String], radius r: CGFloat) -> String {
        guard forms.count > 1 else { return forms.first ?? "" }
        let font = NSFont.systemFont(ofSize: r > 70 ? 13 : 12, weight: .semibold)
        let lines: Double = r >= 56 ? 2 : 1
        // One point of slack for the rounding of the drawn line.
        let width = Double(r * 1.6 - 1) * lines
        return SpaceMapText.longestFitting(forms, width: width) { text in
            Double((text as NSString).size(withAttributes: [.font: font]).width)
        } ?? forms[0]
    }
}
