import GlintCore
import SwiftUI

/// 점검 결과 (research/design/final-renders/smartcare-results-*, DESIGN.md §10.3, §17): the hero "확보 가능" numeral and one
/// tile per scan area in a 3-column grid; the last row's spare columns carry the "정리하면" projection (free space
/// after the run, the disk bar with 그중 선택), so the grid's spare height shows data instead of bare sky. While the
/// run is underway the same screen shows per-area progress and keeps the plan's total as its hero.
///
/// Motion (§7): the tiles and the panel arrive on the reveal stagger (`glintReveal`, one ledger token per scan, so a
/// return visit through the sidebar, results -> running, a resize or the scroll fallback show them at rest); an
/// include toggle is one 0.18 s transaction scoped to its tile (surface cross-fade, shadow lift-off, numeral dim)
/// while the hero, the counts and the projection roll their digits keyed on the selection. Reduce Motion: one
/// simultaneous fade, values swapped.
struct CheckupResultsView: View {
    @AppStorage("privacy.hidePaths") private var maskPaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    private var hidePaths: Bool { maskPaths || sharing }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The detail column's width: decides whether the projection beside the last row's tile stacks its header.
    @State private var columnWidth: CGFloat = 0

    private static let columns = 3
    private static let tileHeight: CGFloat = 176
    /// Two grid columns narrower than this cramp the projection's one-line header; it then stacks (eyebrow, numeral,
    /// bar, one fact line) and stays beside the tile, so the grid keeps two rows at every window width.
    private static let inlinePanelMinWidth: CGFloat = 520

    var body: some View {
        let store = model.checkup
        // Meant to fit the default window without scrolling (not yet checked in a render); a short window scrolls the
        // same content instead of sliding the second row under the bar.
        ViewThatFits(in: .vertical) {
            content(store, scrolls: false)
            ScrollView { content(store, scrolls: true) }
                .scrollEdgeEffectStyle(.soft, for: .bottom)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { columnWidth = $0 }
    }

    /// One entrance per result set: the scan that made these tiles.
    private func revealToken(_ store: CheckupStore) -> String {
        "checkup.results.\(store.startedAt?.timeIntervalSinceReferenceDate ?? 0)"
    }

    private func content(_ store: CheckupStore, scrolls: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            header(store, running: store.phase == .running)
            grid(store, scrolls: scrolls)
                .padding(.top, GlintTheme.Space.xxxl)
        }
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, GlintTheme.Space.l)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Header

