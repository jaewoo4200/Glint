import GlintCore
import SwiftUI

/// "유지관리 작업": the four tasks in MaintenanceTaskID order. The three whole tasks (purgeable space, DNS, Spotlight)
/// share one row shape: a checkbox when the task can run now (the whole row toggles it, GlintCheckRow), else a
/// disabled checkbox picture and a tail by availability: for the admin tasks by the helper as it is now (AppModel's
/// HelperStore, re-read whenever Glint comes back to the front): "관리자 헬퍼 필요 · 설정에서 등록" (opens 설정),
/// "승인 필요 · 시스템 설정에서 허용" (opens System Settings' login items), or a plain "이 Glint에서는 쓸 수 없음"
/// when this build has no helper; otherwise "이 macOS에서는 보기만", "없음". Purgeable space shows macOS's estimate as
/// its amount. Each local snapshot is an opt-in row (backup data); nothing is preselected. The panel runs to the
/// column's bottom edge, its rows scroll when they do not fit, and a footer under the rows says what 적용 will do here
/// (the count rolls). The rows fade out above the footer's hairline while more is below (`.glintScrollFade()`), so a
/// row past the fold reads as scrolled away, not cut off, and no row ever sits under the footer's text.
struct PerformanceMaintenancePanel: View {
    /// Reveal index of the first row (the rows rise in after the header and the two panels), and the result set's
    /// reveal token (GlintRevealLedger: a return visit shows the rows at rest).
    var revealFrom = 0
    var revealToken: String?
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @Environment(\.openSettings) private var openSettings
    @GlintA11yState private var a

