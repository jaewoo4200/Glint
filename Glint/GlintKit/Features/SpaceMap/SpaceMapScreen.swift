import GlintCore
import SwiftUI

/// Root of the 공간 지도 module's detail column (research/design/DESIGN.md §4.5, §10.7, §10.8, §10.10, §10.12;
/// final-renders/spacelens-map-*). Routes the phase to its screen, presents the review sheet and publishes the map's
/// toolbar action (다시 계산, DESIGN.md §11). Screens read `SpaceMapStore` and call its methods only; the shell draws
/// the module's action bar from `ShellBarState.spaceMap(_:)` below.
struct SpaceMapScreen: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a
    /// 다시 계산 with a selection asks first (the new scan drops it), as 다른 위치 does.
    @State private var confirmsRescan = false

    /// The toolbar action this screen publishes (its id is its title).
    private static let rescanTitle = L("다시 계산", "Recalculate")

    var body: some View {
        let store = model.spaceMap
        Group {
            switch store.phase {
            case .idle: SpaceMapIdleView()
            case .scanning: SpaceMapScanningView()
            case .map: SpaceMapMapView()
            case .removing: SpaceMapRemovingView()
            case .done: SpaceMapDoneView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .sheet(item: Binding(get: { store.review }, set: { if $0 == nil { store.cancelReview() } }), onDismiss: {
            // The confirm closed the sheet with its plan; the move starts now that the sheet is gone, so the removing
            // screen, its bar and the emptied toolbar arrive in one transaction (DESIGN.md §4.4, §17.3) instead of
            // the map's bar trailing the sheet's fade over a screen that is already moving files.
            withAnimation(GlintTheme.Motion.morph(reduceMotion: a.reduceMotion)) { store.startAcceptedReview() }
        }) { review in
            SpaceMapReviewSheet(review: review)
                .environment(model)
                // A sheet has no aurora behind it: nothing in it draws a halo (DESIGN.md §17.8).
                .environment(\.glintHaloEnabled, false)
        }
        .onChange(of: store.phase, initial: true) { _, phase in
            if phase == .done { refreshDiskAfterHero() }
            // 다시 계산 is the map's toolbar action (DESIGN.md §11), ahead of the shell's [기록][설정]. A new scan drops
            // the selection, so with something selected it asks first (nothing is moved either way).
            model.setToolbarActions(phase == .map
                ? [ModuleToolbarAction(title: Self.rescanTitle, symbol: "arrow.clockwise", help: L("이 위치를 다시 재요", "Measure this location again")) {
                    if store.selected.isEmpty { store.startScan() } else { confirmsRescan = true }
                }]
                : [], for: .spaceMap)
        }
        .confirmationDialog(L("고른 항목을 두고 다시 계산할까요?", "Clear the selection and recalculate?"), isPresented: $confirmsRescan) {
            Button(L("다시 계산", "Recalculate")) { store.startScan() }
            Button(L("취소", "Cancel"), role: .cancel) {}
        } message: {
            Text(L("고른 항목 \(SpaceMapText.count(store.selected.count))개는 선택이 풀려요. 아무것도 옮기지 않아요.", "This clears \(SpaceMapText.count(store.selected.count)) selections. No files will move."))
        }
        // Only this module's slot, and only once the module is left: a quick switch away and back must not let this
        // (late) disappearance wipe what the new 공간 지도 screen just published. A dry run still out is dropped with
        // it, so no sheet opens over another module or greets the user when they come back.
        .onDisappear {
            guard model.selectedModule != .spaceMap else { return }
            model.setToolbarActions([], for: .spaceMap)
            // A confirm whose sheet had not finished closing still runs: the user said yes.
            store.startAcceptedReview()
            store.abandonReview()
        }
        .animation(GlintTheme.Motion.morph(reduceMotion: a.reduceMotion), value: store.phase)
        #if DEBUG
        .task {
            // Fake data only: `-GlintSpaceMapCapture <step>` for captures without Accessibility (SpaceMapCaptureHook.swift).
            guard model.mode == .fake, let step = SpaceMapCaptureHook.step() else { return }
            await SpaceMapCaptureHook.run(step, store: store)
        }
        #endif
    }

    /// The sidebar footer must change on the same screen as the result (DESIGN.md §10.1), after the hero's completion
    /// sequence (§7 완료: the disk bar shrinks last). No wait when the sequence does not play: Reduce Motion, or a
    /// return visit whose hero already played (SummaryHero `playID`). Not tied to this view: leaving the screen during
    /// the sequence still refreshes the footer.
    private func refreshDiskAfterHero() {
        let model = model
        let heroPlays = !a.reduceMotion
            && (model.spaceMap.report.map { !GlintRevealLedger.hasPlayed(SpaceMapDoneView.heroPlayID($0)) } ?? false)
        Task {
            if heroPlays { try? await Task.sleep(for: .seconds(GlintTheme.Motion.completionSequence)) }
            await model.refreshDisk()
        }
    }
}

// MARK: - Action bar (DESIGN.md §10.10), drawn by the shell

/// The bar for every phase: scanning [12초째 · 48%][중지], map [selection][모두 해제][휴지통으로 옮기기 X GB],
/// removing [progress], done [X GB 옮김][지도로 돌아가기][완료]. Idle has the hero instead of a bar. The scanning
/// summary is status (time and share), not a copy of the counters panel beside the ring. Keys (the pill is the
/// visible control that answers them, §9): 중지 = Esc, 휴지통으로 옮기기 = ⌘⌫, 완료 = Return. With nothing selected
/// the map's pills are disabled (each pill on its own, the summary stays readable); while the dry-run plan is built
/// the primary shows its spinner and ignores presses, so the sheet is never requested twice, and 모두 해제 stays live
/// (the store plans the selection the sheet will show again, or opens none when it was emptied).
extension ShellBarState {
    /// ⌘⌫, the Trash key of Finder.
    static let spaceMapTrashShortcut = KeyboardShortcut(.delete, modifiers: .command)

    static func spaceMap(_ model: AppModel) -> ShellBarState? {
        let store = model.spaceMap
        switch store.phase {
        case .idle:
            return nil
        case .scanning:
            return ShellBarState(lead: "", live: { now in
                let progress = store.progress
                let tail: String
                if let fraction = store.scanFraction {
                    tail = "\(Int(fraction * 100))%"
                } else if let unreadable = progress?.unreadable, unreadable > 0 {
                    tail = L("읽지 못한 폴더 \(SpaceMapText.count(unreadable))개", "\(SpaceMapText.count(unreadable)) unreadable folders")
                } else {
                    tail = L("폴더 \(SpaceMapText.count(progress?.directories ?? 0))개 읽음", "Read \(SpaceMapText.count(progress?.directories ?? 0)) folders")
                }
                return (L("\(SpaceMapText.count(store.scanElapsedSeconds(now: now)))초째", "\(SpaceMapText.count(store.scanElapsedSeconds(now: now)))s elapsed"), tail)
            }, secondary: GlintBarAction(title: L("중지", "Stop"), symbol: "stop.fill", shortcut: .cancelAction) { store.cancelScan() })
        case .map:
            let count = store.selected.count
            let busy = store.isPreparingReview
            let protectedCount = store.protectedRows.count
            let lead = count == 0 ? L("고른 항목 없음", "Nothing selected") : L("\(store.selectionIsFolders ? "폴더" : "항목") \(SpaceMapText.count(count))개 선택", "\(store.selectionIsFolders ? "Folders" : "Items") · \(SpaceMapText.count(count)) selected")
            let tail = busy ? L("확인하는 중", "Checking")
                : protectedCount > 0 ? L("보호된 항목 \(SpaceMapText.count(protectedCount))개", "\(SpaceMapText.count(protectedCount)) protected items")
                : (count == 0 ? L("목록이나 지도에서 골라 주세요", "Select items on the map or in the list") : nil)
            // The selection stays live while the plan is built: a change is planned again before the sheet opens.
            return ShellBarState(lead: lead, tail: tail,
                                 secondary: GlintBarAction(title: L("모두 해제", "Deselect All"), isEnabled: count > 0) { store.clearSelection() },
                                 primary: GlintBarAction(title: L("휴지통으로 옮기기", "Move to Trash"), amount: SpaceMapText.size(store.selectedBytesTotal),
                                                         symbol: "trash", shortcut: spaceMapTrashShortcut,
                                                         isEnabled: count > 0, isBusy: busy) { Task { await store.prepareReview() } })
        case .removing:
            let progress = store.removingProgress
            return ShellBarState(lead: L("휴지통으로 옮기는 중", "Moving to Trash"),
                                 tail: L("\(SpaceMapText.count(progress?.total ?? 0))개 중 \(SpaceMapText.count(progress?.completed ?? 0))개", "\(SpaceMapText.count(progress?.completed ?? 0)) of \(SpaceMapText.count(progress?.total ?? 0))"))
        case .done:
            let failed = store.failedResults.count + store.skippedAtReview.count
            return ShellBarState(lead: L("\(SpaceMapText.size(store.report?.trashedBytes ?? 0)) 옮김", "Moved \(SpaceMapText.size(store.report?.trashedBytes ?? 0))"),
                                 tail: failed > 0 ? L("\(SpaceMapText.count(failed))개 옮기지 않음", "\(SpaceMapText.count(failed)) not moved") : L("휴지통에서 되돌릴 수 있어요", "Restore from Trash"),
                                 secondary: GlintBarAction(title: L("지도로 돌아가기", "Back to Map"), symbol: "circle.hexagongrid") { store.backToMap() },
                                 primary: GlintBarAction(title: L("완료", "Done"), shortcut: .defaultAction) { store.startOver() })
        }
    }
}

// MARK: - Idle

private extension VerticalAlignment {
    /// The start screen's title line: the target panel's top edge sits on it.
    nonisolated enum SpaceMapTitleTop: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[.top] }
    }

    nonisolated static let spaceMapTitleTop = VerticalAlignment(SpaceMapTitleTop.self)
}

