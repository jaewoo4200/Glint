import AppKit
import GlintCore
import SwiftUI

/// 지도: storage strip with the containment legend, then the bubble map (fixed inspector on top, breadcrumbs in the
/// panel header) next to the size-ordered list. Hover and selection are shared between the two through the store
/// (DESIGN.md §4.5, §10.7, §10.8; final-renders/spacelens-map-*). Bubbles live in SpaceMapBubbles.swift, the list in
/// SpaceMapList.swift.
///
/// The detail column is about 600 pt wide at the minimum window (§11: 900 pt, less the sidebar and the insets), so
/// nothing here has a fixed width it cannot give up: the storage strip moves under the title, the list narrows
/// (300 → 240, 200 at the very least), the inspector puts its actions on a line of their own and shortens their labels
/// ("Finder에서 보기" → "Finder", §4.5's own), and the path folds into "…" (`SpaceMapCrumbFit`). Every control keeps
/// its label (§4.5, §13). The layout follows the width it is given (`SpaceMapMapLayout`), so the split view never has
/// to push the sidebar out to make room.
struct SpaceMapMapView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.spaceMap
        GeometryReader { geo in
            let layout = SpaceMapMapLayout(width: geo.size.width - 2 * GlintTheme.Space.contentInset)
            VStack(alignment: .leading, spacing: GlintTheme.Space.l) {
                SpaceMapHeader(stacksStrip: layout.stacksStrip)
                HStack(alignment: .top, spacing: GlintTheme.Space.gridGap) {
                    SpaceMapBubblePanel(compact: layout.compactPanel, stacksInspector: layout.stacksInspector)
                    SpaceMapListPanel()
                        .frame(width: layout.listWidth)
                }
                .frame(maxHeight: .infinity)
            }
            .padding(.horizontal, GlintTheme.Space.contentInset)
            .padding(.top, GlintTheme.Space.m)
            .padding(.bottom, GlintTheme.Space.actionBarReserve)
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        // Force Touch trackpads: a tick when the level changes and when the selection does (never on hover).
        .sensoryFeedback(.levelChange, trigger: store.levelID)
        .sensoryFeedback(.alignment, trigger: store.selected.count)
    }

    /// The entrance token of the map on screen (GlintRevealLedger): one per scan, so the bubbles and rows arrive once
    /// per drawn map; a return visit, a level opened later or a row scrolled in later appears at rest.
    static func entranceToken(_ store: SpaceMapStore) -> String? {
        store.scannedAt.map { "spacemap.map.\($0.timeIntervalSinceReferenceDate)" }
    }
}

/// How the map shares the width it gets (`width`: inside the content insets). The bubble panel keeps the room its
/// one-line inspector needs (560 pt) while the list can still have 300; below that the list gives way first.
struct SpaceMapMapLayout: Equatable {
    var width: CGFloat

    /// The header holds the title and its facts beside the 452 pt strip only when the facts keep about 380 pt.
    var stacksStrip: Bool { width < GlintTheme.Size.storageStripWidth + GlintTheme.Space.xxl + 380 }

    var listWidth: CGFloat {
        let gap = GlintTheme.Space.gridGap
        // 240 while the bubble panel keeps the ~330 pt its labelled header and stacked inspector need, 200 at the very
        // least.
        let floor = min(SpaceMapMetrics.mapListCompactWidth, max(SpaceMapMetrics.mapListMinWidth, width - gap - 330))
        return min(GlintTheme.Size.mapListWidth, max(floor, width - gap - 560))
    }

    var bubblePanelWidth: CGFloat { width - GlintTheme.Space.gridGap - listWidth }

    /// The panel header's controls sit 4 pt apart instead of 8, so the path keeps the room (DESIGN.md §11 minimum
    /// window: the root's "Macintosh HD" still fits beside a labelled 다른 위치).
    var compactPanel: Bool { bubblePanelWidth < 440 }

