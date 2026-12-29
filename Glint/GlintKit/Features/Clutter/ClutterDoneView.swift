import GlintCore
import SwiftUI

// MARK: - Confirm sheet

/// What the removal will do, from the dry-run plan: count, size, and that it goes to the Trash (recoverable until the
/// Trash is emptied). Items the plan leaves out (iCloud, admin rights) are named under their own band, and a plan
/// that removes anything permanently makes the confirm destructive (red, never the Return default; Esc still
/// cancels). A plan with nothing left to move (every item refused at the dry run: gone, changed, expired) has nothing
/// to confirm: one 닫기 that answers Return and Esc (`dismissOnly`), never a button that promises a move it would not
/// make. A sheet has no aurora behind it, so nothing in it draws a halo.
struct ClutterConfirmSheet: View {
    let plan: DisposalPlan
    var cancel: () -> Void
    var confirm: () -> Void

    /// Rows shown before the list scrolls.
    private static let visibleRows = 6

    var body: some View {
        let rowCount = plan.items.count + plan.refused.count
        let bands = plan.refused.isEmpty ? 0 : ReviewTableHeader.height
        GlintConfirmSheet(title: plan.items.isEmpty ? L("옮길 수 있는 파일이 없어요", "No eligible files") : L("휴지통으로 옮길까요?", "Move to Trash?"),
                          message: Self.message(plan),
                          confirmTitle: Self.confirmTitle(plan),
                          destructive: Self.isDestructive(plan),
                          dismissOnly: Self.isDismissOnly(plan),
                          cancel: cancel,
                          confirm: confirm) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(plan.items.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { GlintHairline(leadingInset: ClutterLayout.sheetNameLeading) }
                        ClutterPlanRow(item: item)
                    }
                    if !plan.refused.isEmpty {
                        GlintSectionBand(title: L("옮기지 않는 항목 \(plan.refused.count.formatted())개", "\(plan.refused.count.formatted()) items excluded"))
                        ForEach(Array(plan.refused.enumerated()), id: \.element.candidateID) { index, refused in
                            if index > 0 { GlintHairline(leadingInset: ClutterLayout.sheetNameLeading) }
                            ClutterRefusedRow(item: refused)
                        }
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .scrollBounceBehavior(.basedOnSize)
            .frame(height: CGFloat(min(rowCount, Self.visibleRows)) * (GlintTheme.Space.itemRowHeight + 1) + bands)
        }
        .environment(\.glintHaloEnabled, false)
    }

    /// Nothing left to move: the sheet only closes.
    static func isDismissOnly(_ plan: DisposalPlan) -> Bool { plan.items.isEmpty }

    /// The button says what it does (§10.12): 닫기 for an empty plan, else what the confirm will do.
    static func confirmTitle(_ plan: DisposalPlan) -> String {
        if isDismissOnly(plan) { return L("닫기", "Close") }
        return permanentCount(plan) > 0 ? L("옮기고 영구 삭제", "Move and Delete Permanently") : L("휴지통으로 옮기기", "Move to Trash")
    }

    /// Red, and never the Return default, when anything would be removed for good.
    static func isDestructive(_ plan: DisposalPlan) -> Bool { !isDismissOnly(plan) && permanentCount(plan) > 0 }

    private static func permanentCount(_ plan: DisposalPlan) -> Int {
        plan.items.filter { if case .removePermanently = $0.method { true } else { false } }.count
    }