/// 시작: eyebrow, title, what the map does, the target chooser, the hero (DESIGN.md §10.2). Same composition (and top
/// inset) as every module's start screen, so a module switch changes the words, not the layout. At the minimum window
/// (§11, 900 pt) the hero column and the 340 pt target panel no longer fit side by side: the panel gives up width
/// first (to 280 pt), then the keycap hint its detail line (never its key or its label), then the panel moves under
/// the column (SpaceMapIdleArrangement). The screen scrolls when a short window cannot hold it, so nothing is
/// squeezed or cut.
struct SpaceMapIdleView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    private let facts: [(symbol: String, title: String, detail: String)] = [
        ("circle.hexagongrid", L("크기만큼 그려요", "Sized by disk usage"), L("큰 폴더일수록 큰 거품", "Larger bubbles mean larger folders")),
        ("cursorarrow.click.2", L("들어가 보며 찾아요", "Explore folders"), L("두 번 클릭하면 폴더 안으로", "Double-click a folder to open it")),
        ("lock", L("보호된 항목은 그대로", "Protected items stay in place"), L("시스템 · 보관함은 고를 수 없어요", "System and Library are protected")),
        ("trash", L("휴지통으로만 옮겨요", "Move to Trash only"), L("확인한 다음, 되돌릴 수 있게", "Review first, restore later")),
    ]

    var body: some View {
        let store = model.spaceMap
        ScrollView {
            SpaceMapIdleArrangement.standard {
                heroColumn(store)
                SpaceMapTargetPanel()
            }
            .padding(.horizontal, GlintTheme.Space.contentInset)
            .padding(.top, GlintTheme.Space.heroTop)
            .padding(.bottom, GlintTheme.Space.actionBarReserve)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .task { if store.targets.isEmpty { await store.refreshTargets() } }
    }

    private func heroColumn(_ store: SpaceMapStore) -> some View {
        // The title's own top edge, under its padding (alignment closures are nonisolated: pass a plain value).
        let titleInset = GlintTheme.Space.m
        return VStack(alignment: .leading, spacing: 0) {
            GlintEyebrow(ko: L("공간 지도", "Space Map"), en: "space map")
            Text(L("무엇이 공간을 차지하는지\n한눈에 봐요", "See what takes\nup space"))
                .font(GlintTheme.Typography.display)
                .foregroundStyle(p.textPrimary)
                .lineSpacing(4)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, titleInset)
                .alignmentGuide(.spaceMapTitleTop) { $0[.top] + titleInset }
            Text(L("폴더와 파일을 크기만큼의 거품으로 그려요.\n큰 것부터 들어가 보고, 고른 항목은 확인한 다음 휴지통으로 옮겨요.", "Each bubble represents the size of a file or folder.\nExplore the largest first, then confirm what goes to Trash."))
                .font(GlintTheme.Typography.body)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, GlintTheme.Space.l)
            LazyVGrid(columns: [GridItem(.flexible(), alignment: .topLeading), GridItem(.flexible(), alignment: .topLeading)],
                      alignment: .leading, spacing: GlintTheme.Space.l) {
                ForEach(facts, id: \.title) { fact in
                    HStack(alignment: .top, spacing: GlintTheme.Space.m) {
                        // Straight on the aurora: the raised chip, not a sunken square that vanishes there.
                        GlintIconWell(symbol: fact.symbol, onSky: true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(fact.title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                            Text(fact.detail).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                        }
                        .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.top, GlintTheme.Space.xxl)
            if let failure = store.failure {
                Label(SpaceMapText.scanFailure(failure), systemImage: "exclamationmark.circle.fill")
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, GlintTheme.Space.xl)
            }
            HStack(spacing: GlintTheme.Space.xl) {
                HeroScanButton(title: L("지도 그리기", "Map Disk"), detail: heroDetail(store), scopeCount: 1,
                               hint: L("고른 위치의 폴더 크기를 잽니다. 지우기 전에 확인을 받아요.", "Measure folders at this location. You confirm before removal.")) { store.startScan() }
                    .fixedSize()
                    .disabled(store.chosenTarget == nil)
                    .accessibilityValue(heroDetail(store))
                // The detail line goes first when the column is narrow; the key and its label always stay.
                ViewThatFits(in: .horizontal) {
                    GlintKeycapHint(key: "⏎", text: L("Return 키로 시작", "Press Return to start"), detail: L("확인하기 전에는 아무것도 지우지 않아요", "Nothing is removed without your approval"))
                        .fixedSize()
                    GlintKeycapHint(key: "⏎", text: L("Return 키로 시작", "Press Return to start"))
                        .fixedSize()
                }
            }
            .padding(.top, GlintTheme.Space.xxxl)
        }
    }

    private func heroDetail(_ store: SpaceMapStore) -> String {
        if let folder = store.chosenFolder { return SpaceMapStore.folderTitle(folder) }
        return store.chosenTarget?.name ?? ""
    }
}

