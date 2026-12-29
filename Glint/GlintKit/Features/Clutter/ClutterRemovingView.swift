import GlintCore
import SwiftUI

/// Moving to the Trash: the one-arc ring fills from completed / total (a real fraction, interpolated over
/// `Motion.progress`) with the percentage rolling in its centre, the current path and the undo promise; beside it a live
/// list of the plan around the item being moved (moved = check + size, moving = spinner, waiting = dashed circle +
/// "대기", skipped = exclamation + "옮기지 않음": never a check for unfinished work). The ring keeps the done hero's
/// geometry (`Size.doneRing` / `doneRingLine`), so the screen that follows closes the same ring. Before the first item lands the arc is empty and
/// the comet runs the whole of it (`activeStage`), so the ring never shows work that has not happened. The path line
/// names the item the list marks as moving (`ClutterStore.movingItem`), blank once every item has its result.
struct ClutterRemovingView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.clutter
        let progress = store.removingProgress
        let fraction = progress.map { $0.total > 0 ? Double($0.completed) / Double($0.total) : 0 } ?? 0
        let percent = Int(fraction * 100)
        let moving = Self.movingPath(store)
        let status = HStack(alignment: .center, spacing: ClutterLayout.runRingSpacing) {
            ScanProgressRing(segments: [fraction], diameter: GlintTheme.Size.doneRing,
                             lineWidth: GlintTheme.Size.doneRingLine, sweeping: true,
                             activeStage: fraction < 1 ? 0 : nil, accessibilityTitle: L("옮기기 진행률", "Move progress"),
                             accessibilityValueText: L("\(percent)%, 파일 \((progress?.total ?? 0).formatted())개 중 \((progress?.completed ?? 0).formatted())개", "\(percent)%, \((progress?.completed ?? 0).formatted()) of \((progress?.total ?? 0).formatted()) files")) {
                Text("\(percent)%")
                    .font(GlintTheme.Typography.headline)
                    .monospacedDigit()
                    .foregroundStyle(p.accentText)
                    .contentTransition(.numericText())
                    .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress), value: percent)
            }
            VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                GlintEyebrow(ko: L("옮기는 중", "Moving"), en: "moving", color: p.accentText)
                Text(L("휴지통으로 옮기는 중", "Moving to Trash"))
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                Text(moving.map(ClutterScanningView.tilde) ?? " ")
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .accessibilityLabel(L("지금 옮기는 파일", "Current file"))
                    .accessibilityValue(moving ?? "")
                Text(L("옮긴 파일은 휴지통을 비우기 전까지 되돌릴 수 있어요.", "Restore moved files until Trash is emptied."))
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textSecondary)
                    .padding(.top, GlintTheme.Space.xs)
            }
            .frame(width: ClutterLayout.runText, alignment: .leading)
        }
        Group {
            if store.removingOrder.count > 1 {
                // Side by side when the column is wide enough, the list under the ring otherwise.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: GlintTheme.Space.xxxl) {
                        status
                        ClutterRemovingList().frame(width: ClutterLayout.runColumn)
                    }
                    VStack(alignment: .leading, spacing: GlintTheme.Space.xxl) {
                        status
                        ClutterRemovingList().frame(width: ClutterLayout.runColumn)
                    }
                }
            } else {
                status
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }

    /// The path line: where the item the list marks as moving was (the first of the plan with no result yet), never
    /// the engine's own path, which names the item it just finished (a skipped one included). Nil once every item has
    /// its result.
    static func movingPath(_ store: ClutterStore) -> String? {
        store.movingItem.flatMap(store.plannedPath)
    }
}