    static func message(_ plan: DisposalPlan) -> String {
        var lines: [String] = []
        let permanent = plan.items.filter { if case .removePermanently = $0.method { true } else { false } }
        // A Downloads folder or package is an item, not a file.
        let noun = plan.items.contains { $0.candidate.fingerprint.fileType & 0o170000 == 0o040000 } ? L("항목", "Items") : L("파일", "Files")
        if !plan.items.isEmpty {
            let trashed = plan.items.count - permanent.count
            if permanent.isEmpty {
                lines.append(L("\(noun) \(plan.items.count.formatted())개, \(ClutterCopy.bytes(plan.estimatedBytes))를 휴지통으로 옮겨요. 영구 삭제하지 않아요. 휴지통을 비우기 전까지 Finder에서 되돌릴 수 있어요.", "Move \(noun) (\(plan.items.count.formatted()) items, \(ClutterCopy.bytes(plan.estimatedBytes))) to Trash. No permanent deletion. Restore in Finder before emptying Trash."))
            } else {
                lines.append(L("파일 \(trashed.formatted())개는 휴지통으로 옮기고, 이미 휴지통에 있는 \(permanent.count.formatted())개는 영구 삭제해요. 영구 삭제한 파일은 되돌릴 수 없어요.", "Move \(trashed.formatted()) files to Trash and permanently delete \(permanent.count.formatted()) already in Trash. Permanent deletion cannot be undone."))
            }
        }
        if !plan.refused.isEmpty {
            lines.append(L("iCloud에 동기화되는 파일처럼 옮길 수 없는 \(plan.refused.count.formatted())개는 그대로 둬요.", "Leave \(plan.refused.count.formatted()) ineligible items, including iCloud files, in place."))
        }
        if !plan.needsAdmin.isEmpty {
            lines.append(L("관리자 권한이 필요한 \(plan.needsAdmin.count.formatted())개는 이번에 옮기지 않아요.", "Skip \(plan.needsAdmin.count.formatted()) items requiring admin access."))
        }
        return lines.joined(separator: " ")
    }
}

/// Sheet row: icon, name over the head-truncated path, size. Only a permanent removal carries a badge (the message
/// already says everything else goes to the Trash).
private struct ClutterPlanRow: View {
    let item: PlannedDisposal
    @Environment(\.glintPalette) private var p

    var body: some View {
        let permanent: Bool = if case .removePermanently = item.method { true } else { false }
        HStack(spacing: ReviewItemRow.columnSpacing) {
            Image(systemName: ClutterDuplicatesPanel.symbol(for: item.candidate.name))
                .font(GlintTheme.Typography.glyphRow)
                .foregroundStyle(p.textSecondary)
                .frame(width: ReviewItemRow.iconColumn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.candidate.name).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Text(ClutterCopy.displayPath(item.candidate)).font(GlintTheme.Typography.path).foregroundStyle(p.textTertiary)
                    .lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            if permanent {
                GlintBadge(text: L("영구 삭제", "Delete Permanently"), symbol: "exclamationmark.circle.fill")
            }
            Text(ClutterCopy.bytes(item.candidate.allocatedBytes))
                .font(GlintTheme.Typography.bodyNumeral)
                .foregroundStyle(p.textPrimary)
                .frame(width: ReviewItemRow.sizeColumn, alignment: .trailing)
        }
        .padding(.horizontal, ReviewItemRow.inset)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .accessibilityElement(children: .combine)
        .accessibilityValue(permanent ? L("영구 삭제", "Delete Permanently") : L("휴지통으로 옮김", "Move to Trash"))
    }
}

private struct ClutterRefusedRow: View {
    let item: RefusedItem
    @Environment(\.glintPalette) private var p

    var body: some View {
        HStack(spacing: ReviewItemRow.columnSpacing) {
            Image(systemName: item.refusal == .cloudSynced ? "icloud" : "lock.fill")
                .font(GlintTheme.Typography.glyphRow)
                .foregroundStyle(p.textSecondary)
                .frame(width: ReviewItemRow.iconColumn)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text((item.path as NSString).lastPathComponent).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                // A reason, not a path: secondary ink (tertiary is for path lines only).
                Text(item.refusal == .cloudSynced ? L("iCloud에 동기화되는 파일이라 그대로 둬요", "Synced with iCloud. Left in place.") : L("안전 검사 때문에 그대로 둬요", "Left in place after safety checks"))
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
            }
            Spacer(minLength: 8)
            GlintBadge(text: L("옮기지 않음", "Not moved"))
        }
        .padding(.horizontal, ReviewItemRow.inset)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Done

/// Done (DESIGN.md §10.11): the moved size as the hero (SummaryHero plays ring close → check → count-up itself, once per
/// run: a return visit shows it at rest), then the result panel filling the height (what stayed behind first, each
/// with its reason and "다시 시도" where that can work; then every moved file under its kind; the undo copy and
/// "휴지통에서 보기") and the next steps with what emptying the Trash would give. The panels rise once the ring has
/// closed; the sidebar disk footer is re-read after the whole sequence (`Motion.completionSequence`), so its bar
/// shrinks last (§7 완료, §10.1), or at once when the hero shows its final frame at once (Reduce Motion, a return
/// visit).
struct ClutterDoneView: View {
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a

