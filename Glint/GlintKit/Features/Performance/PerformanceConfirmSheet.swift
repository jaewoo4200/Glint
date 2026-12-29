import GlintCore
import SwiftUI

/// What the run will do, from the dry-run plan (DESIGN.md §10.12): one row per non-zero count of the plan (snapshots
/// deleted, jobs switched off or on, plists to the Trash, classic login items unregistered), each saying whether it
/// can be undone, then every row the plan refused with its reason. Nothing runs before the confirm.
/// The design system's GlintConfirmSheet draws it: 취소 answers Esc; only a snapshot deletion cannot be undone, and then
/// the confirm is its destructive one (`destructive: true`: dangerFill, the destructive role, and NOT the Return default,
/// macOS HIG), titled "영구 삭제"; otherwise Return confirms. The button names what it does (PerformanceCopy.confirmButton).
/// A plan with nothing left to run (every choice refused) has one button, 닫기, instead of a 취소 and a 닫기 that would do
/// the same thing: the design system's dismiss-only form (`GlintConfirmSheet(dismissOnly: true)`), where 닫기 answers
/// Return and Esc alike.
/// Every summary row is the design system's GlintConfirmRow (DESIGN.md §10.12, §17.8); a refused row is the same row's
/// geometry (symbol column, insets) with the reason badge GlintConfirmRow has no slot for yet, so every icon and title
/// in the well starts on one line and the hairlines start where the text does.
/// Quitting heavy processes is one GlintConfirmRow ("앱 종료 N개 · 헬퍼 N개"); when the plan quits an app, a pinned row
/// under the list offers "응답하지 않는 앱은 강제 종료" (off by default). The confirm hands back the plan with that box's
/// state, so a force quit can only ever come from this sheet.
struct PerformanceConfirmSheet: View {
    let plan: PerformanceStore.Plan
    var cancel: () -> Void
    var confirm: (PerformanceStore.Plan) -> Void
    @Environment(\.glintPalette) private var p
    @State private var forceQuit = false

    private struct SummaryRow: Identifiable {
        var id: String { title }
        var symbol: String
        var title: String
        var detail: String
        var count: Int
    }

    private static let rowHeight: CGFloat = 56
    private static let maxListHeight: CGFloat = 300

    var body: some View {
        if plan.isEmpty {
            GlintConfirmSheet(title: PerformanceCopy.confirmTitle(plan), message: message,
                              confirmTitle: PerformanceCopy.confirmButton(plan), dismissOnly: true, cancel: cancel) {
                summaryList
            }
        } else {
            GlintConfirmSheet(title: PerformanceCopy.confirmTitle(plan), message: message,
                              confirmTitle: PerformanceCopy.confirmButton(plan),
                              destructive: Self.isDestructive(plan), cancel: cancel, confirm: confirmPlan) {
                summaryList
                if plan.appQuitCount > 0 {
                    GlintHairline()
                    forceQuitRow
                }
            }
        }
    }

    /// Snapshot deletions and purgeable-space recovery (macOS deletes its own snapshots and caches) cannot be undone.
    static func isDestructive(_ plan: PerformanceStore.Plan) -> Bool {
        plan.snapshotCount > 0 || plan.tasks.contains(.purgeableSpace)
    }

    private func confirmPlan() {
        var confirmed = plan
        confirmed.forceQuitUnresponsive = forceQuit
        confirm(confirmed)
    }