    /// The inspector is one line (its text at 150 pt or more | its actions' short labels) only while the panel holds
    /// both: the panel's own padding (2 × 16), the strip's (16 + 8), and the divider with its spacing (14 + 1 + 14).
    /// Narrower, the actions go on a line of their own under the text, labelled still (§4.5).
    var stacksInspector: Bool {
        let content = bubblePanelWidth - 3 * GlintTheme.Space.l - GlintTheme.Space.s - 29
        return content < SpaceMapMetrics.inspectorTextMinWidth + SpaceMapMetrics.inspectorShortActionsWidth
    }
}

// MARK: - Header + storage strip

/// Folder title and its facts on the left; the 4-part storage bar on the right, whose legend says that the
/// selection lies inside "사용 중" (DESIGN.md §10.7). The title crossfades with the level and the facts roll their
/// numbers (Reduce Motion: at once); the bar slides "그중 선택" and rolls its legend by itself (StorageBar).
/// When the map was computed is a clock time ("오후 3:07에 계산함"), not "N분 전": a relative time would need a clock
/// on this resting screen, and the only clock is the scan clock (DESIGN.md §17.1.5). The volume root's size says it
/// includes the purgeable space, which the legend keeps apart from "사용 중" (§10.7, §12.2). In a narrow detail the
/// strip goes under the title (`stacksStrip`), at its own width or less, so its legend is never cut.
private struct SpaceMapHeader: View {
    var stacksStrip = false
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.spaceMap
        if stacksStrip {
            VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
                titleBlock(store)
                strip(store)
                    .frame(maxWidth: GlintTheme.Size.storageStripWidth)
            }
        } else {
            HStack(alignment: .top, spacing: GlintTheme.Space.xxl) {
                titleBlock(store)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                strip(store)
                    .frame(width: GlintTheme.Size.storageStripWidth)
                    // The bar sits about on the title's cap line (eyebrow, gap and the title's own leading above it).
                    .padding(.top, GlintTheme.Space.xxl)
            }
        }
    }

    private func titleBlock(_ store: SpaceMapStore) -> some View {
        let folder = store.currentFolder
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                GlintEyebrow(ko: L("공간 지도", "Space Map"), en: "space map")
                if let growth = store.growth { GrowthButton(store: store, growth: growth) }
            }
            Text(folder.map(store.displayName) ?? store.mapTitle)
                .font(GlintTheme.Typography.titleLarge)
                .foregroundStyle(p.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.opacity)
            Text(facts(store, folder: folder))
                .font(GlintTheme.Typography.body)
                .monospacedDigit()
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
                // 13 → 11.7 pt (above the 11.5 pt Hangul floor) before the line is cut.
                .minimumScaleFactor(0.9)
                .contentTransition(.numericText())
        }
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: store.levelID)
    }

    @ViewBuilder private func strip(_ store: SpaceMapStore) -> some View {
        if let storage = store.storage {
            StorageBar(segments: [
                .init(kind: .used, value: Double(max(storage.used - storage.selected, 0)), label: L("사용 중", "In use"),
                      valueText: SpaceMapText.size(storage.used)),
                .init(kind: .selected, value: Double(storage.selected), label: L("그중 선택", "Selected"),
                      valueText: SpaceMapText.size(storage.selected)),
                .init(kind: .purgeable, value: Double(storage.purgeable), label: L("정리 가능", "Purgeable"),
                      valueText: SpaceMapText.size(storage.purgeable)),
                .init(kind: .free, value: Double(storage.free), label: L("남음", "Left"), valueText: SpaceMapText.size(storage.free)),
            ], height: 8, showsLegend: true)
        }
    }

    private func facts(_ store: SpaceMapStore, folder: MapNode?) -> String {
        var parts: [String] = []
        if let folder {
            parts.append(SpaceMapText.size(folder.bytes))
            if let note = store.rootSizeNote(folder) { parts.append(note) }
            parts.append(L("항목 \(SpaceMapText.count(folder.itemCount))개", "\(SpaceMapText.count(folder.itemCount)) items"))
        }
        if let scannedAt = store.scannedAt {
            parts.append(SpaceMapText.computedAt(scannedAt))
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Bubble panel

private struct SpaceMapBubblePanel: View {
    var compact = false
    var stacksInspector = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SpaceMapPanelHeader(compact: compact)
                .padding(.horizontal, GlintTheme.Space.l)
                .frame(height: GlintTheme.Size.bandHeight)
            SpaceMapInspector(stacked: stacksInspector)
                .padding(.horizontal, GlintTheme.Space.l)
            SpaceMapBubbleField()
                .padding(GlintTheme.Space.l)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glintPanel()
    }
}

/// Back / forward / up, the breadcrumb path (each crumb jumps), and 다른 위치 (다시 계산 is in the toolbar, §11).
/// 다른 위치 always shows its label (DESIGN.md §4.5, §13: no unlabelled icon buttons; its glyph is also the root
/// crumb's); in a narrow panel the controls sit closer and the path folds instead (SpaceMapBreadcrumbs).
private struct SpaceMapPanelHeader: View {
    var compact = false
    @Environment(AppModel.self) private var model
    @State private var confirmsStartOver = false

    var body: some View {
        let store = model.spaceMap
        HStack(spacing: compact ? GlintTheme.Space.xs : GlintTheme.Space.s) {
            HStack(spacing: 4) {
                navButton("chevron.left", L("뒤로", "Back"), enabled: store.canGoBack) { store.goBack() }
                    .keyboardShortcut("[", modifiers: .command)
                navButton("chevron.right", L("앞으로", "Forward"), enabled: store.canGoForward) { store.goForward() }
                    .keyboardShortcut("]", modifiers: .command)
                navButton("arrow.up", L("상위 폴더", "Parent folder"), enabled: store.canGoUp) { store.goUp() }
                    .keyboardShortcut(.upArrow, modifiers: .command)
            }
            SpaceMapBreadcrumbs()
            // Leaving the map drops the selection: ask first when something is selected (nothing is deleted either way).
            Button {
                if store.selected.isEmpty { store.startOver() } else { confirmsStartOver = true }
            } label: {
                Label(L("다른 위치", "Other Location"), systemImage: "internaldrive")
            }
            .buttonStyle(GlintInlineButtonStyle())
            .fixedSize()
            .help(L("다른 볼륨이나 폴더를 그려요", "Map another volume or folder"))
            .confirmationDialog(L("고른 항목을 두고 다른 위치를 그릴까요?", "Clear the selection and map another location?"), isPresented: $confirmsStartOver) {
                Button(L("다른 위치 그리기", "Map Another Location")) { store.startOver() }
                Button(L("취소", "Cancel"), role: .cancel) {}
            } message: {
                Text(L("고른 항목 \(SpaceMapText.count(store.selected.count))개는 선택이 풀려요. 아무것도 옮기지 않아요.", "This clears \(SpaceMapText.count(store.selected.count)) selections. No files will move."))
            }
        }
    }

    private func navButton(_ symbol: String, _ label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(GlintTheme.Typography.glyphInline).frame(width: 12)
        }
        .buttonStyle(GlintInlineButtonStyle())
        .disabled(!enabled)
        .accessibilityLabel(label)
        .help(label)
    }
}