    var body: some View {
        let store = model.clutter
        let token = ClutterRevealToken.done(store.report)
        VStack(alignment: .leading, spacing: GlintTheme.Space.xxxl) {
            SummaryHero(amount: .bytes(store.movedBytes), verb: L("휴지통으로 옮겼어요", "Moved to Trash"), facts: Self.facts(store),
                        eyebrowKo: L("옮기기 완료", "Move complete"), eyebrowEn: "done", playID: token)
            // The next steps keep the side column while the result panel keeps room for a failed row on one line
            // (`ClutterLayout.resultPanelMin`); a narrower column (the 900 pt window) narrows them instead, and the
            // result rows fold under their names (ClutterResultPanel).
            ViewThatFits(in: .horizontal) {
                panels(nextWidth: GlintTheme.Size.sideColumn, token: token)
                panels(nextWidth: ClutterLayout.doneNextNarrow, token: token)
            }
            // The panels take the height left, never more: a short window shortens the list (it scrolls) and the
            // next steps (they drop their projection), and never pushes the screen out of the window.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, ClutterLayout.doneTop)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .task(id: token) {
            if !a.reduceMotion, let token, !GlintRevealLedger.hasPlayed(token) {
                // Cut short when the screen goes away; the disk is re-read all the same (the footer is the app's).
                try? await Task.sleep(for: .seconds(GlintTheme.Motion.completionSequence))
            }
            await model.refreshDisk()
        }
    }

    private func panels(nextWidth: CGFloat, token: String?) -> some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.gridGap) {
            ClutterResultPanel()
                .frame(minWidth: 0, idealWidth: ClutterLayout.resultPanelMin, maxWidth: .infinity, maxHeight: .infinity,
                       alignment: .top)
                .glintReveal(index: 0, token: token, delay: GlintTheme.Motion.ringClose)
            ClutterNextPanel()
                .frame(width: nextWidth)
                .glintReveal(index: 1, token: token, delay: GlintTheme.Motion.ringClose)
        }
    }

    /// The hero's facts. The time is the removals' own work (`removalSeconds`, summed over a retry), never the span
    /// of the merged report, which also holds the time the user spent on the done screen and the sheet.
    static func facts(_ store: ClutterStore) -> [String] {
        let moved = store.movedResults.count
        let failed = store.failedResults.count
        var first = L("파일 \(moved.formatted())개 옮김", "Moved \(moved.formatted()) files")
        if failed > 0 { first += L(" · \(failed.formatted())개 건너뜀", " · \(failed.formatted()) skipped") }
        if let work = store.removalSeconds {
            first += L(" · \(max(Int(work.rounded()), 1))초", " · \(max(Int(work.rounded()), 1))s")
        }
        var lines = [first]
        // Moving to the Trash frees nothing yet: the before → after line only when the free space really moved.
        if let before = store.report?.availableImportantBefore, let after = store.report?.availableImportantAfter,
           ClutterCopy.bytes(before) != ClutterCopy.bytes(after) {
            lines.append(L("여유 공간 \(ClutterCopy.bytes(before)) → \(ClutterCopy.bytes(after))", "Free space \(ClutterCopy.bytes(before)) → \(ClutterCopy.bytes(after))"))
        }
        if store.trashedBytes > 0 {
            lines.append(SpaceReading.trash(store.trashedBytes))
        }
        return lines
    }
}

