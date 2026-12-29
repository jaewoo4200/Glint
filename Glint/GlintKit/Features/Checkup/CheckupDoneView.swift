import GlintCore
import SwiftUI

/// 점검 완료 (research/design/final-renders/cleanup-done-*, DESIGN.md §10.11): the cleaned size as the biggest thing
/// on screen with the facts (items, skipped, time, free space before → after), the per-area results with every item
/// that was not disposed named and retryable, what can be undone, what is worth doing next, where the audit trail
/// lives, and the start-up disk as it is now.
///
/// Motion (§7 완료, one thing at a time): SummaryHero plays ring close → check → count-up once per run (`playID`: a
/// return visit through the sidebar shows the final frame); the panels rise once the ring has closed and the check is
/// drawn (`CheckupMotion.doneRevealDelay`, the wait 앱's done screen uses), on the same token, so a return visit shows
/// them at rest; only then (`Motion.completionSequence`) is the start-up disk re-read, so the sidebar footer and the
/// disk panel here shrink their bars and roll their numbers as the last step, and the backdrop blooms. Reduce Motion:
/// the final frame and the panels at once, the disk re-read immediately.
struct CheckupDoneView: View {
    let onRetry: ([LocationKey]) -> Void
    @Environment(AppModel.self) private var model
    @GlintA11yState private var a
    /// The failure row whose "다시 시도" is planning (it shows the spinner while `isPlanning`).
    @State private var retrying: LocationKey?
    @State private var contentWidth: CGFloat = 0

    /// One completion sequence per run (a retry run is a new one).
    static func playID(_ report: CheckupStore.Report) -> String {
        "checkup.done.\(report.finishedAt.timeIntervalSinceReferenceDate)"
    }

    var body: some View {
        let store = model.checkup
        if let report = store.report {
            ScrollView {
                VStack(alignment: .leading, spacing: GlintTheme.Space.xxl) {
                    SummaryHero(amount: report.cleanedBytes == 0 && report.performance != nil ? .count(report.cleanedCount, unit: L("개", " items")) : .bytes(report.cleanedBytes),
                                verb: report.cleanedBytes == 0 && report.performance != nil ? L("처리했어요", "processed") : L("정리했어요", "cleaned"), facts: facts(report),
                                eyebrowKo: L("점검 완료", "Checkup complete"), eyebrowEn: "done", playID: Self.playID(report))
                        // "여유 공간을 다시 재는 중" → "여유 공간 A → B" when the re-read lands (after the sequence).
                        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: report.diskFreeAfter)
                    SpaceReport(before: report.diskFreeBefore, after: report.diskFreeAfter, planned: store.plannedTotal,
                                removed: report.freedBytes, trash: report.trashedBytes, protected: store.excludedCount,
                                skipped: max(0, report.skippedCount - store.excludedCount))
                    columns(report, store)
                    diskPanel
                        .glintReveal(index: 2, token: Self.playID(report), delay: CheckupMotion.doneRevealDelay)
                }
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(.horizontal, GlintTheme.Space.contentInset)
                .padding(.top, GlintTheme.Space.l)
                .padding(.bottom, GlintTheme.Space.actionBarReserve)
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { contentWidth = $0 }
            .task(id: report.finishedAt) { await refreshDisk(after: report) }
        }
    }