    private func header(_ store: CheckupStore, running: Bool) -> some View {
        // Running keeps the plan's total as the hero (what is being cleaned), so results -> running never drops to 0 B;
        // the done screen then counts the cleaned size up from zero.
        let value = running ? (store.activePlan?.estimatedBytes ?? store.runnableBytes) : store.runnableBytes
        let parts = ByteCountText.split(value)
        let count = running ? (store.activePlan?.itemCount ?? store.runnableCount) : store.runnableCount
        let countsOnly = value == 0 && count > 0
        let progress = running ? store.runningProgress : nil
        let heading = model.clutter.lastScanFocused
            ? L("점검 결과 · 잡동사니 빠른 검사", "Checkup · Quick clutter scan") : L("점검 결과", "Checkup results")
        return HStack(alignment: .bottom, spacing: GlintTheme.Space.xl) {
            VStack(alignment: .leading, spacing: 0) {
                GlintEyebrow(ko: running ? L("점검 실행 중", "Running Checkup") : heading, en: running ? "running" : "results")
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    GlintNumeral(value: countsOnly ? CheckupCopy.count(count) : parts.value,
                                 unit: countsOnly ? L("개", " items") : parts.unit, size: .hero)
                    Text(running ? L("처리하는 중", "Processing") : (countsOnly ? L("실행 가능", "Ready") : L("정리 가능", "Purgeable")))
                        .font(GlintTheme.Typography.title)
                        .foregroundStyle(p.textPrimary)
                }
            }
            // The hero rolls its digits (GlintNumeral's numeric transition) in the toggle's transaction; while running
            // it holds the plan's total, so nothing here moves.
            .animation(CheckupMotion.toggle(a.reduceMotion), value: value)
            Spacer(minLength: 0)
            // Only the counts roll, each keyed on its own number; the path and the scan line beside them just swap
            // (a path changes on every item and must never roll like digits).
            VStack(alignment: .trailing, spacing: 3) {
                if let progress {
                    Text(L("항목 \(CheckupCopy.count(progress.total))개 중 \(CheckupCopy.count(progress.completed))개 끝남", "\(CheckupCopy.count(progress.completed)) of \(CheckupCopy.count(progress.total)) items complete"))
                        .font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                        .contentTransition(.numericText(value: Double(progress.completed)))
                        .animation(CheckupMotion.progress(a.reduceMotion), value: progress.completed)
                    // A stage waiting for a disposal started on a module's screen names it in place of the path.
                    Text(hidePaths ? L("경로 가림", "Hidden path") : store.waitingFor.map { CheckupCopy.waiting(for: $0) } ?? CheckupCopy.path(progress.currentPath))
                        .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                        .lineLimit(1).truncationMode(.head)
                        .frame(maxWidth: 320, alignment: .trailing)
                } else {
                    let total = CheckupStore.Area.allCases.count
                    Text(L("\(total)개 중 \(store.includedAreaCount)개 포함 · 항목 \(CheckupCopy.count(store.runnableCount))개", "\(store.includedAreaCount) of \(total) included · \(CheckupCopy.count(store.runnableCount)) items"))
                        .font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                        .contentTransition(.numericText())
                        .animation(CheckupMotion.toggle(a.reduceMotion), value: CheckupSelection(store))
                    Text(CheckupCopy.scannedLine(finishedAt: store.finishedAt, duration: store.scanDuration))
                        .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                }
            }
            .monospacedDigit()
            .padding(.bottom, 12)
        }
    }

    // MARK: Grid

    private func grid(_ store: CheckupStore, scrolls: Bool) -> some View {
        let tiles = store.tiles
        let rows = stride(from: 0, to: tiles.count, by: Self.columns).map { Array(tiles[$0..<min($0 + Self.columns, tiles.count)]) }
        let spare = rows.last.map { Self.columns - $0.count } ?? 0
        // Four areas in three columns: the projection always takes the last row's two spare columns, at the tiles'
        // height (stacked when those two columns are narrow), so the panel never moves between rows on a resize or
        // on the first width measurement. Only a full last row would push it onto a row of its own.
        let inline = spare >= 2
        let token = revealToken(store)
        // The scroll fallback reveals without the blur (an offscreen pass per tile while scrolling content moves).
        let blurs = !scrolls
        return Grid(alignment: .topLeading, horizontalSpacing: GlintTheme.Space.gridGap, verticalSpacing: GlintTheme.Space.gridGap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, row in
                GridRow(alignment: .top) {
                    ForEach(Array(row.enumerated()), id: \.element.id) { c, tile in
                        tileCell(tile, store)
                            .glintReveal(index: r * Self.columns + c, token: token, blurs: blurs)
                    }
                    if inline, r == rows.count - 1,
                       let panel = projection(store, stacked: !panelFitsBeside(spare: spare), minHeight: Self.tileHeight) {
                        panel
                            .gridCellColumns(spare)
                            .glintReveal(index: tiles.count, token: token, blurs: blurs)
                    }
                }
            }
            if !inline, let panel = projection(store, stacked: false, minHeight: nil) {
                GridRow {
                    panel
                        .gridCellColumns(Self.columns)
                        .glintReveal(index: tiles.count, token: token, blurs: blurs)
                }
            }
        }
    }

    /// Whether `spare` grid columns give the projection's one-line header room (unknown width: assume they do).
    private func panelFitsBeside(spare: Int) -> Bool {
        guard columnWidth > 0 else { return true }
        let gap = GlintTheme.Space.gridGap
        let content = columnWidth - 2 * GlintTheme.Space.contentInset
        let column = (content - gap * CGFloat(Self.columns - 1)) / CGFloat(Self.columns)
        return column * CGFloat(spare) + gap * CGFloat(spare - 1) >= Self.inlinePanelMinWidth
    }

    /// "정리하면": the start-up disk now and after the run (GB = bytes / 1e9, the sidebar footer's unit), with the
    /// purgeable part as its own segment so the bar adds up to the footer's. While running it holds the plan's total:
    /// the live selection shrinks as items go, the disk is re-read only when the run ends.
    private func projection(_ store: CheckupStore, stacked: Bool, minHeight: CGFloat?) -> GlintProjectionPanel? {
        guard let usage = model.startupDisk?.usage else { return nil }
        let selected = store.phase == .running ? (store.activePlan?.estimatedBytes ?? 0) : store.runnableBytes
        return GlintProjectionPanel(usedGB: Self.gb(usage.used), selectedGB: Self.gb(selected), freeGB: Self.gb(usage.free),
                                    purgeableGB: Self.gb(usage.purgeable), stacked: stacked, minHeight: minHeight)
    }

    private static func gb(_ bytes: ByteCount) -> Double { Double(bytes) / 1_000_000_000 }

    @ViewBuilder private func tileCell(_ tile: CheckupStore.Tile, _ store: CheckupStore) -> some View {
        Group {
            if store.phase == .running {
                CheckupRunningTile(tile: tile, bytes: store.plannedBytes(tile.id) ?? tile.bytes,
                                   detail: runningDetail(tile, store), progress: store.runProgress(tile.id))
            } else {
                // The whole tile is the review button; the include toggle is its sibling (ResultTile).
                ResultTile(model: tileModel(tile, store),
                           onToggle: { store.setIncluded(tile.id, !tile.included) },
                           onReview: { model.selectedModule = store.openReview(tile.id) })
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: Self.tileHeight)
        // The include transaction (§7 포함 토글): fill <-> ring, the lit surface cross-fades to the flat excluded one, the
        // shadow lifts off, the dashed edge appears, the numeral dims. Scoped to this tile; Reduce Motion: at once.
        .animation(CheckupMotion.toggle(a.reduceMotion), value: tile.included)
        .sensoryFeedback(.levelChange, trigger: tile.included)
    }

    /// While running, a tile describes what its plan holds (the live selection shrinks as items go).
    private func runningDetail(_ tile: CheckupStore.Tile, _ store: CheckupStore) -> String {
        guard let area = store.activePlan?.areas.first(where: { $0.id == tile.id }) else { return store.detailLine(tile.id) }
        let items = L("항목 \(CheckupCopy.count(area.itemCount))개", "\(CheckupCopy.count(area.itemCount)) items")
        return area.categoryCount > 1 ? L("카테고리 \(CheckupCopy.count(area.categoryCount))개 · \(items)", "\(CheckupCopy.count(area.categoryCount)) categories · \(items)") : items
    }

    /// The hand and "직접 골라 주세요" are only for the default-excluded user data (잡동사니, §10.3). An area the user
    /// excluded is their own choice, not a caution: no guidance, so ResultTile draws its plain "포함 안 함" (§17.7).
    private func tileModel(_ tile: CheckupStore.Tile, _ store: CheckupStore) -> ResultTileModel {
        let parts = ByteCountText.split(tile.bytes)
        return ResultTileModel(id: tile.id.rawValue, symbol: tile.id.symbol, title: tile.id.title,
                               value: tile.id == .performance ? CheckupCopy.count(tile.count) : parts.value,
                               unit: tile.id == .performance ? L("개", " items") : parts.unit, detail: store.detailLine(tile.id),
                               included: tile.included,
                               guidance: tile.reviewOnly ? L("직접 골라 주세요", "Choose manually") : nil,
                               reviewTitle: L("검토", "Review"))
    }
}