    var body: some View {
        let store = model.performance
        VStack(alignment: .leading, spacing: 0) {
            Text(L("유지관리 작업", "Maintenance"))
                .font(GlintTheme.Typography.headline)
                .foregroundStyle(p.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, GlintTheme.Space.l)
                .frame(maxWidth: .infinity, minHeight: GlintTheme.Size.bandHeight, alignment: .leading)
            GlintHairline()
            // The footer stays below the scroll view (never over a row: a row under it would read through its text);
            // the rows fade out above its hairline while more is below, so a row past the fold reads as scrolled away.
            ScrollView {
                rows(store)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .glintScrollFade()
            GlintHairline()
            footer(store)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .glintPanel()
    }

    private func rows(_ store: PerformanceStore) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(store.tasks.enumerated()), id: \.element.id) { index, task in
                Group {
                    if index > 0 {
                        GlintHairline(leadingInset: GlintTheme.Space.l + GlintTheme.Size.iconWellRow + GlintTheme.Space.m)
                    }
                    if task.id.isWholeTask {
                        wholeTaskRow(task, store: store)
                    } else {
                        snapshotsRow(task, store: store)
                    }
                }
                .glintReveal(index: revealFrom + index, token: revealToken)
            }
        }
        .padding(.vertical, GlintTheme.Space.xs)
    }

    /// What 적용 does in this panel: the selected snapshot deletions (rolling count), else that nothing here is chosen.
    private func footer(_ store: PerformanceStore) -> some View {
        let snapshots = store.selectedSnapshotCount
        let tasks = store.chosenTaskCount
        let n = snapshots + tasks
        let chosen = [tasks > 0 ? L("작업 \(PerformanceCopy.count(tasks))개", "\(PerformanceCopy.count(tasks)) tasks") : nil,
                      snapshots > 0 ? L("스냅샷 삭제 \(PerformanceCopy.count(snapshots))개", "Delete \(PerformanceCopy.count(snapshots)) snapshots") : nil].compactMap { $0 }
        return VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
            HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
                Text(L("선택한 작업", "Selected tasks")).font(GlintTheme.Typography.callout.weight(.semibold)).foregroundStyle(p.textPrimary)
                Spacer(minLength: GlintTheme.Space.s)
                Text(n > 0 ? chosen.joined(separator: " · ") : L("없음", "None"))
                    .font(GlintTheme.Typography.numeralInline)
                    .foregroundStyle(n > 0 ? p.textPrimary : p.textSecondary)
                    .contentTransition(.numericText(value: Double(n)))
            }
            Text(n > 0 ? L("적용을 누르면 확인 창에서 한 번 더 보여 드려요.", "Click Apply to review changes in a confirmation dialog.") : L("작업과 스냅샷은 직접 골라야 해요.", "Choose tasks and snapshots manually."))
                .font(GlintTheme.Typography.caption)
                .foregroundStyle(p.textSecondary)
                .lineLimit(2)
                .contentTransition(.opacity)
        }
        .padding(.horizontal, GlintTheme.Space.l)
        .padding(.vertical, GlintTheme.Space.m)
        .animation(PerformanceMotion.count(a.reduceMotion), value: n)
        .accessibilityElement(children: .combine)
    }

    /// Title (with an optional trailing value on the same line) over the full-width detail line.
    private func titleBlock<Trailing: View>(_ id: MaintenanceTaskID, @ViewBuilder trailing: () -> Trailing) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            HStack(alignment: .center, spacing: GlintTheme.Space.s) {
                Text(PerformanceCopy.taskTitle(id))
                    .font(GlintTheme.Typography.body.weight(.semibold))
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: GlintTheme.Space.xs)
                trailing()
            }
            Text(PerformanceCopy.taskDetail(id))
                .font(GlintTheme.Typography.caption)
                .foregroundStyle(p.textSecondary)
                .lineLimit(2)
        }
    }

    /// One whole task (purgeable space, DNS, Spotlight): the checkbox row when it can run now, else the same layout
    /// with a disabled checkbox picture and the tail that says why (the helper's tail is a button into 설정).
    @ViewBuilder
    private func wholeTaskRow(_ task: MaintenanceTask, store: PerformanceStore) -> some View {
        let tail = store.tail(of: task)
        if tail == .selectable {
            GlintCheckRow(state: store.isChosen(task.id) ? .on : .off, label: PerformanceCopy.taskLabel(task),
                                height: 0, action: { store.toggle(task.id) }) {
                taskText(task, tail: tail)
            }
            .accessibilityHint(PerformanceCopy.taskDetail(task.id))
            .padding(.horizontal, GlintTheme.Space.l - GlintTheme.Space.s)
            .padding(.vertical, GlintTheme.Space.xs)
        } else {
            HStack(alignment: .top, spacing: GlintTheme.Space.s + GlintTheme.Space.xxs) {
                GlintCheckboxPicture(state: .off, disabled: true, size: GlintTheme.Size.itemCheckbox)
                    .padding(.top, 2)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: GlintTheme.Space.xs + 1) {
                    taskText(task, tail: tail)
                    if let text = PerformanceCopy.taskTail(tail) {
                        if tail == .needsHelper {
                            helperTail(model.helper.status)
                        } else {
                            GlintBadge(text: text, symbol: tail == .nothingToDo ? "checkmark" : tail == .failed ? "exclamationmark.triangle" : "eye")
                        }
                    }
                }
            }
            .padding(.horizontal, GlintTheme.Space.l)
            .padding(.vertical, GlintTheme.Space.m)
            .accessibilityElement(children: .contain)
        }
    }

    /// The admin task's tail by the helper's live status: a button where there is somewhere to go, else a badge.
    @ViewBuilder
    private func helperTail(_ status: HelperStatus) -> some View {
        let tail = PerformanceCopy.helperTail(status)
        switch tail.action {
        case .openSettings, .openApproval:
            Button {
                if tail.action == .openSettings {
                    openSettings()
                } else {
                    let helper = model.helper
                    Task { await helper.openApprovalSettings() }
                }
            } label: {
                Label(tail.text, systemImage: tail.symbol)
            }
            .buttonStyle(GlintInlineButtonStyle())
            .accessibilityHint(tail.hint)
        case .badge:
            GlintBadge(text: tail.text, symbol: tail.symbol)
                .help(tail.hint)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(tail.text)
                .accessibilityHint(tail.hint)
        }
    }

    /// Title (with purgeable space's estimate on the same line), detail, and purgeable space's note.
    private func taskText(_ task: MaintenanceTask, tail: PerformanceStore.TaskTail) -> some View {
        VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
            titleBlock(task.id) {
                if task.id == .purgeableSpace {
                    Text(task.purgeable.map { PerformanceCopy.bytes($0.purgeable) } ?? L("알 수 없음", "Unknown"))
                        .font(GlintTheme.Typography.numeralInline)
                        .foregroundStyle(p.textPrimary)
                        .fixedSize()
                }
            }
            if task.id == .purgeableSpace {
                Text(PerformanceCopy.purgeableNote(tail))
                    .font(GlintTheme.Typography.caption)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, GlintTheme.Space.xs)
    }

    private func snapshotsRow(_ task: MaintenanceTask, store: PerformanceStore) -> some View {
        let snapshots = store.snapshots
        let selectable = task.isRunnable && !snapshots.isEmpty
        let all: GlintCheckState = store.selectedSnapshotCount == 0 ? .off
            : store.selectedSnapshotCount == snapshots.count ? .on : .mixed
        return VStack(alignment: .leading, spacing: GlintTheme.Space.xs + GlintTheme.Space.xxs) {
            HStack(alignment: .top, spacing: GlintTheme.Space.m) {
                GlintIconWell(symbol: PerformanceCopy.taskSymbol(task.id), size: GlintTheme.Size.iconWellRow)
                VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                    titleBlock(task.id) { EmptyView() }
                    if let unavailable = PerformanceCopy.snapshotsUnavailable(task.availability) {
                        GlintBadge(text: unavailable, symbol: task.availability == .nothingToDo ? "checkmark" : "exclamationmark.triangle")
                    }
                }
            }
            .padding(.horizontal, GlintTheme.Space.l)
            .accessibilityElement(children: .combine)
            if selectable {
                VStack(spacing: 0) {
                    if snapshots.count > 1 {
                        GlintCheckRow(state: all, label: PerformanceCopy.selectAllSnapshotsLabel(snapshots.count),
                                            action: { store.selectAllSnapshots(all != .on) }) {
                            Text(L("모두 선택", "Select All"))
                                .font(GlintTheme.Typography.body.weight(.semibold))
                                .foregroundStyle(p.textPrimary)
                            Spacer(minLength: GlintTheme.Space.xs)
                            Text(L("\(PerformanceCopy.count(snapshots.count))개", "\(PerformanceCopy.count(snapshots.count))"))
                                .font(GlintTheme.Typography.captionNumeral)
                                .foregroundStyle(p.textSecondary)
                        }
                    }
                    ForEach(snapshots) { snapshot in
                        snapshotRow(snapshot, store: store)
                    }
                }
                // Checkboxes line up with the task titles; the rows' hover frost reaches 8 pt from the panel edge.
                .padding(.leading, GlintTheme.Space.l + PerformanceLayout.snapshotIndent - GlintTheme.Space.s)
                .padding(.trailing, GlintTheme.Space.s)
                // The cannot-be-undone fact stays on the row; the backup-disk reassurance is on hover (and in the
                // sheet's message), so the snapshot block stays short and the admin tasks below it come up sooner.
                Text(PerformanceCopy.snapshotNote)
                    .font(GlintTheme.Typography.caption)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .help(PerformanceCopy.snapshotNoteHelp)
                    .padding(.leading, PerformanceLayout.snapshotIndent + GlintTheme.Space.l)
                    .padding(.trailing, GlintTheme.Space.l)
            }
        }
        .padding(.vertical, GlintTheme.Space.m)
        .accessibilityElement(children: .contain)
    }

    private func snapshotRow(_ snapshot: LocalSnapshot, store: PerformanceStore) -> some View {
        let title = PerformanceCopy.snapshotTitle(snapshot)
        // VoiceOver hears the age the row shows too ("스냅샷 10. 21. 오전 9:30, 6일 전").
        let age = snapshot.takenAt.map { ", " + PerformanceCopy.relative($0) } ?? ""
        return GlintCheckRow(state: store.isSelected(snapshot) ? .on : .off, label: L("스냅샷 \(title)\(age)", "Snapshots \(title)\(age)"),
                                   action: { store.toggle(snapshot) }) {
            Text(title)
                .font(GlintTheme.Typography.bodyNumeral)
                .foregroundStyle(p.textPrimary)
                .lineLimit(1)
            Spacer(minLength: GlintTheme.Space.xs)
            if let taken = snapshot.takenAt {
                Text(PerformanceCopy.relative(taken))
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .fixedSize()
            }
        }
    }
}
