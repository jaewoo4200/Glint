import GlintCore
import SwiftUI

/// Done: the number of steps that finished as the hero (SummaryHero plays the completion sequence once per run: ring
/// close → check → count-up; the disk refresh after it rolls the sidebar footer last), the facts with the before →
/// after line, a row for every step (✓ with what it did, or the failure by name with its reason and "다시 시도"), what
/// can be undone, and on the right what to look at next and the deletion log (DESIGN.md §10.11). The result list runs down to the bar zone
/// (its rows scroll, the undo note stays pinned, what cannot be undone first) so no bare sky is left under it. The
/// right column hugs its content while it fits (all of it at the default 1200 x 760); in a short window (900 x 600)
/// the audit panel folds its caption into its hover text and the next-steps entries scroll inside their panel, their
/// scroller shown and the bottom fading, instead of running into the bar zone. The panels wait for the hero's ring to close (Motion.ringClose)
/// and rise in while its check draws and its count runs up, once per run (a return visit from another module shows
/// the screen at rest; Reduce Motion: one fade, no wait). Every number comes from the store.
struct PerformanceDoneView: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a

    var body: some View {
        let store = model.performance
        let token = PerformanceRevealToken.done(store)
        VStack(alignment: .leading, spacing: GlintTheme.Space.xxxl) {
            SummaryHero(amount: .count(store.report?.doneCount ?? 0, unit: L("개", " items")), verb: L("처리했어요", "processed"),
                        facts: facts(store), eyebrowKo: L("적용 완료", "Applied"), eyebrowEn: "done",
                        playID: PerformanceRevealToken.doneHero(store))
            HStack(alignment: .top, spacing: GlintTheme.Space.gridGap) {
                PerformanceResultPanel()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .glintReveal(index: 1, token: token, delay: GlintTheme.Motion.ringClose)
                // The whole column at full height while it fits (the default window); in a short one the audit
                // panel folds its caption into its hover text and the next steps scroll inside their panel.
                ViewThatFits(in: .vertical) {
                    rightColumn(token: token, compactAudit: false)
                    rightColumn(token: token, compactAudit: true)
                }
                .frame(width: GlintTheme.Size.sideColumn)
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, PerformanceLayout.doneTopBias)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .onChange(of: store.report?.finishedAt, initial: true) { _, _ in refreshDisk(store) }
    }

    private func rightColumn(token: String?, compactAudit: Bool) -> some View {
        VStack(spacing: GlintTheme.Space.gridGap) {
            PerformanceNextStepsPanel()
                .glintReveal(index: 2, token: token, delay: GlintTheme.Motion.ringClose)
            PerformanceAuditPanel(compact: compactAudit)
                .glintReveal(index: 3, token: token, delay: GlintTheme.Motion.ringClose)
        }
    }

    /// The disk footer rolls once the hero's sequence is over (DESIGN.md §7 완료, Motion.completionSequence: the sidebar
    /// bar shrinks last), at once under Reduce Motion or on a return visit whose sequence already played (the ledger
    /// reports a token as played only after its first appearance); a retry finishes again and rolls it again. An
    /// unstructured task on purpose: 완료 removes this view at once, and a `.task` would be cancelled with it before the
    /// refresh lands.
    private func refreshDisk(_ store: PerformanceStore) {
        let played = PerformanceRevealToken.doneHero(store).map { GlintRevealLedger.hasPlayed($0) } ?? true
        let delay = a.reduceMotion || played ? 0 : GlintTheme.Motion.completionSequence
        let model = model
        Task {
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            await model.refreshDisk()
        }
    }

    private func facts(_ store: PerformanceStore) -> [String] {
        guard let r = store.report else { return [] }
        var kinds: [String] = []
        if r.snapshotCount > 0 { kinds.append(L("스냅샷 \(PerformanceCopy.count(r.snapshotCount))개 삭제", "Deleted \(PerformanceCopy.count(r.snapshotCount)) snapshots")) }
        if r.doneTaskCount > 0 { kinds.append(L("유지관리 작업 \(PerformanceCopy.count(r.doneTaskCount))개", "\(PerformanceCopy.count(r.doneTaskCount)) maintenance tasks")) }
        if r.disabledCount > 0 { kinds.append(L("로그인 항목 \(PerformanceCopy.count(r.disabledCount))개 끔", "Disabled \(PerformanceCopy.count(r.disabledCount)) login items")) }
        if r.enabledCount > 0 { kinds.append(L("로그인 항목 \(PerformanceCopy.count(r.enabledCount))개 켬", "Enabled \(PerformanceCopy.count(r.enabledCount)) login items")) }
        if r.trashedCount > 0 { kinds.append(L("설정 파일 \(PerformanceCopy.count(r.trashedCount))개 휴지통으로", "\(PerformanceCopy.count(r.trashedCount)) configuration files to Trash")) }
        if r.unregisteredCount > 0 { kinds.append(L("로그인 항목 \(PerformanceCopy.count(r.unregisteredCount))개 등록 해제", "Unregistered \(PerformanceCopy.count(r.unregisteredCount)) login items")) }
        if r.quitAppCount > 0 { kinds.append(L("앱 \(PerformanceCopy.count(r.quitAppCount))개 종료", "Quit \(PerformanceCopy.count(r.quitAppCount)) apps")) }
        if r.signalledHelperCount > 0 { kinds.append(L("헬퍼 \(PerformanceCopy.count(r.signalledHelperCount))개 종료 요청", "Asked \(PerformanceCopy.count(r.signalledHelperCount)) helpers to quit")) }
        var second: [String] = []
        if r.notDoneCount > 0 { second.append(L("\(PerformanceCopy.count(r.notDoneCount))개 건너뜀", "\(PerformanceCopy.count(r.notDoneCount)) skipped")) }
        if r.restoredCount > 0 { second.append(L("\(PerformanceCopy.count(r.restoredCount))개는 옮기지 못해 다시 켬", "Move failed. Re-enabled \(PerformanceCopy.count(r.restoredCount))")) }
        if r.timedOutCount > 0 { second.append(L("\(PerformanceCopy.count(r.timedOutCount))개 응답 없음", "\(PerformanceCopy.count(r.timedOutCount)) unresponsive")) }
        let duration = PerformanceCopy.duration(r.duration)
        var lines = [kinds.isEmpty ? L("바꾼 항목이 없어요", "Nothing changed") : kinds.joined(separator: " · ")]
        // The measured gain rides on the before → after line, so the first line stays one line. The run's duration
        // closes the last line: the failures' line when there are failures, else the change line (never a line of
        // its own).
        let freed = r.freedBytes > 0 ? L("실제로 \(PerformanceCopy.bytes(r.freedBytes)) 비움", "Freed \(PerformanceCopy.bytes(r.freedBytes))") : nil
        var change = [PerformanceCopy.beforeAfter(store), freed].compactMap { $0 }
        if second.isEmpty { change.append(duration) } else { second.append(duration) }
        lines.append(change.joined(separator: " · "))
        if !second.isEmpty { lines.append(second.joined(separator: " · ")) }
        return lines
    }
}