/// The path of the level: each ancestor jumps (ghost buttons: hover wash, press, capsule focus ring), the current
/// folder is the last, plain crumb. Long paths keep the root and the last two folders; the folded middle is a menu
/// of the folders it hides, so every ancestor stays one click away. When the path does not fit the room the header
/// leaves it (measured, `SpaceMapCrumbFit`), it folds further, down to "…" and the current folder, so the folder on
/// screen is never cut while a fold could make room. That crumb is drawn at its own width (never squeezed, not even
/// by the crumbs fading out during a level change; the path is clipped at its trailing edge instead of running into
/// 다른 위치). Crumbs are identified by folder, so a level change inserts and removes crumbs (fading in from the side)
/// instead of relabelling them.
private struct SpaceMapBreadcrumbs: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The room the header leaves the path (nil before the first layout: the widest plan, refined at once).
    @State private var width: CGFloat?

    var body: some View {
        let store = model.spaceMap
        let crumbs = store.breadcrumbs
        let names = crumbs.map(store.displayName)
        let fit = SpaceMapCrumbFit.plan(names: names, available: width ?? .greatestFiniteMagnitude)
        let shown = fit.items.enumerated().map { Shown(index: $0.offset, item: $0.element, crumbs: crumbs) }
        HStack(spacing: 0) {
            ForEach(shown) { entry in
                HStack(spacing: 0) {
                    if entry.index > 0 {
                        Image(systemName: "chevron.right").font(GlintTheme.Typography.glyphSeparator).foregroundStyle(p.textTertiary)
                            .padding(.horizontal, 2)
                            .accessibilityHidden(true)
                    }
                    switch entry.item {
                    case .node(let i):
                        crumbView(crumbs[i], name: names[i], isFirst: i == 0, isLast: i == crumbs.count - 1,
                                  currentWidth: fit.currentWidth, store: store)
                    case .fold(let range):
                        foldMenu(Array(crumbs[range]), names: Array(names[range]), store: store)
                    }
                }
                .transition(a.reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .offset(x: 8)))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        // A level change can briefly hold the crumbs that fade out beside the ones that come in: they are clipped at
        // the path's trailing edge (with room above, below and before it for the focus rings), never drawn over
        // 다른 위치.
        .mask { Rectangle().padding(.vertical, -12).padding(.leading, -8) }
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: store.levelID)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("경로", "Path"))
    }

    /// A drawn crumb. Its identity is its folder (the fold has one of its own), so a level change inserts and
    /// removes crumbs.
    private struct Shown: Identifiable {
        let index: Int
        let item: SpaceMapCrumbFit.Item
        let id: String

        init(index: Int, item: SpaceMapCrumbFit.Item, crumbs: [MapNode]) {
            self.index = index
            self.item = item
            switch item {
            case .node(let i): id = "crumb.\(crumbs[i].id)"
            case .fold: id = "crumb.fold"
            }
        }
    }

    @ViewBuilder
    private func crumbView(_ crumb: MapNode, name: String, isFirst: Bool, isLast: Bool, currentWidth: CGFloat,
                           store: SpaceMapStore) -> some View {
        if isLast {
            // The folder on screen: a label, not a button (jumping to it does nothing), at its own width.
            Text(name)
                .font(GlintTheme.Typography.headline)
                .foregroundStyle(p.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .padding(.horizontal, 8)
                .frame(width: currentWidth, alignment: .leading)
                .accessibilityLabel(name)
                .accessibilityHint(L("지금 보는 폴더", "Current folder"))
        } else {
            Button { store.jump(to: crumb) } label: {
                if isFirst {
                    // The scan root is a drive (or folder) glyph so deep paths keep their tail readable.
                    Image(systemName: store.chosenFolder == nil ? "internaldrive" : "folder")
                        .font(GlintTheme.Typography.glyphRow)
                        .foregroundStyle(p.textSecondary)
                } else {
                    Text(name)
                        .font(GlintTheme.Typography.callout)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .buttonStyle(GlintGhostButtonStyle())
            .fixedSize(horizontal: isFirst, vertical: false)
            .help(name)
            .accessibilityLabel(name)
            .accessibilityHint(L("이 폴더로 이동", "Go to this folder"))
        }
    }

    private func foldMenu(_ hidden: [MapNode], names: [String], store: SpaceMapStore) -> some View {
        Menu {
            ForEach(Array(hidden.enumerated()), id: \.element.id) { index, node in
                Button(names[index]) { store.jump(to: node) }
            }
        } label: {
            Text("…").font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
        }
        .menuStyle(.button)
        .buttonStyle(.borderless)
        .menuIndicator(.hidden)
        .fixedSize()
        .padding(.horizontal, 4)
        .help(names.joined(separator: " › "))
        .accessibilityLabel(L("가려진 상위 폴더 \(SpaceMapText.count(hidden.count))개", "\(SpaceMapText.count(hidden.count)) hidden parents"))
    }
}

/// Which crumbs the path draws in the room it has (DESIGN.md §11: nothing cut at the minimum window): every crumb of a
/// path of up to four, else the root and the last two with the middle folded into "…", else the root and the last
/// one, else "…" (the root folded too) and the folder on screen. The first plan that fits is taken; when none does,
/// the last one, with the current folder cut in the middle to what is left. Widths are what the crumbs draw (measured
/// with the crumbs' own fonts; ghost padding, separators and a point of slack included).
struct SpaceMapCrumbFit: Equatable {
    enum Item: Hashable {
        case node(Int)
        case fold(Range<Int>)
    }

    var items: [Item]
    /// The width the folder on screen is drawn at: its own, or what the path leaves it.
    var currentWidth: CGFloat

    /// The root's drive glyph as a ghost button, the "…" menu, a separator chevron (measured).
    static let rootWidth: CGFloat = 33
    static let foldWidth: CGFloat = 24
    static let separatorWidth: CGFloat = 12

    /// `names`: the path, root first, as the crumbs write it.
    static func plan(names: [String], available: CGFloat) -> SpaceMapCrumbFit {
        guard let last = names.last else { return SpaceMapCrumbFit(items: [], currentWidth: 0) }
        let ancestors = names.dropLast().enumerated().map { index, name in
            index == 0 ? rootWidth : textWidth(name, size: 12, weight: .regular) + 16 + 1
        }
        return plan(ancestorWidths: Array(ancestors), currentWidth: textWidth(last, size: 14, weight: .semibold) + 16 + 2,
                    available: available)
    }

    /// The rule itself (tests): `ancestorWidths` are the crumbs before the current folder as they draw (the root's glyph
    /// first), `currentWidth` the current folder's.
    static func plan(ancestorWidths: [CGFloat], currentWidth current: CGFloat, available: CGFloat) -> SpaceMapCrumbFit {
        let n = ancestorWidths.count + 1
        var candidates: [[Item]] = []
        if n <= 4 { candidates.append((0..<n).map(Item.node)) }
        if n >= 4 { candidates.append([.node(0), .fold(1..<(n - 2)), .node(n - 2), .node(n - 1)]) }
        if n >= 3 { candidates.append([.node(0), .fold(1..<(n - 1)), .node(n - 1)]) }
        if n >= 2 { candidates.append([.fold(0..<(n - 1)), .node(n - 1)]) }
        func width(_ items: [Item]) -> CGFloat {
            let drawn = items.reduce(CGFloat(0)) { sum, item in
                switch item {
                case .node(let i): sum + (i == n - 1 ? current : ancestorWidths[i])
                case .fold: sum + foldWidth
                }
            }
            return drawn + separatorWidth * CGFloat(items.count - 1)
        }
        let items = candidates.first { width($0) <= available } ?? candidates[candidates.count - 1]
        let others = width(items) - current
        return SpaceMapCrumbFit(items: items, currentWidth: max(min(current, available - others), 24))
    }

    private static func textWidth(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        ceil((text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width)
    }
}

// MARK: - Inspector

/// The fixed inspector strip in the map panel's top band (DESIGN.md §4.5): what the pointer rests on (or the last
/// selected row, or the folder itself), its full path head-truncated, and labeled ghost actions (hover wash, press,
/// capsule focus ring; no glass on glass). Full width, so it never resizes as its text changes; the text rolls to the
/// new target. Same anatomy, type and metrics as `GlintInspector(title:detail:path:actions:)`, which it does not use
/// yet because that recipe cannot anchor the "정보" popover on its own action button, always draws the divider (the
/// "작은 항목" and 기타 states have no actions) and lets an action label wrap in a narrow panel (requested).
///
/// The actions always carry their labels (§4.5: "라벨이 있는 plain 버튼", §13: no unlabelled icon buttons). They take
/// the longest labels that fit the room the strip has (measured): "Finder에서 보기" → "Finder" (§4.5's own short
/// labels), then "선택 해제" → "해제". In a narrow panel (`stacked`, the minimum window, SpaceMapMapLayout) they go
/// on a line of their own under the text, so the strip is taller but still one fixed size for every target.
private struct SpaceMapInspector: View {
    var stacked = false
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    @State private var showsInfo = false
    /// The strip's width (nil before the first layout: the full labels, refined at once).
    @State private var width: CGFloat?

    /// The actions' labels, longest first.
    enum Labels: CaseIterable {
        case full, short, shortest
    }

    /// One action: its full name (VoiceOver label and tooltip) and the label it draws at each length.
    struct Action: Identifiable {
        enum Kind { case select, deselect, open, finder, info }
        let kind: Kind
        var id: Kind { kind }

        var title: String {
            switch kind {
            case .select: L("선택", "Select")
            case .deselect: L("선택 해제", "Deselect")
            case .open: L("들어가기", "Open")
            case .finder: L("Finder에서 보기", "Show in Finder")
            case .info: L("정보", "Info")
            }
        }

        var symbol: String {
            switch kind {
            case .select: "checkmark.circle"
            case .deselect: "checkmark.circle.fill"
            case .open: "arrow.down.right.circle"
            case .finder: "folder"
            case .info: "info.circle"
            }
        }

        func label(_ labels: Labels) -> String {
            switch (kind, labels) {
            case (.finder, .short), (.finder, .shortest): "Finder"
            case (.deselect, .shortest): L("해제", "Unregister")
            default: title
            }
        }

        /// What a row of `actions` draws at `labels`: per button the ghost padding (2 × 8), the glyph (the folder is
        /// 2 pt wider), the Label's gap (8) and the text in the actions' font, a point of slack each; 2 pt between.
        static func width(_ actions: [Action], labels: Labels) -> CGFloat {
            let font = NSFont.systemFont(ofSize: 12, weight: .medium)
            let buttons = actions.reduce(CGFloat(0)) { sum, action in
                let text = ceil((action.label(labels) as NSString).size(withAttributes: [.font: font]).width)
                return sum + 16 + (action.kind == .finder ? 17 : 15) + 8 + text + 1
            }
            return buttons + 2 * CGFloat(max(actions.count - 1, 0))
        }
    }

    var body: some View {
        let store = model.spaceMap
        Group {
            if stacked {
                VStack(alignment: .leading, spacing: 3) { content(store) }
                    .padding(.top, 9)
                    .padding(.leading, GlintTheme.Space.l)
                    .padding(.trailing, GlintTheme.Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: SpaceMapMetrics.inspectorStackedHeight, alignment: .top)
                    // The one-line strip's corner (its capsule end), taller.
                    .glintGlassChrome(in: RoundedRectangle(cornerRadius: SpaceMapMetrics.inspectorHeight / 2,
                                                           style: .continuous))
            } else {
                HStack(spacing: 14) { content(store) }
                    .padding(.leading, GlintTheme.Space.l)
                    .padding(.trailing, GlintTheme.Space.s)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: SpaceMapMetrics.inspectorHeight)
                    .glintGlassChrome()
            }
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.micro), value: inspectorKey(store))
        .onChange(of: showsInfo) { _, shown in if !shown { store.dismissInfo() } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("인스펙터", "Inspector"))
    }

    /// The longest labels whose row fits the room the actions have: one line, what the text leaves at its 150 pt
    /// (the strip's padding, the divider and its spacing taken off); stacked, the strip's width inside its padding,
    /// plus the 8 pt the row takes back on its leading edge.
    private func labels(for list: [Action]) -> Labels {
        guard let width else { return .full }
        let inside = width - GlintTheme.Space.l - GlintTheme.Space.s
        let room = stacked ? inside + 8 : inside - SpaceMapMetrics.inspectorTextMinWidth - 29
        return Labels.allCases.first { Action.width(list, labels: $0) <= room } ?? .shortest
    }

    /// Text, then (one line) the divider and the actions, or (stacked) the actions under the text, their first glyph
    /// on the text's leading edge (the ghost buttons' own 8 pt inset taken back).
    @ViewBuilder private func content(_ store: SpaceMapStore) -> some View {
        if store.isSmallHovered, let small = smallBubble(store) {
            let pickedTail = small.picked > 0 ? L(" · 그중 \(SpaceMapText.count(small.picked))개 선택", " · Including \(SpaceMapText.count(small.picked)) selected") : ""
            textBlock(title: L("작은 항목 \(SpaceMapText.count(small.count))개 · \(SpaceMapText.size(small.bytes))\(pickedTail)", "\(SpaceMapText.count(small.count)) small items · \(SpaceMapText.size(small.bytes))\(pickedTail)"),
                      detail: L("지도에 그리기엔 작아요 · 목록에서 하나씩 볼 수 있어요", "Too small to draw · Review items in the list"), path: nil)
        } else if let node = store.inspectedNode {
            let isFolderItself = node.id == store.currentFolder?.id && store.hoveredNode == nil
            textBlock(title: "\(store.displayName(node)) · \(store.sizeText(node, in: store.selectionSizeTexts()))",
                      detail: detail(node, store: store, isFolderItself: isFolderItself),
                      path: store.path(of: node))
            if hasActions(node) {
                if !stacked { Rectangle().fill(p.hairlineStrong).frame(width: 1, height: 22) }
                let list = actionList(node, store: store, isFolderItself: isFolderItself)
                actions(list, node: node, store: store, labels: labels(for: list))
                    .layoutPriority(1)
                    .padding(.leading, stacked ? -8 : 0)
            }
        }
    }

    /// What the inspector shows, as one value: its text rolls when this changes.
    private func inspectorKey(_ store: SpaceMapStore) -> String {
        if store.isSmallHovered { return "small" }
        guard let node = store.inspectedNode else { return "none" }
        return "\(node.id).\(store.isSelected(node)).\(node.bytes)"
    }

    /// 선택 (or 선택 해제) and 들어가기 for a row of this level, then Finder and 정보 for anything real.
    private func actionList(_ node: MapNode, store: SpaceMapStore, isFolderItself: Bool) -> [Action] {
        var list: [Action] = []
        if !isFolderItself, store.canSelect(node) || store.isSelected(node) {
            list.append(Action(kind: store.isSelected(node) ? .deselect : .select))
        }
        if !isFolderItself, store.canOpen(node) { list.append(Action(kind: .open)) }
        list.append(Action(kind: .finder))
        list.append(Action(kind: .info))
        return list
    }

    private func actions(_ list: [Action], node: MapNode, store: SpaceMapStore, labels: Labels) -> some View {
        HStack(spacing: 2) {
            ForEach(list) { action in
                if action.kind == .info {
                    button(action, labels: labels) {
                        Task {
                            await store.showInfo(node)
                            showsInfo = store.info != nil
                        }
                    }
                    .popover(isPresented: $showsInfo, arrowEdge: .bottom) {
                        // Named after the node the info was loaded for: the inspector (and this button) follow the
                        // pointer, which may rest on another bubble or row by now.
                        if let info = store.info, let shown = store.infoNode {
                            // The size as the inspector and the list write it (a selected row's added-up form).
                            let size = info.allocatedBytes == shown.bytes
                                ? store.sizeText(shown, in: store.selectionSizeTexts()) : SpaceMapText.size(info.allocatedBytes)
                            SpaceMapInfoPopover(name: store.displayName(shown), info: info, size: size,
                                                isContainer: shown.kind.contains(.directory) || shown.kind.contains(.package),
                                                sizeNote: store.rootSizeNote(shown))
                        }
                    }
                } else {
                    button(action, labels: labels) {
                        switch action.kind {
                        case .select, .deselect: store.toggle(node)
                        case .open: store.open(node)
                        case .finder: Task { await store.revealInFinder(node) }
                        case .info: break
                        }
                    }
                }
            }
        }
        .fixedSize()
    }

    private func hasActions(_ node: MapNode) -> Bool {
        node.synthetic == nil && !node.kind.contains(.aggregate) && node.id != FileTree.none
    }

    private func smallBubble(_ store: SpaceMapStore) -> (count: Int, bytes: ByteCount, picked: Int)? {
        // The bubble the pointer rested on, from the cached layout of this level; `picked` = its members selected one
        // by one, or all of them through a selected ancestor (the bubble is drawn the same way, SpaceMapBubbles).
        for b in store.cachedBubbles() {
            if case .small(let count, let ids) = b.content {
                let covered = store.breadcrumbs.contains { store.selected.contains($0.id) }
                return (count, b.bytes, covered ? ids.count : ids.filter { store.selected.contains($0) }.count)
            }
        }
        return nil
    }

    /// The kind (or "지금 보는 폴더"), the item count of a folder, and why it is covered or protected. The volume root's
    /// "정리 가능 … 포함" is said once, in the header's facts right above (and in 정보), not again here.
    private func detail(_ node: MapNode, store: SpaceMapStore, isFolderItself: Bool) -> String {
        var parts: [String] = []
        if isFolderItself { parts.append(L("지금 보는 폴더", "Current folder")) } else { parts.append(SpaceMapText.kind(node)) }
        if node.kind.contains(.directory) || node.kind.contains(.aggregate) {
            parts.append(L("항목 \(SpaceMapText.count(node.itemCount))개", "\(SpaceMapText.count(node.itemCount)) items"))
        }
        if store.isCoveredBySelection(node) {
            parts.append(L("위 폴더와 함께 선택됨", "Selected with parent"))
        } else if let badge = SpaceMapText.protectionBadge(node), SpaceMapStore.isProtectedRow(node) {
            parts.append(badge)
        }
        return parts.joined(separator: " · ")
    }

    private func textBlock(title: String, detail: String, path: String?) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title)
                .font(GlintTheme.Typography.inspectorTitle)
                .monospacedDigit()
                .foregroundStyle(p.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
                .contentTransition(.numericText())
            HStack(spacing: 0) {
                Text(detail).lineLimit(1).layoutPriority(1)
                if let path {
                    Text(" · ")
                    Text(path).lineLimit(1).truncationMode(.head)
                }
            }
            .font(GlintTheme.Typography.captionNumeral)
            .foregroundStyle(p.textSecondary)
            .contentTransition(.numericText())
        }
        .frame(minWidth: SpaceMapMetrics.inspectorTextMinWidth, maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// A labelled ghost action. When it draws a shorter label, its full name stays its VoiceOver label and its tooltip.
    private func button(_ action: Action, labels: Labels, _ run: @escaping () -> Void) -> some View {
        let label = action.label(labels)
        return Button(action: run) {
            Label(label, systemImage: action.symbol)
                .font(GlintTheme.Typography.inspectorAction)
                .lineLimit(1)
                .fixedSize()
        }
        .buttonStyle(GlintGhostButtonStyle())
        .help(label == action.title ? "" : action.title)
        .accessibilityLabel(action.title)
    }
}

/// "정보": an in-app popover (no Finder Get Info Apple Event), system popover chrome, plain content.
/// The item count is a folder's or a package's (Finder's Get Info shows none for a file); the volume root's size says
/// it includes the purgeable space, as the header does.
private struct SpaceMapInfoPopover: View {
    let name: String
    let info: ItemInfo
    /// The size as the map writes it (`SpaceMapStore.sizeText`).
    let size: String
    var isContainer = true
    var sizeNote: String?
    @Environment(\.glintPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
            Text(info.path)
                .font(GlintTheme.Typography.path).foregroundStyle(p.textSecondary)
                .lineLimit(2).truncationMode(.head)
                .textSelection(.enabled)
            Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 6) {
                row(L("종류", "Kind"), info.kindDescription)
                row(L("크기", "Size"), [size, sizeNote].compactMap { $0 }.joined(separator: " · "))
                if isContainer { row(L("항목", "Items"), L("\(SpaceMapText.count(info.itemCount))개", "\(SpaceMapText.count(info.itemCount))")) }
                if let created = info.created { row(L("만든 날", "Created"), Self.date(created)) }
                if let modified = info.modified { row(L("수정한 날", "Modified"), Self.date(modified)) }
                if info.cloud != .local { row("iCloud", info.cloud == .synced ? L("동기화됨", "Synced") : L("iCloud에만 있음", "iCloud only")) }
            }
            if let reason = info.protection {
                Label(SpaceMapText.protectionSentence(reason), systemImage: "lock.fill")
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(GlintTheme.Space.l)
        .frame(width: SpaceMapMetrics.infoPopoverWidth, alignment: .leading)
        // A popover has no aurora behind it.
        .environment(\.glintHaloEnabled, false)
    }

    private func row(_ title: String, _ value: String) -> some View {
        GridRow {
            Text(title).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
            Text(value).font(GlintTheme.Typography.callout).monospacedDigit().foregroundStyle(p.textPrimary)
        }
    }

    static func date(_ d: Date) -> String {
        d.formatted(Date.FormatStyle(date: .numeric, time: .shortened).locale(GlintLanguage.locale))
    }
}