/// The start screen's two blocks (DESIGN.md §10.2, §11): the hero column (up to 560 pt) and the target panel at the
/// trailing edge, its top on the title line, at least `gap` apart, while both fit; the panel narrows from 340 to
/// 280 pt before the column gives up the room its hero row needs (`columnNeeds`, the capsule and the full keycap
/// hint). Below `columnMin` + gap + 280 the panel moves under the column (`stackGap` below it), at the column's
/// width. Reads only the width it is offered, so the choice never waits for a measurement pass and never flickers on
/// resize. At the default window: column 508 (the hero row with the full hint), panel 336, 64 apart.
struct SpaceMapIdleArrangement: Layout {
    var gap: CGFloat
    var stackGap: CGFloat
    var columnMax: CGFloat
    var columnNeeds: CGFloat
    var columnMin: CGFloat
    var panelMax: CGFloat
    var panelMin: CGFloat

    /// The start screen's sizes (DESIGN.md §6, §10.2).
    @MainActor static var standard: SpaceMapIdleArrangement {
        SpaceMapIdleArrangement(gap: 2 * GlintTheme.Space.xxxl, stackGap: GlintTheme.Space.xxxl,
                                columnMax: SpaceMapMetrics.idleColumnMaxWidth,
                                columnNeeds: SpaceMapMetrics.idleColumnNeeds, columnMin: SpaceMapMetrics.idleColumnMin,
                                panelMax: GlintTheme.Size.targetPanelWidth, panelMin: SpaceMapMetrics.targetPanelMinWidth)
    }