/// What the results numbers follow: an include toggle changes it, so everything keyed on it rolls in one transaction.
private struct CheckupSelection: Equatable {
    var bytes: ByteCount
    var count: Int
    var areas: Int

    init(_ store: CheckupStore) {
        bytes = store.runnableBytes
        count = store.runnableCount
        areas = store.includedAreaCount
    }
}

/// 점검's scoped animations (DESIGN.md §7). Each is applied with `.animation(_:value:)` on the view that changes, never
/// around a store mutation.
enum CheckupMotion {
    /// The include-toggle transaction: 0.18 s ease-out. Reduce Motion: none (values swap).
    static func toggle(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick)
    }

    /// A determinate bar or count following progress: the ring's 0.35 s interpolation. Reduce Motion: none.
    static func progress(_ reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress)
    }

    /// The done panels wait for the hero's ring to close and its check to draw (§7 완료: one thing at a time), the same
    /// wait as 앱's done screen. GlintReveal drops the delay under Reduce Motion. A module copy until the design system
    /// has a `Motion.doneRevealDelay` token (requested).
    static let doneRevealDelay = GlintTheme.Motion.ringClose + GlintTheme.Motion.checkDraw
}

/// A tile while the run is underway: the same anatomy as `ResultTile` (icon well, title, numeral, detail, rule,
/// footer) with the area's progress in the footer and a status mark (spinner / check / dashed circle) in place of
/// the include toggle, which cannot change mid-run.
struct CheckupRunningTile: View {
    let tile: CheckupStore.Tile
    let bytes: ByteCount
    let detail: String
    let progress: (completed: Int, total: Int)?
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let parts = ByteCountText.split(bytes)
        let finished = progress.map { $0.completed >= $0.total } ?? false
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 10) {
                GlintIconWell(symbol: tile.id.symbol, size: GlintTheme.Size.iconWell)
                Text(tile.id.title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .padding(.top, 6)
                Spacer(minLength: 4)
                Group {
                    if progress == nil {
                        Image(systemName: "circle.dashed").foregroundStyle(p.textTertiary)
                    } else if finished {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(p.accentText)
                    } else {
                        ProgressView().controlSize(.small)
                    }
                }
                // The status-mark glyph of every done and failure row (the spinner keeps its small control size).
                .font(GlintTheme.Typography.glyphStatus)
                .frame(width: GlintTheme.Size.includeMark, height: GlintTheme.Size.includeMark)
                // Spinner -> check when the area's last item is done (§7 미세); Reduce Motion: swapped.
                .animation(CheckupMotion.toggle(a.reduceMotion), value: finished)
            }
            Spacer(minLength: 10)
            GlintNumeral(value: tile.id == .performance ? CheckupCopy.count(progress?.total ?? tile.count) : parts.value,
                         unit: tile.id == .performance ? L("개", " items") : parts.unit, size: .tile, dimmed: !tile.included)
            Text(detail)
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
                .padding(.top, 2)
            GlintHairline().padding(.top, 12).padding(.bottom, 10)
            HStack(spacing: GlintTheme.Space.s) {
                if let progress {
                    Text(finished ? L("끝남", "Done") : L("정리 중", "Cleaning"))
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                    CheckupProgressBar(fraction: Double(progress.completed) / Double(max(progress.total, 1)))
                    Text("\(CheckupCopy.count(progress.completed))/\(CheckupCopy.count(progress.total))")
                        .font(GlintTheme.Typography.captionNumeral)
                        .foregroundStyle(p.textSecondary)
                        .contentTransition(.numericText(value: Double(progress.completed)))
                        .animation(CheckupMotion.progress(a.reduceMotion), value: progress.completed)
                } else {
                    Text(tile.included ? L("정리할 항목 없음", "Nothing to clean") : L("이번에는 건너뜀", "Skipped this time"))
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                }
            }
            .frame(height: 16)
        }
        .padding(18)
        .glintTile(included: tile.included)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(tile.id.title)
        .accessibilityValue(progress.map { L("항목 \($0.total)개 중 \($0.completed)개 끝남", "\($0.completed) of \($0.total) items complete") } ?? (tile.included ? L("정리할 항목 없음", "Nothing to clean") : L("건너뜀", "Skipped")))
    }
}