    /// The force-quit opt-in: the whole row toggles it (the design system's checkbox picture in a row button).
    private var forceQuitRow: some View {
        GlintCheckRow(state: forceQuit ? .on : .off, label: PerformanceCopy.forceQuitTitle,
                            height: Self.rowHeight, action: { forceQuit.toggle() }) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                Text(PerformanceCopy.forceQuitTitle).font(GlintTheme.Typography.body.weight(.semibold))
                    .foregroundStyle(p.textPrimary).lineLimit(1)
                Text(PerformanceCopy.forceQuitDetail).font(GlintTheme.Typography.caption)
                    .foregroundStyle(p.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .accessibilityHint(PerformanceCopy.forceQuitDetail)
        .padding(.horizontal, ReviewItemRow.inset - GlintTheme.Space.s)
        .padding(.vertical, GlintTheme.Space.xxs)
    }

    /// The plan's rows, then its refusals, in the sheet's sunken well (scrolls past five rows).
    var summaryHeight: CGFloat {
        CGFloat(max(summaryRows.count + plan.tasks.count + (plan.processStepCount > 0 ? 1 : 0) + plan.refusedCount, 1)) * (Self.rowHeight + 1)
    }

    var summaryList: some View {
        ScrollView { summaryContent }
            .frame(height: min(summaryHeight, Self.maxListHeight))
            .scrollBounceBehavior(.basedOnSize)
    }

    var summaryContent: some View {
        let rows = summaryRows
        let processRow = plan.processStepCount > 0
        let tasks = plan.tasks
        return VStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { divider() }
                    GlintConfirmRow(symbol: row.symbol, title: row.title, detail: row.detail,
                                    value: L("\(PerformanceCopy.count(row.count))개", "\(PerformanceCopy.count(row.count))"))
                        .frame(height: Self.rowHeight)
                }
                ForEach(Array(tasks.enumerated()), id: \.element) { index, task in
                    if index > 0 || !rows.isEmpty { divider() }
                    let copy = PerformanceCopy.taskConfirm(task)
                    GlintConfirmRow(symbol: PerformanceCopy.taskSymbol(task), title: copy.title, detail: copy.detail,
                                    value: task == .purgeableSpace ? plan.purgeableEstimate.map { L("약 ", "About ") + PerformanceCopy.bytes($0) } : nil)
                        .frame(height: Self.rowHeight)
                }
                if processRow {
                    if !rows.isEmpty || !tasks.isEmpty { divider() }
                    GlintConfirmRow(symbol: "xmark.circle", title: PerformanceCopy.processPlanTitle(plan),
                                    detail: PerformanceCopy.processPlanDetail(plan),
                                    value: L("\(PerformanceCopy.count(plan.processStepCount))개", "\(PerformanceCopy.count(plan.processStepCount))"))
                        .frame(height: Self.rowHeight)
                }
                ForEach(Array(plan.refusedSnapshots.enumerated()), id: \.offset) { index, refused in
                    if index > 0 || !rows.isEmpty || !tasks.isEmpty || processRow { divider() }
                    refusedRow(title: PerformanceCopy.maintenanceRefusalTitle(refused),
                               reason: PerformanceCopy.maintenanceRefusal(refused),
                               badge: PerformanceCopy.maintenanceRefusalBadge(refused))
                }
                ForEach(Array(plan.refusedItems.enumerated()), id: \.offset) { index, refused in
                    if index > 0 || !rows.isEmpty || !tasks.isEmpty || processRow || !plan.refusedSnapshots.isEmpty { divider() }
                    refusedRow(title: "\(refused.item.name) · \(PerformanceCopy.actionTitle(refused.action, kind: refused.item.kind))",
                               reason: PerformanceCopy.refusal(refused.refusal),
                               badge: PerformanceCopy.refusalBadge(refused.refusal))
                }
                ForEach(plan.refusedProcesses) { refused in
                    if refused.pid != plan.refusedProcesses.first?.pid || !rows.isEmpty || !tasks.isEmpty || processRow
                        || !plan.refusedSnapshots.isEmpty || !plan.refusedItems.isEmpty { divider() }
                    refusedRow(title: refused.name, reason: PerformanceCopy.processRefusedReason,
                               badge: PerformanceCopy.processRefusedBadge)
                }
            }
    }

    private var summaryRows: [SummaryRow] {
        let steps = plan.loginItems?.steps ?? []
        func names(_ match: (LoginItemStep) -> Bool) -> String {
            let list = steps.filter(match).map(\.item.name)
            let shown = list.prefix(3).joined(separator: ", ")
            return list.count > 3 ? L("\(shown) 외 \(list.count - 3)개", "\(shown) and \(list.count - 3) more") : shown
        }
        var rows: [SummaryRow] = []
        if plan.snapshotCount > 0 {
            let dates = (plan.maintenance?.steps ?? []).filter { $0.task == .localSnapshots }.map { PerformanceCopy.snapshotTitle(date: $0.id) }
            rows.append(SummaryRow(symbol: "clock.arrow.circlepath", title: L("스냅샷 삭제", "Delete Snapshot"),
                                   detail: L("되돌릴 수 없어요 · ", "Cannot be undone · ") + dates.prefix(2).joined(separator: ", ") + (dates.count > 2 ? L(" 외", " and others") : ""),
                                   count: plan.snapshotCount))
        }
        if plan.disableCount > 0 {
            rows.append(SummaryRow(symbol: "power", title: L("끄기", "Turn Off"),
                                   detail: L("다시 켤 수 있어요 · ", "Can be enabled again · ") + names { $0.action == .disable }, count: plan.disableCount))
        }
        if plan.enableCount > 0 {
            rows.append(SummaryRow(symbol: "play.circle", title: L("켜기", "Turn On"),
                                   detail: L("다시 끌 수 있어요 · ", "Can be disabled again · ") + names { $0.action == .enable }, count: plan.enableCount))
        }
        if plan.trashCount > 0 {
            rows.append(SummaryRow(symbol: "trash", title: L("휴지통으로 옮김", "Move to Trash"),
                                   detail: L("휴지통에서 되돌릴 수 있어요 · ", "Restore from Trash · ") + names { $0.action == .remove && $0.candidate != nil },
                                   count: plan.trashCount))
        }
        if plan.unregisterCount > 0 {
            rows.append(SummaryRow(symbol: "arrow.uturn.left.circle", title: L("로그인 항목 등록 해제", "Unregister login items"),
                                   detail: L("시스템 설정에서 다시 추가할 수 있어요 · ", "Add again in System Settings · ")
                                       + names { $0.action == .remove && $0.item.kind == .classicLoginItem },
                                   count: plan.unregisterCount))
        }
        return rows
    }

    private var message: String {
        if plan.isEmpty {
            return L("고른 항목이 모두 보호되어 있거나 스캔한 뒤에 바뀌었어요. 아래 이유를 확인해 주세요.", "All selections are protected or changed since the scan. See details below.")
        }
        var lines: [String] = []
        if plan.snapshotCount > 0 {
            lines.append(L("로컬 스냅샷 삭제는 되돌릴 수 없어요. 백업 디스크의 Time Machine 백업은 그대로예요.", "Deleting local snapshots cannot be undone. Time Machine backups on backup disks stay intact."))
            if plan.loginItemStepCount > 0 { lines.append(L("나머지는 다시 켜거나 휴지통에서 되돌릴 수 있어요.", "Enable the rest again or restore them from Trash.")) }
        } else if plan.loginItemStepCount > 0 {
            lines.append(L("모두 되돌릴 수 있어요. 끈 항목은 다시 켤 수 있고, 옮긴 설정 파일은 휴지통에 있어요.", "You can re-enable items and restore configuration files from Trash."))
        }
        if plan.tasks.contains(.purgeableSpace) {
            lines.append(L("정리 가능 공간은 macOS가 스냅샷·캐시를 지워서 비워요. 지운 것은 되돌릴 수 없어요.", "macOS deletes snapshots and caches to reclaim purgeable space. This cannot be undone."))
        } else if plan.taskCount > 0 {
            lines.append(L("DNS·색인 작업은 되돌릴 필요가 없어요.", "DNS and indexing tasks need no undo."))
        }
        if plan.processStepCount > 0 {
            lines.append(L("종료한 앱은 다시 열 수 있어요. 저장하지 않은 작업이 있으면 앱이 먼저 물어봐요.", "Apps can be reopened. Apps with unsaved work can prompt you before quitting."))
        }
        if plan.refusedCount > 0 {
            lines.append(L("바꿀 수 없는 \(PerformanceCopy.count(plan.refusedCount))개는 그대로 둬요.", "\(PerformanceCopy.count(plan.refusedCount)) locked items will stay in place."))
        }
        return lines.joined(separator: " ")
    }

    // MARK: Rows

    /// Starts where every row's text does (GlintConfirmRow: inset, symbol column, gap).
    private func divider() -> some View {
        GlintHairline(leadingInset: ReviewItemRow.inset + ReviewItemRow.checkboxColumn + GlintTheme.Space.m)
    }

    /// GlintConfirmRow's geometry (inset, symbol column and glyph, gap) with a lock and the reason badge.
    private func refusedRow(title: String, reason: String, badge: String) -> some View {
        HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "lock.fill")
                .font(GlintTheme.Typography.glyphRow)
                .foregroundStyle(p.textSecondary)
                .frame(width: ReviewItemRow.checkboxColumn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                Text(title)
                    .font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Text(reason)
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: GlintTheme.Space.s)
            GlintBadge(text: badge)
        }
        .padding(.horizontal, ReviewItemRow.inset)
        .frame(height: Self.rowHeight)
        .accessibilityElement(children: .combine)
    }
}