    struct Plan: Equatable {
        var sideBySide: Bool
        var column: CGFloat
        var panel: CGFloat
    }

    func plan(width: CGFloat) -> Plan {
        if width >= columnMin + gap + panelMin {
            let panel = min(panelMax, max(panelMin, width - gap - columnNeeds))
            return Plan(sideBySide: true, column: min(columnMax, width - gap - panel), panel: panel)
        }
        let column = min(columnMax, width)
        return Plan(sideBySide: false, column: column, panel: column)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let width = proposal.width ?? (columnNeeds + gap + panelMax)
        let plan = plan(width: width)
        let column = subviews[0].sizeThatFits(ProposedViewSize(width: plan.column, height: nil))
        let panel = subviews[1].sizeThatFits(ProposedViewSize(width: plan.panel, height: nil))
        if plan.sideBySide {
            let panelTop = titleTop(subviews[0], width: plan.column)
            return CGSize(width: width, height: max(column.height, panelTop + panel.height))
        }
        return CGSize(width: width, height: column.height + stackGap + panel.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let plan = plan(width: bounds.width)
        let columnProposal = ProposedViewSize(width: plan.column, height: nil)
        let panelProposal = ProposedViewSize(width: plan.panel, height: nil)
        subviews[0].place(at: bounds.origin, anchor: .topLeading, proposal: columnProposal)
        if plan.sideBySide {
            // The panel's top edge meets the title line, not an arbitrary offset under the eyebrow.
            let top = titleTop(subviews[0], width: plan.column)
            subviews[1].place(at: CGPoint(x: bounds.maxX - plan.panel, y: bounds.minY + top), anchor: .topLeading,
                              proposal: panelProposal)
        } else {
            let columnHeight = subviews[0].sizeThatFits(columnProposal).height
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + columnHeight + stackGap), anchor: .topLeading,
                              proposal: panelProposal)
        }
    }

    /// The hero column's title line (its `spaceMapTitleTop` guide).
    private func titleTop(_ column: LayoutSubview, width: CGFloat) -> CGFloat {
        column.dimensions(in: ProposedViewSize(width: width, height: nil))[.spaceMapTitleTop]
    }
}