/// "결과": every step of the run in order (snapshots, then login items). Finished rows say what changed; failed or
/// skipped rows are danger-soft with the item's name, the reason in plain words and "다시 시도" (a fresh dry run of
/// that row into the confirmation sheet). The rows scroll inside the panel; what can be undone stays pinned below.
struct PerformanceResultPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The panel's height (read, not animated): below `shortHeight` the undo note keeps fewer lines.
    @State private var height: CGFloat = 0

    /// The panel is about 410 pt tall at the default 1200 x 760 and about 290 pt at the 900 x 600 minimum.
    private static let shortHeight: CGFloat = 360

    var body: some View {
        let store = model.performance
        let report = store.report
        let maintenance = report?.maintenance ?? []
        let items = report?.items ?? []
        let processes = report?.processes ?? []
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: GlintTheme.Space.m) {
                Text(L("결과", "Results")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if let report {
                    Text(report.notDoneCount > 0
                         ? L("\(PerformanceCopy.count(report.doneCount))개 처리 · \(PerformanceCopy.count(report.notDoneCount))개 건너뜀", "\(PerformanceCopy.count(report.doneCount)) processed · \(PerformanceCopy.count(report.notDoneCount)) skipped")
                         : L("\(PerformanceCopy.count(report.doneCount))개 처리", "\(PerformanceCopy.count(report.doneCount)) processed"))
                        .font(GlintTheme.Typography.callout)
                        .monospacedDigit()
                        .foregroundStyle(p.textSecondary)
                        .contentTransition(.numericText(value: Double(report.doneCount)))
                        .animation(PerformanceMotion.count(a.reduceMotion), value: report.doneCount)
                    if report.retryableCount > 1 {
                        Button {
                            store.requestRetry()
                        } label: {
                            Label(L("모두 다시 시도", "Retry All"), systemImage: "arrow.clockwise")
                        }
                        .buttonStyle(GlintInlineButtonStyle())
                    }
                }
            }
            .padding(.horizontal, GlintTheme.Space.xl)
            .frame(minHeight: GlintTheme.Size.bandHeight)
            GlintHairline()
            ScrollView {
                rows(maintenance, items, processes, store: store)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .glintScrollFade()
            GlintHairline()
            // Whole up to six lines (the rows above give up the height), four in a short panel (the 900 x 600 window,
            // where the rows need it more); past that, the end is reversible advice only (what cannot be undone comes
            // first), and the hover text has all of it.
            Text(note(report))
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(GlintTheme.Space.xxs)
                .lineLimit(height < Self.shortHeight ? 4 : 6)
                .fixedSize(horizontal: false, vertical: true)
                .help(note(report))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, GlintTheme.Space.xl)
                .padding(.vertical, GlintTheme.Space.m + GlintTheme.Space.xxs)
        }
        .frame(maxHeight: .infinity, alignment: .top)
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
        .glintPanel()
    }

    private func rows(_ maintenance: [MaintenanceStepResult], _ items: [LoginItemResult],
                      _ processes: [PerformanceStore.ProcessResult], store: PerformanceStore) -> some View {
        VStack(spacing: 0) {
            ForEach(maintenance) { r in
                let whole = r.step.task.isWholeTask
                let title = whole ? PerformanceCopy.taskTitle(r.step.task) : L("스냅샷 \(PerformanceCopy.snapshotTitle(date: r.step.id))", "Snapshot \(PerformanceCopy.snapshotTitle(date: r.step.id))")
                // A snapshot's title ends in its time, so it keeps its start and loses its end, never its middle.
                let truncation: Text.TruncationMode = whole ? .middle : .tail
                if r.outcome == .done {
                    doneRow(title: title, detail: PerformanceCopy.taskDoneText(r), badge: PerformanceCopy.taskDoneBadge(r.step.task),
                            truncation: truncation)
                } else {
                    failedRow(title: title, reason: whole ? PerformanceCopy.taskFailure(r) : PerformanceCopy.failure(r),
                              skipped: r.outcome == .skipped, store: store, retry: r.step.id, truncation: truncation)
                }
            }
            ForEach(items) { r in
                let title = "\(r.step.item.name) · \(PerformanceCopy.actionTitle(r.step.action, kind: r.step.item.kind))"
                if r.outcome == .done {
                    doneRow(title: title, detail: PerformanceCopy.doneText(r), badge: PerformanceCopy.doneBadge(r))
                } else {
                    failedRow(title: title, reason: PerformanceCopy.failure(r), skipped: r.outcome == .skipped,
                              store: store, retry: r.step.id)
                }
            }
            // A process that did not quit has no 다시 시도: a timed-out quit names where a force quit lives instead.
            ForEach(processes) { r in
                let title = PerformanceCopy.processResultTitle(r)
                if r.outcome.isDone {
                    doneRow(title: title, detail: PerformanceCopy.processDoneText(r), badge: PerformanceCopy.processDoneBadge(r))
                } else {
                    failedRow(title: title, reason: PerformanceCopy.processFailure(r), skipped: r.outcome == .vanished,
                              store: store, retry: nil)
                }
            }
        }
        .padding(.vertical, GlintTheme.Space.xs)
    }

    /// What can be undone, for what this run actually did: what cannot be undone first, then what was not done, then
    /// how to undo the rest, so a cut can only ever take reversible advice.
    private func note(_ report: PerformanceStore.Report?) -> String {
        guard let r = report else { return "" }
        var lines: [String] = []
        switch (r.snapshotCount > 0, r.freedBytes > 0) {
        case (true, true): lines.append(L("지운 스냅샷과 macOS가 비운 정리 가능 공간은 되돌릴 수 없어요.", "Snapshot deletion and space reclaimed by macOS cannot be undone."))
        case (true, false): lines.append(L("지운 스냅샷은 되돌릴 수 없어요.", "Deleted snapshots cannot be restored."))
        case (false, true): lines.append(L("macOS가 비운 정리 가능 공간은 되돌릴 수 없어요.", "Space reclaimed by macOS cannot be restored."))
        case (false, false): break
        }
        if r.notDoneCount > 0 { lines.append(L("하지 못한 항목은 그대로 있어요. 다시 시도하거나 다시 스캔해서 상태를 확인해 주세요.", "Failed items remain in place. Retry or scan again to check their status.")) }
        if r.disabledCount > 0 { lines.append(L("끈 항목은 다시 스캔한 뒤 ‘켜기’로 되돌릴 수 있어요.", "Rescan and choose Turn On to enable disabled items.")) }
        if r.trashedCount > 0 { lines.append(L("옮긴 설정 파일은 휴지통에서 ‘되돌려 놓기’로 되돌릴 수 있어요.", "Use Put Back in Trash to restore moved configuration files.")) }
        if r.unregisteredCount > 0 { lines.append(L("등록 해제한 항목은 \(PerformanceCopy.settingsPath)에서 다시 추가할 수 있어요.", "Add unregistered items again in \(PerformanceCopy.settingsPath).")) }
        if r.quitAppCount > 0 { lines.append(L("종료한 앱은 다시 열 수 있어요.", "You can reopen apps after quitting.")) }
        // A run of DNS · 색인 work alone (the first real helper run, 2026-11-03) changed something but left nothing to undo.
        return lines.isEmpty ? L("되돌릴 것이 없어요.", "Nothing to undo.") : lines.joined(separator: " ")
    }

    private func doneRow(title: String, detail: String, badge: String, truncation: Text.TruncationMode = .middle) -> some View {
        HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "checkmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(p.accentText)
                .frame(width: GlintTheme.Space.xxl)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                Text(title).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                    .lineLimit(1).truncationMode(truncation)
                    .help(title)
                Text(detail).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                    .lineLimit(1)
            }
            Spacer(minLength: GlintTheme.Space.s)
            GlintBadge(text: badge)
        }
        .padding(.horizontal, GlintTheme.Space.xl)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .accessibilityElement(children: .combine)
    }

    private func failedRow(title: String, reason: String, skipped: Bool, store: PerformanceStore, retry stepID: String?,
                           truncation: Text.TruncationMode = .middle) -> some View {
        HStack(spacing: GlintTheme.Space.m) {
            HStack(spacing: GlintTheme.Space.m) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(GlintTheme.Typography.glyphStatus)
                    .foregroundStyle(p.dangerText)
                    .frame(width: GlintTheme.Space.xxl)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: GlintTheme.Space.xxs) {
                    Text(title)
                        .font(GlintTheme.Typography.body.weight(.semibold))
                        .foregroundStyle(p.textPrimary)
                        .lineLimit(1)
                        .truncationMode(truncation)
                        .help(title)
                    Text(reason).font(GlintTheme.Typography.caption).foregroundStyle(p.textPrimary)
                        .lineLimit(1)
                }
                Spacer(minLength: GlintTheme.Space.s)
                Text(skipped ? L("건너뜀", "Skipped") : L("하지 못함", "Failed"))
                    .font(GlintTheme.Typography.callout.weight(.semibold))
                    .foregroundStyle(p.dangerText)
                    .fixedSize()
            }
            .accessibilityElement(children: .combine)
            // Opaque neutral button (never an inherited tint on the danger row: Frost's 2.45:1).
            if let stepID {
                Button {
                    store.requestRetry(stepID)
                } label: {
                    Label(L("다시 시도", "Retry"), systemImage: "arrow.clockwise")
                }
                .buttonStyle(GlintInlineButtonStyle())
                .accessibilityLabel(PerformanceCopy.retryLabel(title))
                .accessibilityHint(PerformanceCopy.retryHint)
            }
        }
        .padding(.horizontal, GlintTheme.Space.m)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .glintDangerRow(shape: .concentric)
        .padding(.horizontal, GlintTheme.Space.s)
        .padding(.vertical, 3)
        .accessibilityElement(children: .contain)
    }
}