/// Thin determinate bar on a tile (track = hairlineStrong, fill = accent). Interpolates like the rings (0.35 s);
/// Reduce Motion: the fill is swapped.
struct CheckupProgressBar: View {
    let fraction: Double
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(p.hairlineStrong)
                Capsule().fill(p.accentFill).frame(width: max(4, geo.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: 4)
        .animation(CheckupMotion.progress(a.reduceMotion), value: fraction)
    }
}

/// What a run will do, before it does it (DESIGN.md §10.12): per area, then permanent vs Trash, then what is skipped.
/// Esc cancels; Return confirms, except when the plan empties a Trash (`CheckupPlan.emptiesTrash`: the 휴지통 area's
/// own Trash rows are removed for good). Then the confirm is red, click only, and says so ("휴지통 비우고 정리"), the
/// same rule as 정리's sheet. Caches and logs removed for good are rebuilt by their apps, and the 휴지통 area's mail
/// attachments and backups and the user's own 잡동사니 picks go to the Trash, so a plan without the Trash stays plain.
struct CheckupConfirmSheet: View {
    let plan: CheckupStore.CheckupPlan
    let cancel: () -> Void
    let confirm: () -> Void

    var body: some View {
        GlintConfirmSheet(title: plan.isRetry ? L("다시 시도할까요?", "Try again?") : L("점검 결과를 실행할까요?", "Run selected actions?"), message: message,
                          confirmTitle: confirmTitle, destructive: plan.isDestructive, cancel: cancel, confirm: confirm) {
            ScrollView { planRows }
                .frame(height: listHeight)
                .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var listHeight: CGFloat {
        let fileRows = plan.areas.count + (plan.permanentCount > 0 ? 1 : 0) + (plan.trashCount > 0 ? 1 : 0)
        let refusalRows = plan.refusedCount > 0 ? 1 : 0
        let performanceHeight = plan.performance.map { PerformanceConfirmSheet(plan: $0, cancel: {}, confirm: { _ in }).summaryHeight } ?? 0
        return min(300, CGFloat((fileRows + refusalRows) * 45) + performanceHeight)
    }

    /// The summary rows are GlintConfirmRow on the sheet list's ReviewItemRow geometry; the hairlines start at their text.
    private static var hairlineInset: CGFloat { GlintConfirmRow.Metrics.reviewRow.textLeading }

    private var planRows: some View {
        VStack(spacing: 0) {
            ForEach(plan.areas) { area in
                GlintConfirmRow(symbol: area.id.symbol, title: area.id.title, detail: areaDetail(area),
                                value: area.id == .performance ? L("\(area.itemCount)개 작업", "\(area.itemCount) tasks") : CheckupCopy.bytes(area.bytes),
                                metrics: .reviewRow)
                GlintHairline(leadingInset: Self.hairlineInset)
            }
            disposalRows
            if let performance = plan.performance {
                GlintHairline(leadingInset: Self.hairlineInset)
                PerformanceConfirmSheet(plan: performance, cancel: {}, confirm: { _ in }).summaryContent
            }
            if plan.refusedCount > 0 {
                GlintHairline(leadingInset: Self.hairlineInset)
                GlintConfirmRow(symbol: "lock.fill", title: L("건너뜀", "Skipped"),
                                detail: L("보호되거나 권한이 필요한 항목 \(CheckupCopy.count(plan.refusedCount))개는 건드리지 않아요", "\(CheckupCopy.count(plan.refusedCount)) protected or restricted items will stay in place"),
                                value: "", metrics: .reviewRow)
            }
        }
    }

    @ViewBuilder private var disposalRows: some View {
        if plan.permanentCount > 0 {
            GlintConfirmRow(symbol: "xmark.bin", title: L("바로 지움", "Delete permanently"),
                            detail: plan.emptiesTrash
                                ? L("항목 \(CheckupCopy.count(plan.permanentCount))개 · 휴지통 비우기 포함 · 되돌릴 수 없어요", "\(CheckupCopy.count(plan.permanentCount)) items · Includes emptying Trash · Cannot be undone")
                                : L("항목 \(CheckupCopy.count(plan.permanentCount))개 · 되돌릴 수 없어요", "\(CheckupCopy.count(plan.permanentCount)) items · Cannot be undone"),
                            value: CheckupCopy.bytes(plan.permanentBytes), metrics: .reviewRow)
        }
        if plan.trashCount > 0 {
            if plan.permanentCount > 0 { GlintHairline(leadingInset: Self.hairlineInset) }
            GlintConfirmRow(symbol: "trash", title: L("휴지통으로 옮김", "Move to Trash"),
                            detail: L("항목 \(CheckupCopy.count(plan.trashCount))개 · 휴지통에서 되돌릴 수 있어요", "\(CheckupCopy.count(plan.trashCount)) items · Restorable from Trash"),
                            value: CheckupCopy.bytes(plan.trashBytes), metrics: .reviewRow)
        }
    }

    private var message: String { Self.message(plan) }

    /// A retry names only the items it tries again: the user picked those rows, not areas to include.
    static func message(_ plan: CheckupStore.CheckupPlan) -> String {
        var text = plan.isRetry
            ? L("항목 \(CheckupCopy.count(plan.itemCount))개(\(CheckupCopy.bytes(plan.estimatedBytes)))를 다시 정리해요.", "Retry cleaning \(CheckupCopy.count(plan.itemCount)) items (\(CheckupCopy.bytes(plan.estimatedBytes))).")
            : L("포함한 영역 \(plan.areas.count)개에서 항목 \(CheckupCopy.count(plan.itemCount))개를 처리해요.", "Process \(CheckupCopy.count(plan.itemCount)) items across \(plan.areas.count) areas.")
        if !plan.isRetry && plan.estimatedBytes > 0 { text += L(" 정리할 파일은 \(CheckupCopy.bytes(plan.estimatedBytes))예요.", " Files to clean total \(CheckupCopy.bytes(plan.estimatedBytes)).") }
        if plan.permanentCount > 0 { text += L(" \(CheckupCopy.count(plan.permanentCount))개는 바로 지워서 되돌릴 수 없어요.", " \(CheckupCopy.count(plan.permanentCount)) will be permanently deleted.") }
        if plan.trashCount > 0 { text += L(" \(CheckupCopy.count(plan.trashCount))개는 휴지통으로 옮겨요.", " \(CheckupCopy.count(plan.trashCount)) will move to Trash.") }
        if plan.emptiesTrash {
            text += L(" 그중 휴지통에 있던 \(CheckupCopy.count(plan.emptyTrashCount))개(\(CheckupCopy.bytes(plan.emptyTrashBytes)))를 비워요.", " Empty \(CheckupCopy.count(plan.emptyTrashCount)) items (\(CheckupCopy.bytes(plan.emptyTrashBytes))) already in Trash.")
                + L(" 휴지통 비우기는 되돌릴 수 없어요.", " Emptying Trash cannot be undone.")
        }
        if plan.emptiesICloudTrash { text += " " + CleanupCopy.icloudTrashWarning }
        if let performance = plan.performance {
            text += L(" 성능 작업 \(performance.stepCount)개를 적용해요.", " Apply \(performance.stepCount) performance tasks.")
            if performance.snapshotCount > 0 { text += L(" 로컬 스냅샷 삭제는 되돌릴 수 없어요.", " Deleting local snapshots cannot be undone.") }
            if performance.processStepCount > 0 { text += L(" 앱에 종료를 요청해요. 응답하지 않는 앱을 강제 종료하지 않아요.", " Apps will be asked to quit. Unresponsive apps won’t be forced to quit.") }
        }
        return text
    }

    /// The confirm states the result (§10.12): emptying a Trash is named, since it is the part that cannot be undone.
    private var confirmTitle: String {
        if (plan.performance?.snapshotCount ?? 0) > 0 { return L("스냅샷 삭제하고 실행", "Delete Snapshots and Run") }
        if plan.performance != nil && !plan.emptiesTrash { return L("선택한 항목 실행", "Run selection") }
        if plan.emptiesTrash { return L("휴지통 비우고 정리 \(CheckupCopy.bytes(plan.estimatedBytes))", "Empty Trash and Clean \(CheckupCopy.bytes(plan.estimatedBytes))") }
        return plan.permanentCount == 0 ? L("휴지통으로 옮기기", "Move to Trash") : L("실행 \(CheckupCopy.bytes(plan.estimatedBytes))", "Run \(CheckupCopy.bytes(plan.estimatedBytes))")
    }

    private func areaDetail(_ area: CheckupStore.CheckupPlan.AreaPlan) -> String {
        var parts: [String] = []
        if area.categoryCount > 0 { parts.append(L("카테고리 \(CheckupCopy.count(area.categoryCount))개", "\(CheckupCopy.count(area.categoryCount)) categories")) }
        parts.append(L("항목 \(CheckupCopy.count(area.itemCount))개", "\(CheckupCopy.count(area.itemCount)) items"))
        if area.trashCount > 0 { parts.append(area.trashCount == area.itemCount ? L("휴지통으로", "to Trash") : L("\(CheckupCopy.count(area.trashCount))개는 휴지통으로", "\(CheckupCopy.count(area.trashCount)) to Trash")) }
        return parts.joined(separator: " · ")
    }
}