/// "지도 그릴 곳": every browsable volume with its usage and what Glint may do there, plus a folder of your choice.
struct SpaceMapTargetPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.spaceMap
        VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
            HStack {
                Text(L("지도 그릴 곳", "Map location")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer()
                GlintBadge(text: L("\(SpaceMapText.count(store.targets.count))개", "\(SpaceMapText.count(store.targets.count))"))
            }
            .padding(.horizontal, GlintTheme.Space.s)
            .padding(.bottom, GlintTheme.Space.xs)
            if store.targets.isEmpty {
                Text(L("볼륨을 찾는 중이에요.", "Finding volumes…")).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                    .padding(.horizontal, GlintTheme.Space.s)
            }
            ForEach(store.targets) { target in
                SpaceMapTargetRow(target: target,
                                  isChosen: store.chosenTarget?.id == target.id && store.chosenFolder == nil,
                                  holdsFolder: store.chosenTarget?.id == target.id && store.chosenFolder != nil) {
                    store.choose(target)
                }
            }
            GlintHairline()
                .padding(.vertical, GlintTheme.Space.xs)
                .padding(.horizontal, GlintTheme.Space.s)
            if let folder = store.chosenFolder {
                HStack(spacing: 10) {
                    SpaceMapRadio(on: true)
                    Image(systemName: "folder").font(GlintTheme.Typography.glyphWell).foregroundStyle(p.textSecondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(SpaceMapStore.folderTitle(folder)).font(GlintTheme.Typography.body.weight(.semibold))
                            .foregroundStyle(p.textPrimary)
                        Text(folder.path(percentEncoded: false))
                            .font(GlintTheme.Typography.path).foregroundStyle(p.textSecondary)
                            .lineLimit(1).truncationMode(.head)
                    }
                    Spacer(minLength: 4)
                    Button { store.clearFolder() } label: {
                        Image(systemName: "xmark").font(GlintTheme.Typography.glyphInline)
                    }
                    .buttonStyle(GlintInlineButtonStyle())
                    .accessibilityLabel(L("고른 폴더 지우기", "Clear folder choice"))
                }
                .padding(.vertical, 10)
                .padding(.horizontal, GlintTheme.Space.s)
                .background {
                    // The chosen folder is the panel's selected row, drawn as the row chrome draws one (GlintRowChrome,
                    // private to the design system): accentSoft, concentric with the panel like the volume rows above,
                    // and under Increase Contrast a control-strength edge, since a fill alone is no edge there. Not a
                    // row button: the row only shows the choice, and its 지우기 is a button of its own.
                    let shape = ConcentricRectangle(corners: .concentric(minimum: .fixed(GlintTheme.Radius.row)))
                    ZStack {
                        shape.fill(p.accentSoft)
                        if a.increaseContrast { shape.stroke(p.controlStroke, lineWidth: 2).clipShape(shape) }
                    }
                }
                .accessibilityElement(children: .contain)
            }
            HStack(spacing: GlintTheme.Space.s) {
                Button { Task { await store.chooseFolder() } } label: {
                    Label(L("폴더 선택…", "Choose Folder…"), systemImage: "folder.badge.plus")
                }
                .buttonStyle(GlintInlineButtonStyle())
                Text(L("한 폴더만 그리면 더 빨라요", "Mapping one folder is faster"))
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
            }
            .padding(.horizontal, GlintTheme.Space.s)
            .padding(.top, GlintTheme.Space.xs)
            if model.fullDiskAccess != .granted {
                Label(L("전체 디스크 접근 권한이 없으면 일부 폴더는 크기만 보여요", "Without Full Disk Access some folders only show their size"), systemImage: "info.circle")
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                    .padding(.horizontal, GlintTheme.Space.s)
                    .padding(.top, GlintTheme.Space.xs)
            }
        }
        .padding(GlintTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}