/// The plan's items around the one being moved (at most `ClutterLayout.liveRows`), each with its state. Rows slide up
/// as items finish (Reduce Motion: replaced in place).
///
/// A copy of `ScanStageRow`'s anatomy, not the row itself: a file can be skipped, which `GlintStageState` has no case
/// for (DESIGN.md §17.7 keeps `.skipped` out of the design system for now), and the rows name files in body type where
/// the stage rows set stage titles in headline. Everything else follows ScanStageRow: the same marks and inks (the
/// waiting circle in tertiary), and a state change cross-fades the mark and rolls the trailing text (0.18 s; Reduce
/// Motion: replaced at once).
struct ClutterRemovingList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    enum RowState: Equatable { case moved, skipped, moving, waiting }

    struct Row: Identifiable, Equatable {
        let id: LocationKey
        let name: String
        let size: String
        let state: RowState
    }

    var body: some View {
        let store = model.clutter
        let rows = Self.window(store)
        let completed = store.itemResults.count
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(L("옮기는 순서", "Move order")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer()
                Text(L("\(store.removingOrder.count.formatted())개 중 \(completed.formatted())개", "\(completed.formatted()) of \(store.removingOrder.count.formatted())"))
                    .font(GlintTheme.Typography.callout)
                    .monospacedDigit()
                    .foregroundStyle(p.textSecondary)
                    .contentTransition(.numericText())
            }
            .padding(.horizontal, GlintTheme.Space.xl)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            VStack(spacing: 0) {
                ForEach(rows) { row in
                    rowView(row)
                        // New rows rise in from below, finished ones leave upward (Reduce Motion: fade).
                        .transition(a.reduceMotion ? .opacity
                                    : .asymmetric(insertion: .opacity.combined(with: .offset(y: 8)),
                                                  removal: .opacity.combined(with: .offset(y: -8))))
                }
            }
            .padding(.vertical, GlintTheme.Space.xs)
        }
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: completed)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
        .glintReveal(index: 0, token: ClutterRevealToken.removing(store.removingRunID))
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L("옮기는 순서", "Move order"))
    }

    private func rowView(_ row: Row) -> some View {
        HStack(spacing: 10) {
            Group {
                switch row.state {
                case .moved: Image(systemName: "checkmark.circle.fill").foregroundStyle(p.accentText)
                case .skipped: Image(systemName: "exclamationmark.circle.fill").foregroundStyle(p.dangerText)
                case .moving: ProgressView().controlSize(.small)
                case .waiting: Image(systemName: "circle.dashed").foregroundStyle(p.textTertiary)
                }
            }
            .font(GlintTheme.Typography.glyphStage)
            .frame(width: ClutterLayout.liveGlyph)
            .transition(.opacity)
            .accessibilityHidden(true)
            Text(row.name)
                .font(GlintTheme.Typography.body)
                .foregroundStyle(row.state == .waiting ? p.textSecondary : p.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Text(Self.stateText(row))
                .font(GlintTheme.Typography.bodyNumeral)
                .foregroundStyle(row.state == .skipped ? p.dangerText : row.state == .moved ? p.textPrimary : p.textSecondary)
                .contentTransition(.numericText())
        }
        .padding(.horizontal, GlintTheme.Space.xl)
        .frame(height: ClutterLayout.liveRow)
        // ScanStageRow's state change: the mark cross-fades, the trailing text rolls.
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: row.state)
        .accessibilityElement(children: .combine)
    }

    static func stateText(_ row: Row) -> String {
        switch row.state {
        case .moved: row.size
        case .skipped: L("옮기지 않음", "Not moved")
        case .moving: L("옮기는 중 · \(row.size)", "Moving · \(row.size)")
        case .waiting: L("대기", "Waiting")
        }
    }

    /// Up to `liveRows` items of the plan: two already handled, then the one moving, then what waits.
    static func window(_ store: ClutterStore) -> [Row] {
        let order = store.removingOrder
        guard !order.isEmpty else { return [] }
        var outcomes: [LocationKey: DisposalOutcome] = [:]
        for r in store.itemResults { outcomes[r.id] = r.outcome }
        let firstOpen = order.firstIndex { outcomes[$0] == nil } ?? order.count
        let start = max(0, min(firstOpen - 2, order.count - ClutterLayout.liveRows))
        let end = min(order.count, start + ClutterLayout.liveRows)
        return order[start..<end].enumerated().map { offset, id in
            let index = start + offset
            let state: RowState = switch outcomes[id] {
            case .trashed?, .removed?: .moved
            case .some: .skipped
            case nil: index == firstOpen ? .moving : .waiting
            }
            return Row(id: id, name: store.plannedName(id) ?? (id as NSString).lastPathComponent,
                       size: store.plannedBytes(id).map(ClutterCopy.bytes) ?? "", state: state)
        }
    }
}