/// "다음에 해 볼 만한 것" (DESIGN.md §10.11): where System Settings items are switched (with the button that opens
/// it), what the scan found that this run left alone, and the administrator tasks the helper would do (named by the
/// helper as it is now; how to get there is the entry's hover text). All three fit the default window. In a short one
/// the entries scroll under the title with their scroller shown and the bottom fading while more is below, so the
/// first entry's button comes whole and the panel says there is more.
struct PerformanceNextStepsPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.performance
        let broken = store.remainingBrokenItems.count
        let snapshots = store.remainingSnapshots.count
        let settings = store.systemSettingsItemCount
        let admin = store.adminTasks.map { PerformanceCopy.taskTitle($0.id) }
        let helper = model.helper.status
        VStack(alignment: .leading, spacing: 0) {
            Text(L("다음에 해 볼 만한 것", "Next steps")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                .accessibilityAddTraits(.isHeader)
                .padding([.horizontal, .top], GlintTheme.Space.panelPadding)
                .padding(.bottom, GlintTheme.Space.m)
            // Every entry at its full height when the column has room, else all of them scrolling under the title
            // (the panel surface stays outside the scroll view, so its halo is never clipped): the first entry and its
            // button come whole above the fold, the next one starts under the fade, and the scroller shows.
            ViewThatFits(in: .vertical) {
                entries(settings: settings, broken: broken, snapshots: snapshots, admin: admin, helper: helper, store: store)
                ScrollView {
                    entries(settings: settings, broken: broken, snapshots: snapshots, admin: admin, helper: helper, store: store)
                }
                .scrollBounceBehavior(.basedOnSize)
                .scrollIndicators(.visible)
                .scrollIndicatorsFlash(onAppear: true)
                .glintScrollFade()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    private func settingsEntry(_ settings: Int, store: PerformanceStore) -> some View {
        // The count and its counter never part at a line end (U+2060 WORD JOINER between them).
        entry(symbol: PerformanceCopy.settingsSymbol, title: PerformanceCopy.openSettings,
              detail: settings > 0
                  ? L("앱 백그라운드 항목과 로그인할 때 여는 항목 \(PerformanceCopy.count(settings))\u{2060}개는 macOS가 관리해요.", "macOS manages \(PerformanceCopy.count(settings)) background and login items.")
                  : L("앱 백그라운드 항목과 로그인할 때 여는 항목은 macOS가 관리해요.", "macOS manages bundled background tasks and apps opened at login.")) {
            Button {
                Task { _ = await store.openLoginItemsSettings() }
            } label: {
                Label(L("시스템 설정 열기", "Open System Settings"), systemImage: PerformanceCopy.settingsSymbol)
            }
            .buttonStyle(GlintInlineButtonStyle())
            .help(PerformanceCopy.settingsPath)
        }
    }

    private func entries(settings: Int, broken: Int, snapshots: Int, admin: [String], helper: HelperStatus,
                         store: PerformanceStore) -> some View {
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            settingsEntry(settings, store: store)
            if broken + snapshots > 0 {
                GlintHairline()
                entry(symbol: "arrow.clockwise", title: L("그대로 둔 항목", "Unchanged items"),
                      detail: L("\(PerformanceCopy.attentionBreakdown(broken: broken, snapshots: snapshots))가 남아 있어요. 다시 스캔하면 다시 고를 수 있어요.", "\(PerformanceCopy.attentionBreakdown(broken: broken, snapshots: snapshots)) remaining. Scan again to select."))
            }
            if !admin.isEmpty {
                GlintHairline()
                entry(symbol: "lock.shield", title: PerformanceCopy.adminEntryTitle(helper), detail: admin.joined(separator: " · "))
                    .help(PerformanceCopy.helperReason(helper))
                    .accessibilityHint(PerformanceCopy.helperReason(helper))
            }
        }
        .padding(.horizontal, GlintTheme.Space.panelPadding)
        .padding(.bottom, GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func entry(symbol: String, title: String, detail: String) -> some View {
        entry(symbol: symbol, title: title, detail: detail, hasAction: false) { EmptyView() }
    }

    private func entry<Action: View>(symbol: String, title: String, detail: String, hasAction: Bool = true,
                                     @ViewBuilder action: () -> Action) -> some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.m) {
            Image(systemName: symbol)
                .font(GlintTheme.Typography.glyphRow)
                .foregroundStyle(p.textSecondary)
                .frame(width: GlintTheme.Space.l + GlintTheme.Space.xxs)
                .padding(.top, 1)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                Text(title).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                Text(detail)
                    .font(GlintTheme.Typography.caption)
                    .foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Space.xxs)
                    .fixedSize(horizontal: false, vertical: true)
                if hasAction {
                    action()
                        .padding(.top, GlintTheme.Space.xxs)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }
}

/// "감사 기록": the deletion log every plist moved to the Trash is written to, with a Finder button beside the title
/// (one line shorter than under it, so the column keeps room for the next steps above). `compact` (a short window):
/// what the log holds moves to the hover text, the path stays.
struct PerformanceAuditPanel: View {
    var compact = false
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    private static let purpose = L("휴지통으로 옮긴 설정 파일마다 한 줄씩 남겨요.", "One entry per configuration file moved to Trash.")

    var body: some View {
        let store = model.performance
        VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
            HStack(alignment: .center, spacing: GlintTheme.Space.s) {
                Text(L("감사 기록", "Audit log")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: GlintTheme.Space.s)
                Button {
                    Task { await store.revealDeletionLog() }
                } label: {
                    Label(L("Finder에서 보기", "Show in Finder"), systemImage: "folder")
                }
                .buttonStyle(GlintInlineButtonStyle())
                .accessibilityHint(L("감사 기록 파일을 Finder에서 보여 줘요", "Show audit log in Finder"))
            }
            if !compact {
                Text(Self.purpose).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
            }
            Text(PerformanceCopy.tilde(store.deletionLogURL.path(percentEncoded: false)))
                .font(GlintTheme.Typography.path)
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
                .truncationMode(.head)
                .textSelection(.enabled)
                .help(compact ? Self.purpose : "")
                .accessibilityHint(compact ? Self.purpose : "")
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}