/// One volume: radio, name, deletion badge, usage bar, free / total, and why it is limited. The whole row is the
/// choice (GlintRowButtonStyle: hover frost, press, row focus ring; chosen = accentSoft).
private struct SpaceMapTargetRow: View {
    let target: ScanTarget
    let isChosen: Bool
    let holdsFolder: Bool
    let choose: () -> Void
    @Environment(\.glintPalette) private var p

    var body: some View {
        let policy = SpaceMapText.policy(target.deletion)
        Button(action: choose) {
            HStack(alignment: .top, spacing: 10) {
                SpaceMapRadio(on: isChosen).padding(.top, 1)
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: target.isRootFileSystem ? "internaldrive" : "externaldrive")
                            .font(GlintTheme.Typography.glyphRow).foregroundStyle(p.textSecondary)
                        Text(target.name).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        GlintBadge(text: policy.badge, symbol: policy.symbol)
                    }
                    if let usage = target.usage {
                        StorageBar(segments: [
                            .init(kind: .used, value: Double(usage.used), label: L("사용 중", "In use"), valueText: SpaceMapText.size(usage.used)),
                            .init(kind: .purgeable, value: Double(usage.purgeable), label: L("정리 가능", "Purgeable"), valueText: SpaceMapText.size(usage.purgeable)),
                            .init(kind: .free, value: Double(usage.free), label: L("남음", "Left"), valueText: SpaceMapText.size(usage.free)),
                        ], height: 5, hatchPurgeable: false)
                        HStack(spacing: 0) {
                            Text(SpaceMapText.size(usage.free)).font(GlintTheme.Typography.captionNumeral.weight(.semibold))
                                .foregroundStyle(p.textPrimary)
                            Text(L(" 사용 가능", " available")).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                            Spacer()
                            Text("/ \(SpaceMapText.size(usage.total))").font(GlintTheme.Typography.captionNumeral)
                                .foregroundStyle(p.textSecondary)
                        }
                    }
                    if let reason = policy.reason {
                        Text(reason).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                    }
                    if holdsFolder {
                        Text(L("고른 폴더가 이 볼륨에 있어요", "The selected folder is on this volume")).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                    }
                }
            }
            .padding(.vertical, 10)
            .padding(.horizontal, GlintTheme.Space.s)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle(isSelected: isChosen))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(target.name)
        .accessibilityValue([isChosen ? L("선택됨", "Selected") : L("선택 안 됨", "Not selected"), policy.badge, policy.reason]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(isChosen ? [.isButton, .isSelected] : .isButton)
    }
}