    private func columns(_ report: CheckupStore.Report, _ store: CheckupStore) -> some View {
        let stacked = contentWidth < 860
        let layout = stacked
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: GlintTheme.Space.gridGap))
            : AnyLayout(HStackLayout(alignment: .top, spacing: GlintTheme.Space.gridGap))
        return layout {
            // "다시 시도" waits for a dry run already out, and for a 정리 / 잡동사니 disposal underway (its run would
            // cancel that one half way; the store refuses it too).
            CheckupResultsPanel(report: report, explanation: store.undoExplanation(report),
                                reason: store.failureReason, retrying: store.isPlanning ? retrying : nil,
                                canRetry: !store.isPlanning && store.runningModule == nil) { id in
                retrying = id
                onRetry([id])
            }
            .glintReveal(index: 0, token: Self.playID(report), delay: CheckupMotion.doneRevealDelay)
            VStack(spacing: GlintTheme.Space.gridGap) {
                if !store.suggestions.isEmpty {
                    CheckupSuggestionsPanel(areas: store.suggestions)
                }
                if let performance = report.performance {
                    VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
                        Text(L("성능 작업 \(performance.doneCount)개 완료 · \(performance.notDoneCount)개 건너뜀", "\(performance.doneCount) performance tasks complete · \(performance.notDoneCount) skipped"))
                            .font(GlintTheme.Typography.callout)
                        Button(L("성능 결과 보기", "View Performance results")) { model.select(.performance) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(GlintTheme.Space.panelPadding)
                    .glintPanel()
                }
                CheckupAuditPanel(path: CheckupCopy.path(store.deletionLogURL.path(percentEncoded: false)))
            }
            .frame(width: stacked ? nil : GlintTheme.Size.sideColumn)
            .glintReveal(index: 1, token: Self.playID(report), delay: CheckupMotion.doneRevealDelay)
        }
    }

    @ViewBuilder private var diskPanel: some View {
        if let disk = model.startupDisk, let usage = disk.usage {
            CheckupDiskPanel(name: disk.name, used: usage.used, purgeable: usage.purgeable, free: usage.free)
        }
    }

    /// The footer and the "after" number must change on this screen (DESIGN.md §10.1, §12.2), after the hero's
    /// sequence (§7: the disk bar shrinks last). The re-read itself is not tied to this view: leaving the screen during
    /// the sequence still refreshes the footer, and the report records it only if it is still the same run.
    private func refreshDisk(after report: CheckupStore.Report) async {
        guard model.checkup.sampleFree == nil, report.diskFreeAfter == nil else { return }
        // A sequence that already played (a return visit) has nothing left to wait for.
        if !a.reduceMotion, !GlintRevealLedger.hasPlayed(Self.playID(report)) {
            try? await Task.sleep(for: .seconds(GlintTheme.Motion.completionSequence))
        }
        let model = model
        let finishedAt = report.finishedAt
        await Task {
            await model.refreshDisk()
            let store = model.checkup
            if store.report?.finishedAt == finishedAt { store.recordDiskFreeAfter(model.startupDisk?.usage?.free) }
        }.value
    }

    private func facts(_ report: CheckupStore.Report) -> [String] {
        var first = L("항목 \(CheckupCopy.count(report.cleanedCount))개 정리", "\(CheckupCopy.count(report.cleanedCount)) items cleaned")
        if report.skippedCount > 0 { first += L(" · \(CheckupCopy.count(report.skippedCount))개 건너뜀", " · \(CheckupCopy.count(report.skippedCount)) skipped") }
        first += " · \(CheckupCopy.duration(report.duration))"
        var lines = [first]
        lines.append(SpaceReading.summary(before: report.diskFreeBefore, after: report.diskFreeAfter))
        if report.trashedBytes > 0 { lines.append(SpaceReading.trash(report.trashedBytes)) }
        return lines
    }
}