/// "결과": items that stayed where they were (named, with the reason and "다시 시도" where it can work), then one row
/// per kind that reached the Trash with its files under it, then what can be undone.
struct ClutterResultPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.clutter
        let lines = store.doneLines
        let failed = store.failedResults
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("결과", "Results")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer()
                Text(failed.isEmpty ? L("\(store.movedResults.count.formatted())개 옮김", "\(store.movedResults.count.formatted()) moved")
                                    : L("\(store.movedResults.count.formatted())개 옮김 · \(failed.count.formatted())개 건너뜀", "\(store.movedResults.count.formatted()) moved · \(failed.count.formatted()) skipped"))
                    .font(GlintTheme.Typography.callout)
                    .monospacedDigit()
                    .foregroundStyle(p.textSecondary)
            }
            .padding(.horizontal, GlintTheme.Space.xl)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    // What stayed behind first: a long list of moved files never pushes it out of sight.
                    ForEach(failed) { r in
                        failedRow(r, store: store)
                    }
                    ForEach(lines) { line in
                        doneRow(line)
                        ForEach(store.movedResults(of: line.kind)) { r in
                            movedRow(r, store: store)
                        }
                        GlintHairline(leadingInset: ClutterLayout.resultChildInset)
                    }
                }
            }
            .contentMargins(.bottom, GlintTheme.Space.s, for: .scrollContent)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: .infinity)
            GlintHairline()
            // The undo copy is never cut: beside "휴지통에서 보기" while the panel is wide, above it when narrow.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: GlintTheme.Space.m) {
                    undoNote
                        .frame(minWidth: 0, idealWidth: ClutterLayout.resultFooterTextIdeal, maxWidth: .infinity,
                               alignment: .leading)
                    trashButton(store)
                }
                VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
                    undoNote.frame(maxWidth: .infinity, alignment: .leading)
                    trashButton(store)
                }
            }
            .padding(.horizontal, GlintTheme.Space.xl)
            .padding(.vertical, ClutterLayout.resultFooterVertical)
        }
        .glintPanel()
    }

    private var undoNote: some View {
        Text(L("옮긴 파일은 휴지통에 있어요. 휴지통을 비우기 전까지 Finder의 휴지통에서 ‘되돌려 놓기’로 되돌릴 수 있어요. 비운 휴지통은 되돌릴 수 없어요.", "Moved files are in Trash. Use Put Back in Finder to restore them. Emptying Trash cannot be undone."))
            .font(GlintTheme.Typography.callout)
            .foregroundStyle(p.textSecondary)
            .lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private func trashButton(_ store: ClutterStore) -> some View {
        if store.movedResults.contains(where: { $0.trashedPath != nil }) {
            Button {
                Task { await model.clutter.revealTrashed() }
            } label: {
                Label(L("휴지통에서 보기", "Show in Trash"), systemImage: "trash")
            }
            .buttonStyle(GlintInlineButtonStyle())
            .fixedSize()
            .accessibilityHint(L("옮긴 파일을 Finder의 휴지통에서 보여 줘요", "Show moved files in Finder’s Trash"))
        }
    }

    private func doneRow(_ line: ClutterStore.DoneLine) -> some View {
        // Spacing m: the moved files under this row start at its title (`resultChildInset`).
        HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "checkmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(p.accentText)
                .frame(width: ClutterLayout.resultGlyph)
                .accessibilityHidden(true)
            Text(ClutterCopy.kindTitle(line.kind)).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
            Spacer()
            Text(L("\(line.count.formatted())개", "\(line.count.formatted())"))
                .font(GlintTheme.Typography.bodyNumeral)
                .foregroundStyle(p.textSecondary)
            Text(ClutterCopy.bytes(line.bytes))
                .font(GlintTheme.Typography.numeralInline)
                .foregroundStyle(p.textPrimary)
                .frame(width: ClutterLayout.resultSize, alignment: .trailing)
        }
        .padding(.horizontal, GlintTheme.Space.xl)
        .frame(height: ClutterLayout.resultKindRow)
        .accessibilityElement(children: .combine)
        .accessibilityValue(L("휴지통으로 옮김", "Move to Trash"))
    }

    /// One moved file under its kind: name over where it was (head-truncated), size.
    private func movedRow(_ r: DisposalItemResult, store: ClutterStore) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(store.plannedName(r.id) ?? (r.path as NSString).lastPathComponent)
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(ClutterScanningView.tilde((r.path as NSString).deletingLastPathComponent))
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            Spacer(minLength: 8)
            if let bytes = store.plannedBytes(r.id) {
                Text(ClutterCopy.bytes(bytes)).font(GlintTheme.Typography.bodyNumeral).foregroundStyle(p.textSecondary)
                    .frame(width: ClutterLayout.resultSize, alignment: .trailing)
            }
        }
        .padding(.leading, ClutterLayout.resultChildInset)
        .padding(.trailing, GlintTheme.Space.xl)
        .frame(height: ClutterLayout.resultFileRow)
        .accessibilityElement(children: .combine)
    }

    /// A row that stayed behind (§10.11): the file by name with its reason, its size, "다시 시도" where that can work, and
    /// the status. On one line while the name keeps `resultFailedNameIdeal` beside the rest; in a narrow panel (the
    /// 900 pt window) the size, the button and the status move to a second line under the name and reason, so neither
    /// is crushed to "…" and no number or status wraps a syllable per line.
    private func failedRow(_ r: DisposalItemResult, store: ClutterStore) -> some View {
        let name = store.plannedName(r.id) ?? (r.path as NSString).lastPathComponent
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: GlintTheme.Space.m) {
                failedGlyph
                failedTitle(r, name: name, store: store)
                    .frame(minWidth: ClutterLayout.resultFailedNameMin, idealWidth: ClutterLayout.resultFailedNameIdeal,
                           maxWidth: .infinity, alignment: .leading)
                    .layoutPriority(1)
                failedTrailing(r, name: name, store: store)
            }
            VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
                HStack(spacing: GlintTheme.Space.m) {
                    failedGlyph
                    failedTitle(r, name: name, store: store)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                HStack(spacing: GlintTheme.Space.m) {
                    failedTrailing(r, name: name, store: store, spread: true)
                }
                .padding(.leading, ClutterLayout.resultGlyph + GlintTheme.Space.m)
            }
            .padding(.vertical, GlintTheme.Space.s)
        }
        .padding(.horizontal, GlintTheme.Space.m)
        .frame(minHeight: ClutterLayout.resultFailedRow)
        .glintDangerRow()
        .padding(.horizontal, GlintTheme.Space.s)
        .padding(.vertical, GlintTheme.Space.xs)
        .accessibilityElement(children: .contain)
    }

    private var failedGlyph: some View {
        Image(systemName: "exclamationmark.circle.fill")
            .font(GlintTheme.Typography.glyphStatus)
            .foregroundStyle(p.dangerText)
            .frame(width: ClutterLayout.resultGlyph)
            .accessibilityHidden(true)
    }

    private func failedTitle(_ r: DisposalItemResult, name: String, store: ClutterStore) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name)
                .font(GlintTheme.Typography.body.weight(.semibold))
                .foregroundStyle(p.textPrimary)
                .lineLimit(1)
                .truncationMode(.middle)
            Text(ClutterCopy.reason(r, canRetry: store.canRetry(r))).font(GlintTheme.Typography.caption).foregroundStyle(p.textPrimary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Size, "다시 시도" and the status, each at its own width (never wrapped). `spread`: the second line of a folded
    /// row, where the size stays at the start and the button and the status go to the end.
    @ViewBuilder
    private func failedTrailing(_ r: DisposalItemResult, name: String, store: ClutterStore, spread: Bool = false) -> some View {
        // This row's dry run has taken a moment: it says so ("준비 중", the bar's busy word), and every "다시 시도"
        // waits (the store takes one at a time).
        let checking = store.showsPlanning && store.retryingID == r.id
        if let bytes = store.plannedBytes(r.id) {
            Text(ClutterCopy.bytes(bytes)).font(GlintTheme.Typography.bodyNumeral).foregroundStyle(p.textSecondary)
                .lineLimit(1)
                .fixedSize()
        }
        if spread { Spacer(minLength: GlintTheme.Space.s) }
        if store.canRetry(r) {
            Button {
                model.clutter.requestRetry(r)
            } label: {
                HStack(spacing: 4) {
                    if checking {
                        ProgressView().controlSize(.mini)
                    } else {
                        Image(systemName: "arrow.clockwise")
                    }
                    Text(checking ? L("준비 중", "Preparing") : L("다시 시도", "Retry"))
                }
            }
            .buttonStyle(GlintInlineButtonStyle())
            .fixedSize()
            .disabled(store.showsPlanning)
            .accessibilityLabel(L("\(name) 다시 시도", "Retry \(name)"))
            .accessibilityValue(checking ? L("준비 중", "Preparing") : "")
            .accessibilityHint(L("이 파일만 다시 확인하고 옮길지 물어봐요", "Recheck only this file and ask before moving"))
        }
        Text(r.outcome == .partial ? L("일부 남음", "Some left") : L("옮기지 않음", "Not moved"))
            .font(GlintTheme.Typography.callout.weight(.semibold))
            .foregroundStyle(p.dangerText)
            .lineLimit(1)
            .fixedSize()
    }
}