/// Radio mark for the target chooser (same strengths as the checkbox: control stroke off, accent fill on). The dot
/// grows in and the fill crossfades over the include-toggle time (DESIGN.md §7, 0.18 s; Reduce Motion: at once).
struct SpaceMapRadio: View {
    let on: Bool
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        ZStack {
            Circle().fill(p.raised)
            Circle().strokeBorder(p.controlStroke, lineWidth: a.increaseContrast ? 1.5 : 1.25)
            Circle().fill(p.accentFill).opacity(on ? 1 : 0)
            Circle().strokeBorder(p.accentEdge, lineWidth: 1).opacity(on ? 1 : 0)
            Circle().fill(p.onAccent).frame(width: 6, height: 6)
                .scaleEffect(on ? 1 : 0.2)
                .opacity(on ? 1 : 0)
        }
        .frame(width: GlintTheme.Size.checkbox, height: GlintTheme.Size.checkbox)
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: on)
        .accessibilityHidden(true)
    }
}

// MARK: - Scanning

/// 스캔 중: a whole volume fills one arc by bytes against what it measures toward (used + purgeable, the size the
/// volume root will read on the map, said under the ring); a folder (or a volume whose usage could not be read) has no
/// total, so its ring is indeterminate: no fill, the comet orbits the whole track (DESIGN.md §10.9, §13: an arc eased
/// by time showed unfinished work as nearly done). Live counters, nothing deleted yet. Numbers roll as they change.
/// At the minimum window (§11) the counters panel narrows (360 → 260 pt), the title steps down a size before it is
/// cut, and the ring moves closer to the column (56 → 32 pt) rather than pushing the sidebar out.
struct SpaceMapScanningView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        ViewThatFits(in: .horizontal) {
            content(gap: GlintTheme.Size.heroGap)
            content(gap: GlintTheme.Space.xxxl)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }

    private func content(gap: CGFloat) -> some View {
        let store = model.spaceMap
        let progress = store.progress
        let bytes = ByteCountText.split(progress?.allocatedBytes ?? 0)
        let roll: Animation? = a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress)
        let fraction = store.scanFraction
        return HStack(alignment: .center, spacing: gap) {
            // One ring for both: the arc interpolates over Motion.progress; without a total the comet orbits instead,
            // and Reduce Motion (or an inactive window) leaves a still quarter arc while the centre says "재는 중".
            ScanProgressRing(segments: [fraction ?? 0], diameter: GlintTheme.Size.progressRing,
                             lineWidth: GlintTheme.Size.progressRingLine, sweeping: true, indeterminate: fraction == nil) {
                ringCenter(bytes: bytes, detail: ringDetail(fraction, total: store.scanTotalBytes), roll: roll,
                           key: progress?.allocatedBytes)
            }
            VStack(alignment: .leading, spacing: 0) {
                // Secondary ink: this column sits on the vivid sky outside the quiet zone, where accentText measures
                // 3.6-3.8 (DESIGN.md §3.2).
                GlintEyebrow(ko: L("지도 그리는 중", "Mapping disk"), en: "scanning")
                Text(L("\(store.mapTitle) 크기를 재는 중", "Measuring \(store.mapTitle)"))
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    // 28 → 22.4 pt before a long name is cut in the middle.
                    .minimumScaleFactor(0.8)
                    .truncationMode(.middle)
                    .padding(.top, GlintTheme.Space.s)
                // A folder scan names the folder (head-truncated); a whole volume needs no "/" line under its name.
                if let folder = store.chosenFolder {
                    Text(folder.path(percentEncoded: false))
                        .font(GlintTheme.Typography.path)
                        .foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .padding(.top, GlintTheme.Space.s)
                }
                Text(L("아직 아무것도 지우지 않아요. 다 잰 다음 지도로 보여 드릴게요.", "Nothing will be removed. The map appears after measurement."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, GlintTheme.Space.s)
                VStack(spacing: 0) {
                    counter("doc", L("파일", "Files"), L("\(SpaceMapText.count(progress?.files ?? 0))개", "\(SpaceMapText.count(progress?.files ?? 0))"))
                    GlintHairline()
                    counter("folder", L("폴더", "Folder"), L("\(SpaceMapText.count(progress?.directories ?? 0))개", "\(SpaceMapText.count(progress?.directories ?? 0))"))
                    GlintHairline()
                    counter("internaldrive", L("크기", "Size"), SpaceMapText.size(progress?.allocatedBytes ?? 0))
                    if let unreadable = progress?.unreadable, unreadable > 0 {
                        GlintHairline()
                        counter("lock", L("읽지 못한 폴더", "Unreadable folders"), L("\(SpaceMapText.count(unreadable))개", "\(SpaceMapText.count(unreadable))"))
                    }
                }
                .padding(.horizontal, GlintTheme.Space.panelPadding)
                .padding(.vertical, GlintTheme.Space.xs)
                .frame(minWidth: SpaceMapMetrics.counterPanelMinWidth, maxWidth: SpaceMapMetrics.counterPanelWidth)
                .glintPanel()
                .animation(roll, value: progress)
                .padding(.top, GlintTheme.Space.xxl)
            }
            .frame(minWidth: SpaceMapMetrics.counterPanelMinWidth, maxWidth: SpaceMapMetrics.runColumnMaxWidth,
                   alignment: .leading)
        }
    }

    /// "약 377 GB 중 48%": the share, and the size it is a share of (used + purgeable, so the measured size may pass
    /// the legend's "사용 중" without contradicting it); a folder scan has no total and says "재는 중".
    private func ringDetail(_ fraction: Double?, total: ByteCount?) -> String {
        guard let fraction else { return L("재는 중", "Measuring") }
        guard let total else { return "\(Int(fraction * 100))%" }
        return L("약 \(SpaceMapText.size(total)) 중 \(Int(fraction * 100))%", "About \(Int(fraction * 100))% of \(SpaceMapText.size(total))")
    }

    /// The measured size and the share roll as they change; scoped here so the ring's comet never rides the animation.
    /// The ring has no panel behind it (vivid sky), so its text is primary or secondary ink, never accentText (§3.2).
    private func ringCenter(bytes: (value: String, unit: String), detail: String, roll: Animation?, key: ByteCount?) -> some View {
        VStack(spacing: 4) {
            GlintNumeral(value: bytes.value, unit: bytes.unit, size: .ring)
            Text(L("지금까지 잰 크기", "Measured so far")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
            Text(detail)
                .font(GlintTheme.Typography.numeralInline).foregroundStyle(p.textSecondary)
                .contentTransition(.numericText())
        }
        .animation(roll, value: key)
    }

    private func counter(_ symbol: String, _ title: String, _ value: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).font(GlintTheme.Typography.glyphWell).foregroundStyle(p.textSecondary).frame(width: 20)
            Text(title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
            Spacer()
            Text(value).font(GlintTheme.Typography.bodyNumeral).foregroundStyle(p.textPrimary)
                .contentTransition(.numericText())
        }
        .frame(height: 40)
        .accessibilityElement(children: .combine)
    }
}