/// "영역별 결과": one row per area that ran (check + count + size), then every item that was not disposed on a
/// dangerSoft row with its name, the reason, "다시 시도" and what happened to it. The footer says what can be undone.
/// While a retry plans ("준비 중"), the pressed row's button shows the spinner and every "다시 시도" waits.
struct CheckupResultsPanel: View {
    let report: CheckupStore.Report
    let explanation: String
    let reason: (CheckupStore.Report.FailedItem) -> String
    var retrying: LocationKey? = nil
    var canRetry = true
    let onRetry: (LocationKey) -> Void
    @Environment(\.glintPalette) private var p

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("영역별 결과", "Results by area")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Text(headerCounts)
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
            }
            .padding(.horizontal, GlintTheme.Space.panelPadding)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }.scrollEdgeEffectStyle(.soft, for: .bottom)
            }
            if !explanation.isEmpty {
                Text(explanation)
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
                    .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                    .lineLimit(4)
                    .padding(.horizontal, GlintTheme.Space.panelPadding)
                    .padding(.top, GlintTheme.Space.m)
                    .padding(.bottom, GlintTheme.Space.l)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    private var headerCounts: String {
        let done = report.areas.filter { $0.cleanedCount > 0 }.count
        return report.skippedCount > 0 ? L("\(done)개 완료 · \(CheckupCopy.count(report.skippedCount))개 건너뜀", "\(done) complete · \(CheckupCopy.count(report.skippedCount)) skipped") : L("\(done)개 완료", "\(done) complete")
    }

    private var rows: some View {
        VStack(spacing: 0) {
            ForEach(report.areas) { area in
                CheckupAreaResultRow(area: area, emptiedTrashCount: area.id == .trash ? report.emptiedTrashCount : 0)
                GlintHairline(leadingInset: 52)
            }
            if let performance = report.performance {
                ForEach(performance.failedSteps) { result in
                    GlintConfirmRow(symbol: "exclamationmark.circle", title: PerformanceCopy.taskTitle(result.step.task),
                                    detail: PerformanceCopy.failure(result), value: L("실패", "Failed"))
                }
                ForEach(performance.failedItems) { result in
                    GlintConfirmRow(symbol: "exclamationmark.circle", title: result.step.item.name,
                                    detail: PerformanceCopy.failure(result), value: L("실패", "Failed"))
                }
                ForEach(performance.processes.filter { !$0.outcome.isDone }) { result in
                    GlintConfirmRow(symbol: "exclamationmark.circle", title: result.process.name,
                                    detail: PerformanceCopy.processFailure(result), value: L("종료 안 함", "Didn’t quit"))
                }
            }
            ForEach(report.failures) { item in
                CheckupFailureRow(item: item, reason: reason(item), isRetrying: retrying == item.id) { onRetry(item.id) }
                    .disabled(!canRetry)
                    .padding(.vertical, 3)
            }
        }
        .padding(.vertical, GlintTheme.Space.xs)
    }
}

struct CheckupAreaResultRow: View {
    let area: CheckupStore.Report.AreaResult
    /// Items removed for good from a Trash (the 휴지통 area's row only): named, since they cannot come back.
    var emptiedTrashCount = 0
    @Environment(\.glintPalette) private var p