/// "다음에 해 볼 만한 것": what emptying the Trash would give (number first, the disk bar with the moved files inside
/// "used"), then the next steps as row buttons (hover frost, press, keyboard focus ring on the row).
struct ClutterNextPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.clutter
        let remaining = store.result?.files.count ?? 0
        // A short window keeps the next steps and drops the projection first (the hero's facts say what emptying the
        // Trash would give).
        ViewThatFits(in: .vertical) {
            content(store, remaining: remaining, projection: true)
            content(store, remaining: remaining, projection: false)
        }
        .padding(.vertical, GlintTheme.Space.panelPadding)
        .padding(.horizontal, GlintTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    private func content(_ store: ClutterStore, remaining: Int, projection: Bool) -> some View {
        VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
            Text(L("다음에 해 볼 만한 것", "Next steps")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                .padding(.horizontal, GlintTheme.Space.s)
                .padding(.bottom, GlintTheme.Space.xs)
            if projection, let usage = model.startupDisk?.usage, store.trashedBytes > 0 {
                trashProjection(usage: usage, trashed: store.trashedBytes)
                    .padding(.horizontal, GlintTheme.Space.s)
                    .padding(.bottom, GlintTheme.Space.s)
                GlintHairline()
                    .padding(.horizontal, GlintTheme.Space.s)
                    .padding(.bottom, GlintTheme.Space.xs)
            }
            next(symbol: "trash", title: L("휴지통 비우기", "Empty Trash"), detail: L("정리에서 비우면 공간이 생겨요", "Empty Trash in Cleanup to free space")) {
                model.selectedModule = .cleanup
            }
            next(symbol: "tray.full", title: L("남은 잡동사니", "Remaining clutter"), detail: L("파일 \(remaining.formatted())개 · 다시 살펴보기", "\(remaining.formatted()) files · Review again")) {
                store.backToResults()
            }
            next(symbol: "clock.arrow.circlepath", title: L("옮긴 기록", "Move history"), detail: L("언제 무엇을 옮겼는지 보기", "View items and move times")) {
                model.showHistory = true
            }
        }
    }

    /// "휴지통을 비우면 52.3 GB 사용 가능": the moved files still count as used until the Trash is emptied. Numbers by
    /// ByteCountText, so they read the same as the sidebar footer, and purgeable space is its own segment, so the bar
    /// adds up to the footer's disk. (Not `GlintProjectionPanel`: this sits inside the next-steps panel, and its part
    /// is "그중 휴지통", not a selection.) The bar animates its own widths when the disk re-read lands.
    private func trashProjection(usage: VolumeUsage, trashed: ByteCount) -> some View {
        let after = usage.free + trashed
        let parts = ByteCountText.split(after)
        var segments: [StorageSegment] = [
            .init(kind: .used, value: Double(max(usage.used - trashed, 0)), label: L("사용 중", "In use"), valueText: ClutterCopy.bytes(usage.used)),
            .init(kind: .selected, value: Double(trashed), label: L("그중 휴지통", "In Trash"), valueText: ClutterCopy.bytes(trashed)),
        ]
        if usage.purgeable > 0 {
            segments.append(.init(kind: .purgeable, value: Double(usage.purgeable), label: L("정리 가능", "Purgeable"),
                                  valueText: ClutterCopy.bytes(usage.purgeable)))
        }
        segments.append(.init(kind: .free, value: Double(usage.free), label: L("남음", "Left"), valueText: ClutterCopy.bytes(usage.free)))
        return VStack(alignment: .leading, spacing: 6) {
            GlintEyebrow(ko: L("휴지통을 비우면", "After emptying Trash"))
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                GlintNumeral(value: parts.value, unit: parts.unit, size: .tile)
                Text(L("사용 가능", "Available")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
            }
            StorageBar(segments: segments, height: ClutterLayout.trashBarHeight)
            .padding(.top, 2)
            Text(L("여유 공간 \(ClutterCopy.bytes(usage.free)) → \(ClutterCopy.bytes(after))", "Free space \(ClutterCopy.bytes(usage.free)) → \(ClutterCopy.bytes(after))"))
                .font(GlintTheme.Typography.captionNumeral)
                .foregroundStyle(p.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private func next(symbol: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: GlintTheme.Space.m) {
                GlintIconWell(symbol: symbol, size: GlintTheme.Size.iconWellRow)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                    Text(detail).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).monospacedDigit()
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(GlintTheme.Typography.glyphInline).foregroundStyle(p.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, GlintTheme.Space.s)
            .frame(minHeight: ClutterLayout.nextRowMin)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle())
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}