    var body: some View {
        let subtitle = self.subtitle
        HStack(spacing: GlintTheme.Space.m) {
            // The counts and the subtitle say the outcome in words: the mark is not read aloud.
            Image(systemName: area.cleanedCount > 0 ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(area.cleanedCount > 0 ? p.accentText : p.dangerText)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(area.id.title).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                if let subtitle {
                    Text(subtitle).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).monospacedDigit()
                }
            }
            Spacer(minLength: GlintTheme.Space.s)
            Text(L("\(CheckupCopy.count(area.cleanedCount))개", "\(CheckupCopy.count(area.cleanedCount))"))
                .font(GlintTheme.Typography.captionNumeral)
                .foregroundStyle(p.textSecondary)
                .frame(width: 70, alignment: .trailing)
            Text(area.id == .performance ? L("적용", "Apply") : CheckupCopy.bytes(area.freedBytes + area.trashedBytes))
                .font(GlintTheme.Typography.numeralInline)
                .foregroundStyle(p.textPrimary)
                .frame(width: 84, alignment: .trailing)
        }
        .padding(.horizontal, GlintTheme.Space.panelPadding)
        .frame(height: subtitle == nil ? 40 : 48)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String? {
        var parts: [String] = []
        if area.categoryCount > 1 { parts.append(L("카테고리 \(CheckupCopy.count(area.categoryCount))개", "\(CheckupCopy.count(area.categoryCount)) categories")) }
        if emptiedTrashCount > 0 { parts.append(L("휴지통 비움 \(CheckupCopy.count(emptiedTrashCount))개", "\(CheckupCopy.count(emptiedTrashCount)) items emptied")) }
        if area.trashedCount > 0 {
            parts.append(area.permanentCount == 0 ? L("휴지통으로 옮김", "Move to Trash") : L("\(CheckupCopy.count(area.trashedCount))개는 휴지통으로 옮김", "Moved \(CheckupCopy.count(area.trashedCount)) to Trash"))
        }
        if area.skippedCount > 0 { parts.append(L("\(CheckupCopy.count(area.skippedCount))개 건너뜀", "\(CheckupCopy.count(area.skippedCount)) skipped")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A named failure: icon shape + words (never colour alone), the reason, an opaque neutral "다시 시도" and the outcome.
/// `isRetrying`: its retry is planning, so the button says "준비 중" beside a small spinner (disabled by the panel).
struct CheckupFailureRow: View {
    let item: CheckupStore.Report.FailedItem
    let reason: String
    var isRetrying = false
    let retry: () -> Void
    @Environment(\.glintPalette) private var p

    var body: some View {
        HStack(spacing: GlintTheme.Space.m) {
            // "지우지 않음" / "일부만 지움" says it in words: the mark is not read aloud.
            Image(systemName: "exclamationmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(p.dangerText)
                .frame(width: 20)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(item.name)
                    .font(GlintTheme.Typography.body.weight(.semibold))
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(reason)
                    .font(GlintTheme.Typography.caption)
                    .foregroundStyle(p.textPrimary)
                    .monospacedDigit()
                    .lineLimit(1)
            }
            Spacer(minLength: GlintTheme.Space.s)
            if item.canRetry {
                Button(action: retry) {
                    if isRetrying {
                        HStack(spacing: GlintTheme.Space.xs) {
                            ProgressView().controlSize(.mini)
                            Text(L("준비 중", "Preparing"))
                        }
                    } else {
                        Label(L("다시 시도", "Retry"), systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(GlintInlineButtonStyle())
                .accessibilityLabel(isRetrying ? L("\(item.name) 다시 시도 준비 중", "Preparing to retry \(item.name)") : L("\(item.name) 다시 시도", "Retry \(item.name)"))
            }
            Text(item.outcome == .partial ? L("일부만 지움", "Partly removed") : L("지우지 않음", "Not removed"))
                .font(GlintTheme.Typography.callout.weight(.semibold))
                .foregroundStyle(p.dangerText)
                .fixedSize()
        }
        .padding(.horizontal, 12)
        .frame(height: 48)
        .glintDangerRow()
        .padding(.horizontal, 8)
        .accessibilityElement(children: .contain)
    }
}

/// "다음에 해 볼 만한 것": the areas this run left out (the review-only 잡동사니 first of all), each a row button to its
/// review (GlintRowButtonStyle: the frost thickens on hover, darkens on press, focus ring on the row).
struct CheckupSuggestionsPanel: View {
    let areas: [CheckupStore.Area]
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    /// Rows sit this far inside the panel edge; their own padding brings the content back to the panel padding.
    private static let rowInset: CGFloat = 12

    var body: some View {
        let store = model.checkup
        let rowPadding = GlintTheme.Space.panelPadding - Self.rowInset
        VStack(alignment: .leading, spacing: 2) {
            Text(L("다음에 해 볼 만한 것", "Next steps")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                .accessibilityAddTraits(.isHeader)
                .padding(.horizontal, rowPadding)
                .padding(.bottom, GlintTheme.Space.xs)
            ForEach(areas) { area in
                let amount = area == .performance ? L("살펴볼 항목 \(CheckupCopy.count(store.count(area)))개", "\(CheckupCopy.count(store.count(area))) to review") : CheckupCopy.bytes(store.bytes(area))
                Button { model.selectedModule = store.openReview(area) } label: {
                    HStack(spacing: GlintTheme.Space.m) {
                        GlintIconWell(symbol: area.symbol, size: GlintTheme.Size.iconWell)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(area.title).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                            Text(L("\(amount) · \(area.reviewOnly ? "직접 골라야 해요" : "이번에는 제외했어요")", "\(amount) · \(area.reviewOnly ? "Choose manually" : "Excluded this time")"))
                                .font(GlintTheme.Typography.caption)
                                .foregroundStyle(p.textSecondary)
                                .monospacedDigit()
                        }
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.right")
                            .font(GlintTheme.Typography.glyphInline)
                            .foregroundStyle(p.textSecondary)
                    }
                    .padding(.horizontal, rowPadding)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(GlintRowButtonStyle(focusID: "checkup.next.\(area.rawValue)"))
                .accessibilityLabel(L("\(area.title) 검토, \(amount)", "Review \(area.title), \(amount)"))
            }
        }
        .padding(.horizontal, Self.rowInset)
        .padding(.top, GlintTheme.Space.panelPadding - 4)
        .padding(.bottom, Self.rowInset)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}

/// "감사 기록": where every disposal was written, with a way to see it in Finder. The path takes at most two lines
/// (§13: 2줄 행 + 머리 생략); when the whole path needs more, whole folders after "~" give way to "…", never part of
/// a name, so the file name and the folders next to it always show ("~/…/com.jaewoolee.Glint/Logs/deletions-….jsonl").
/// The full path stays in the tooltip and for VoiceOver, and can be selected when it is the form on screen.
struct CheckupAuditPanel: View {
    let path: String
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let forms = CheckupCopy.pathForms(path)
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            Text(L("감사 기록", "Audit log")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                .accessibilityAddTraits(.isHeader)
            // Two lines of the path's font set the height the path may take; the first form whose wrapped lines fit
            // in it is drawn (the last one, the file name alone, loses its head if even that is too long).
            Text(verbatim: "~\n~")
                .font(GlintTheme.Typography.callout)
                .hidden()
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .topLeading) {
                    ViewThatFits(in: .vertical) {
                        ForEach(Array(forms.enumerated()), id: \.offset) { index, form in
                            pathText(form, selectable: index == 0, last: index == forms.count - 1)
                        }
                    }
                }
                .help(path)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L("감사 기록 위치", "Audit log location"))
                .accessibilityValue(path)
            Button { Task { await model.checkup.revealDeletionLog() } } label: {
                Label(L("Finder에서 보기", "Show in Finder"), systemImage: "folder")
            }
            .buttonStyle(GlintInlineButtonStyle())
            .accessibilityLabel(L("감사 기록을 Finder에서 보기", "Show audit log in Finder"))
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    /// A form wraps freely (its wrapped height is what ViewThatFits measures); only the last, the fallback, is held
    /// to two lines and loses its head.
    @ViewBuilder private func pathText(_ form: String, selectable: Bool, last: Bool) -> some View {
        let text = Text(verbatim: form)
            .font(GlintTheme.Typography.callout)
            .foregroundStyle(p.textPrimary)
            .lineLimit(last ? 2 : nil)
            .truncationMode(.head)
        if selectable { text.textSelection(.enabled) } else { text }
    }
}

/// The start-up disk as it is now, under the results (the in-content echo of the sidebar footer, DESIGN.md §7 완료):
/// free space first, then the used / purgeable / free bar with its legend. It starts on the disk as it was and, when
/// the re-read lands after the hero's sequence, shrinks the used part and rolls the numbers with the footer (the
/// StorageBar slides its widths and rolls its legend itself). Every size is written by ByteCountText, like the footer
/// beside it ("212 GB", "48.3 GB": one quantity, one spelling, §12.2). Not a GlintProjectionPanel: it shows the disk
/// now, with no "A → B" and no selection.
struct CheckupDiskPanel: View {
    let name: String
    let used: ByteCount
    let purgeable: ByteCount
    let free: ByteCount
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let total = max(Double(used + purgeable + free), 1)
        let freeParts = ByteCountText.split(free)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                GlintEyebrow(ko: L("디스크", "Disk"))
                GlintNumeral(value: freeParts.value, unit: freeParts.unit, size: .tile)
                Text(L("사용 가능", "Available")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer(minLength: 12)
                Text(L("\(name) · \(Int((Double(used) / total * 100).rounded(.down)))% 사용", "\(name) · \(Int((Double(used) / total * 100).rounded(.down)))% used"))
                    .font(GlintTheme.Typography.numeralInline)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .contentTransition(.numericText())
            }
            StorageBar(segments: [
                .init(kind: .used, value: Double(used), label: L("사용 중", "In use"), valueText: ByteCountText.text(used)),
                .init(kind: .purgeable, value: Double(purgeable), label: L("정리 가능", "Purgeable"), valueText: ByteCountText.text(purgeable)),
                .init(kind: .free, value: Double(free), label: L("남음", "Left"), valueText: ByteCountText.text(free)),
            ], height: 8, showsLegend: true)
            .padding(.top, 14)
        }
        .padding(.horizontal, GlintTheme.Space.panelPadding)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.emphasized), value: free)
        .accessibilityElement(children: .combine)
    }
}
