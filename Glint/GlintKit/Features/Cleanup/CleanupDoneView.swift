import GlintCore
import SwiftUI

/// 정리 done (DESIGN.md §10.11, render cleanup-done-*): freed bytes as the hero, played through SummaryHero's
/// completion sequence (Trash moves stated separately), one result row per category, every item that was not disposed
/// named with its reason and a "다시 시도", what can be undone; on the right what is worth doing next, the disk's free
/// space before → after as the sidebar footer counts it (re-read as the sequence's last step) and the audit log with a
/// Finder button. Everything plays once per run (`playToken`): a sidebar visit back to this screen shows the final
/// frame at rest.
struct CleanupDoneView: View {
    var onRetry: (DisposalItemResult) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// The screen's size: below `narrowWidth` the side column narrows so the result names keep one line (§11 900 pt);
    /// below `shortHeight` the gaps tighten so the result list keeps more of its rows above the pinned failures.
    @State private var size: CGSize = .zero

    /// Under this the side column takes `narrowSideColumn` instead of `Size.sideColumn` (a 900 pt window leaves the
    /// detail column about 670 pt).
    static let narrowWidth: CGFloat = 800
    static let narrowSideColumn: CGFloat = 240
    static let shortHeight: CGFloat = 700

    /// One run (a retry merged into the report finishes it again, and plays again).
    static func playToken(_ report: DisposalReport?) -> String {
        guard let report else { return "cleanup.done.none" }
        return "cleanup.done.\(report.runID.uuidString).\(report.finishedAt.timeIntervalSince1970)"
    }

    var body: some View {
        let store = model.cleanup
        let space = CleanupSpacePanel.Numbers(before: store.diskFreeBefore, after: store.diskFreeAfter,
                                              usage: model.startupDisk?.usage)
        let token = Self.playToken(store.report)
        let narrow = size.width > 0 && size.width < Self.narrowWidth
        let short = size.height > 0 && size.height < Self.shortHeight
        VStack(alignment: .leading, spacing: short ? GlintTheme.Space.l : GlintTheme.Space.xxl) {
            SummaryHero(amount: .bytes((store.report?.freedBytes ?? 0) + (store.report?.trashedBytes ?? 0)), verb: L("정리했어요", "Cleaned"), facts: facts(store),
                        playID: token + ".hero")
                .padding(.leading, GlintTheme.Space.s)
                // "여유 공간을 다시 재는 중" → "여유 공간 A → B" when the re-read lands (after the sequence).
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: store.diskFreeAfter)
            if let report = store.report {
                SpaceReport(before: store.diskFreeBefore, after: store.diskFreeAfter, planned: store.plannedTotal,
                            removed: report.freedBytes, trash: report.trashedBytes, protected: store.excludedCount,
                            skipped: report.results.filter { $0.outcome != .removed && $0.outcome != .trashed }.count)
            }
            HStack(alignment: .top, spacing: GlintTheme.Space.xl) {
                CleanupResultPanel(onRetry: onRetry, token: token, compact: narrow, short: short)
                    .glintReveal(index: 0, token: token)
                // The right column fills the height beside the results with facts; a short window drops the disk
                // panel first (the hero's fact line still says before → after).
                ViewThatFits(in: .vertical) {
                    rightColumn(space: space, token: token)
                    rightColumn(space: nil, token: token)
                }
                .frame(width: narrow ? Self.narrowSideColumn : GlintTheme.Size.sideColumn)
                .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            }
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, GlintTheme.Space.l)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .task(id: token) { await refreshDisk() }
    }

    /// The footer and the "after" number change on this screen once the hero's sequence has played (DESIGN.md §7
    /// 완료, §10.1): on the first visit after the run, wherever it finished, so a run that ended while another
    /// module was up refreshes the footer when the user comes back. A return visit whose re-read already landed does
    /// nothing; a retry (a new token, `diskFreeAfter` cleared) reads again. Leaving during the sequence cuts the wait
    /// short, and the re-read itself is not tied to this view; the store records it only for the same run.
    private func refreshDisk() async {
        let store = model.cleanup
        guard store.sampleFree == nil, store.diskFreeAfter == nil else { return }
        // No hold term: this view appears only once the cleaning screen's hold is over.
        if !a.reduceMotion, store.report != nil, !GlintRevealLedger.hasPlayed(Self.playToken(store.report) + ".hero") {
            try? await Task.sleep(for: .seconds(GlintTheme.Motion.completionSequence))
        }
        let model = model
        let finishedAt = store.report?.finishedAt
        await Task {
            await model.refreshDisk()
            let store = model.cleanup
            if store.phase == .done, store.report?.finishedAt == finishedAt {
                store.recordDiskFreeAfter(model.startupDisk?.usage?.free)
            }
        }.value
    }

    private func rightColumn(space: CleanupSpacePanel.Numbers?, token: String) -> some View {
        VStack(spacing: GlintTheme.Space.xl) {
            CleanupNextPanel().glintReveal(index: 1, token: token)
            if let space { CleanupSpacePanel(numbers: space).glintReveal(index: 2, token: token) }
            CleanupAuditPanel().glintReveal(index: 3, token: token)
        }
        .frame(maxWidth: .infinity, alignment: .top)
    }

    private func facts(_ store: CleanupStore) -> [String] {
        guard let report = store.report else { return [] }
        var first = [L("항목 \(CleanupFormat.count(store.disposedCount))개 정리", "\(CleanupFormat.count(store.disposedCount)) items cleaned")]
        // The failure rows' words (§12.2): skipped and partly removed items are told apart.
        if let left = store.notDisposedSummary { first.append(left) }
        let seconds = max(1, Int(report.finishedAt.timeIntervalSince(report.startedAt).rounded()))
        first.append(L("\(seconds)초", "\(seconds)s"))
        var lines = [first.joined(separator: " · ")]
        // The footer's quantity and spelling (§12.2): its free space when the run started → after the re-read.
        lines.append(SpaceReading.summary(before: store.diskFreeBefore, after: store.diskFreeAfter))
        if report.trashedBytes > 0 { lines.append(SpaceReading.trash(report.trashedBytes)) }
        return lines
    }
}

/// "카테고리별 결과": done rows, then the not-disposed rows (dangerSoft, named, reason, 다시 시도) pinned under the list
/// (the list's bottom edge fades while more rows wait below it), then the undo copy.
struct CleanupResultPanel: View {
    var onRetry: (DisposalItemResult) -> Void = { _ in }
    /// The done screen's reveal token (the rows rise with the panel, once per run).
    var token: String? = nil
    /// A narrow panel (900 pt window): the not-disposed rows keep their names and reasons readable (CleanupFailedRowView).
    var compact = false
    /// A short screen (the 600–700 pt windows): the pinned rows and the undo copy take less padding, for the list.
    var short = false
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        let rows = store.doneRows
        let failed = store.notDisposedResults
        // "N개 완료" counts the categories disposed in full; a category with a partly removed or skipped item is not
        // complete (its row wears the warning mark), and the tail names those items in the failure rows' words.
        let complete = rows.filter(\.isComplete).count
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("카테고리별 결과", "Results by category")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    .layoutPriority(1)
                Spacer(minLength: GlintTheme.Space.s)
                Text(store.notDisposedSummary.map { L("\(complete)개 완료 · \($0)", "\(complete) complete · \($0)") } ?? L("\(complete)개 완료", "\(complete) complete"))
                    .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary).monospacedDigit()
                    .lineLimit(1)
            }
            .padding(.horizontal, GlintTheme.Space.panelPadding)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { GlintHairline(leadingInset: 52) }
                        CleanupDoneRowView(row: row)
                            .glintReveal(index: index + 1, token: token)
                    }
                }
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            .glintScrollFade(height: GlintTheme.Space.xl)
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
            // Pinned under the list: what was not disposed is never scrolled out of sight.
            if !failed.isEmpty {
                GlintHairline()
                VStack(spacing: 6) {
                    ForEach(failed.prefix(3), id: \.id) { result in
                        CleanupFailedRowView(result: result, compact: compact) { onRetry(result) }
                    }
                    if failed.count > 3 {
                        Text(L("그 밖에 \(failed.count - 3)개가 더 있어요. 남은 항목 검토에서 볼 수 있어요.", "\(failed.count - 3) more items. See Review remaining items."))
                            .font(GlintTheme.Typography.caption)
                            .foregroundStyle(p.textSecondary)
                    }
                }
                .padding(.horizontal, GlintTheme.Space.s)
                .padding(.vertical, short ? GlintTheme.Space.xs + 2 : GlintTheme.Space.s)
            }
            GlintHairline()
            Text(undoText(store))
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(GlintTheme.Typography.hangulLineSpacing)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, GlintTheme.Space.panelPadding)
                .padding(.vertical, short ? GlintTheme.Space.s : GlintTheme.Space.m)
        }
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .glintPanel()
    }

    /// What can be undone, from what actually happened (DESIGN.md §12.1).
    private func undoText(_ store: CleanupStore) -> String {
        let rows = store.doneRows
        let trashed = rows.reduce(0) { $0 + $1.trashedCount }
        let trashGroup = Set(store.categories(inGroup: GlintJunkCatalog.Group.trash).map(\.id))
        let emptiedTrash = rows.contains { trashGroup.contains($0.id) && $0.count > $0.trashedCount }
        let removedOther = rows.contains { !trashGroup.contains($0.id) && $0.count > $0.trashedCount }
        var parts: [String] = []
        if trashed > 0 { parts.append(L("\(CleanupFormat.count(trashed))개는 휴지통으로 옮겨서 되돌릴 수 있어요.", "Restore \(CleanupFormat.count(trashed)) items from Trash before emptying it.")) }
        if removedOther { parts.append(L("캐시와 로그는 앱이 필요할 때 다시 만들어요.", "Apps regenerate caches and logs as needed.")) }
        if emptiedTrash { parts.append(L("비운 휴지통은 되돌릴 수 없어요.", "Emptying Trash cannot be undone.")) }
        if parts.isEmpty { parts.append(L("지운 항목이 없어요.", "Nothing removed.")) }
        return parts.joined(separator: " ")
    }
}

struct CleanupDoneRowView: View {
    let row: CleanupStore.DoneRow
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        HStack(spacing: GlintTheme.Space.m) {
            // A check only for a category disposed in full (§10.11); one that kept an item (partly removed, skipped
            // or failed) wears the warning mark, shape and words together (never colour alone).
            Image(systemName: row.isComplete ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(row.isComplete ? p.accentText : p.warningText)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 1) {
                Text(store.title(forCategory: row.id)).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let subtitle {
                    Text(subtitle).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                        .lineLimit(1)
                }
            }
            .layoutPriority(1)
            Spacer(minLength: GlintTheme.Space.s)
            // Items the run took from the category, a partly removed one included (its freed bytes are in the size).
            Text(L("\(CleanupFormat.count(row.count + row.partialCount))개", "\(CleanupFormat.count(row.count + row.partialCount))"))
                .font(GlintTheme.Typography.bodyNumeral)
                .foregroundStyle(p.textSecondary)
                .fixedSize()
            Text(CleanupFormat.bytes(row.bytes))
                .font(GlintTheme.Typography.numeralInline)
                .foregroundStyle(p.textPrimary)
                .frame(width: 80, alignment: .trailing)
        }
        .padding(.horizontal, GlintTheme.Space.panelPadding)
        .frame(minHeight: subtitle == nil ? 40 : 46)
        .accessibilityElement(children: .combine)
    }

    private var subtitle: String? {
        var parts: [String] = []
        if row.trashedCount > 0 {
            parts.append(row.trashedCount == row.count ? L("휴지통으로 옮김", "Move to Trash") : L("휴지통으로 \(CleanupFormat.count(row.trashedCount))개", "\(CleanupFormat.count(row.trashedCount)) to Trash"))
        }
        if row.partialCount > 0 { parts.append(L("\(CleanupFormat.count(row.partialCount))개 일부만 지움", "\(CleanupFormat.count(row.partialCount)) partly removed")) }
        if row.notDoneCount > 0 { parts.append(L("\(CleanupFormat.count(row.notDoneCount))개 건너뜀", "\(CleanupFormat.count(row.notDoneCount)) skipped")) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// A not-disposed item: dangerSoft row, filled exclamation (shape + words, never colour alone), its real name,
/// the reason, an opaque "다시 시도" (GlintInlineButtonStyle, never an inherited tint) and "지우지 않음".
/// `compact` (a narrow panel, a 900 pt window): two bands, the name beside the outcome word, then the category and
/// the reason beside a "다시 시도" that keeps its words; the name breaks only after a dot and the reason wraps, so
/// nothing is cut to a few letters and no button loses its label (§10.11, §13).
struct CleanupFailedRowView: View {
    let result: DisposalItemResult
    var compact = false
    var onRetry: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        let name = store.displayName(of: result)
        let category = store.category(of: result).map { store.title(forCategory: $0) }
        let reason = store.failureText(result)
        if compact {
            HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.m) {
                mark
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
                        // A bundle name breaks after a dot when it must ("com.google." / "SoftwareUpdate"), never
                        // inside a word.
                        Text(Self.breakingAtDots(name))
                            .font(GlintTheme.Typography.body.weight(.semibold))
                            .foregroundStyle(p.textPrimary)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(name)
                        outcome
                    }
                    HStack(alignment: .top, spacing: GlintTheme.Space.s) {
                        Text(category.map { "\($0) · \(reason)" } ?? reason)
                            .font(GlintTheme.Typography.caption)
                            .foregroundStyle(p.textPrimary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if store.canRetry(result) { retry(name) }
                    }
                }
            }
            .padding(.horizontal, GlintTheme.Space.m)
            .padding(.vertical, GlintTheme.Space.xs + 2)
            .glintDangerRow()
            .accessibilityElement(children: .contain)
        } else {
            HStack(spacing: GlintTheme.Space.m) {
                mark
                VStack(alignment: .leading, spacing: 1) {
                    Text(category.map { "\(name) (\($0))" } ?? name)
                        .font(GlintTheme.Typography.body.weight(.semibold))
                        .foregroundStyle(p.textPrimary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Text(reason)
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textPrimary)
                        .lineLimit(1)
                }
                Spacer(minLength: GlintTheme.Space.m)
                if store.canRetry(result) { retry(name) }
                outcome.frame(minWidth: 64, alignment: .trailing)
            }
            .padding(.horizontal, GlintTheme.Space.m)
            .frame(minHeight: 48)
            .glintDangerRow()
            .accessibilityElement(children: .contain)
        }
    }

    /// The name with a break opportunity after each dot (a zero-width space), for the narrow row's wrap.
    static func breakingAtDots(_ name: String) -> String {
        name.replacingOccurrences(of: ".", with: ".\u{200B}")
    }

    private var mark: some View {
        Image(systemName: "exclamationmark.circle.fill")
            .font(GlintTheme.Typography.glyphStatus)
            .foregroundStyle(p.dangerText)
            .frame(width: 20)
            .accessibilityHidden(true)
    }

    private var outcome: some View {
        Text(result.outcome == .partial ? L("일부만 지움", "Partly removed") : L("지우지 않음", "Not removed"))
            .font(GlintTheme.Typography.callout.weight(.semibold))
            .foregroundStyle(p.dangerText)
            .fixedSize()
    }

    private func retry(_ name: String) -> some View {
        Button(action: onRetry) {
            Label(L("다시 시도", "Retry"), systemImage: "arrow.clockwise")
        }
        .buttonStyle(GlintInlineButtonStyle())
        .fixedSize()
        .accessibilityLabel(L("\(name) 다시 시도", "Retry \(name)"))
    }
}

/// "다음에 해 볼 만한 것": what Glint never picks on its own and is still there, then 잡동사니 for big files.
struct CleanupNextPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        let suggestions = Array(store.suggestions.prefix(2))
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            Text(L("다음에 해 볼 만한 것", "Next steps")).font(GlintTheme.Typography.callout.weight(.semibold)).foregroundStyle(p.textPrimary)
            ForEach(suggestions) { s in
                let title = store.title(forCategory: s.id)
                suggestionRow(symbol: store.symbol(forCategory: s.id), title: title,
                              detail: L("\(CleanupFormat.bytes(s.bytes)) · 직접 골라야 해요", "\(CleanupFormat.bytes(s.bytes)) · Select manually"), label: L("\(title) 검토", "Review \(title)")) {
                    store.reviewRemaining(category: s.id)
                }
            }
            if suggestions.count < 2 {
                suggestionRow(symbol: Module.clutter.symbol, title: L("큰 파일 · 오래된 파일", "Large files · Old files"),
                              detail: L("잡동사니에서 찾아봐요", "Find in Clutter"), label: L("잡동사니 열기", "Open Clutter")) {
                    model.selectedModule = .clutter
                }
            }
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    private func detailText(_ text: String) -> some View {
        Text(text).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).monospacedDigit()
            .lineLimit(3)
    }

    /// A row button (hover thickens the frost, press darkens it, focus ring on the row); the chevron leans toward the
    /// action while hovered. The row's background reaches 8 pt past the content on both sides.
    private func suggestionRow(symbol: String, title: String, detail: String, label: String,
                               action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: GlintTheme.Space.m) {
                GlintIconWell(symbol: symbol, size: GlintTheme.Size.iconWellRow)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    // Never cut: the narrow side column (a 900 pt window) puts "직접 골라야 해요" on a line of its own
                    // under the size, rather than "직접 골라야…" or a break inside the phrase (§13).
                    ViewThatFits(in: .horizontal) {
                        detailText(detail).fixedSize(horizontal: true, vertical: false)
                        detailText(detail.replacingOccurrences(of: " · ", with: "\n"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(detail)
                }
                Spacer(minLength: 4)
                CleanupRowChevron()
            }
            .padding(.horizontal, GlintTheme.Space.s)
            .padding(.vertical, GlintTheme.Space.xs)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle())
        .padding(.horizontal, -GlintTheme.Space.s)
        .accessibilityLabel(label)
        .accessibilityValue(detail)
    }
}

/// "디스크 여유 공간": the start-up disk's free space as the sidebar footer counts it (`VolumeUsage.free`, the
/// footer's spelling: one quantity, one number, §12.2) and a bar of what is in use, what is purgeable (hatched, its own
/// segment as in the footer), what this run freed (accent) and what was free before, adding up to the disk. It starts
/// on the disk as the footer shows it and, when the done screen's re-read lands after the hero's sequence (§7 완료),
/// rolls the number with the footer and slides the freed segment in (StorageBar animates its widths; RM: at once). A
/// return visit shows it at rest.
struct CleanupSpacePanel: View {
    struct Numbers: Equatable {
        /// The footer's free space when the run started.
        var before: ByteCount
        /// The same after the done screen's re-read; nil until it lands.
        var after: ByteCount?
        /// The disk now, as the footer has it.
        var used: ByteCount
        var purgeable: ByteCount
        var free: ByteCount

        /// nil when the run recorded no "before" (점검 drove it) or the disk is not read yet.
        init?(before: ByteCount?, after: ByteCount?, usage: VolumeUsage?) {
            guard let before, let usage, usage.total > 0 else { return nil }
            self.before = before
            self.after = after
            used = usage.used
            purgeable = usage.purgeable
            free = usage.free
        }

        /// What the run added to the free space (0 until the re-read lands, or while the Trash still holds it).
        var gained: ByteCount { after.map { max(0, $0 - before) } ?? 0 }
    }

    let numbers: Numbers
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let gained = min(numbers.gained, numbers.free)
        let free = ByteCountText.split(numbers.free)
        VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
            Text(L("디스크 여유 공간", "Disk free space")).font(GlintTheme.Typography.callout.weight(.semibold)).foregroundStyle(p.textPrimary)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                GlintNumeral(value: free.value, unit: free.unit, size: .tile)
                Text(L("사용 가능", "Available")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
            }
            StorageBar(segments: [
                .init(kind: .used, value: Double(numbers.used), label: L("사용 중", "In use"), valueText: CleanupFormat.disk(numbers.used)),
                .init(kind: .purgeable, value: Double(numbers.purgeable), label: L("정리 가능", "Purgeable"),
                      valueText: CleanupFormat.disk(numbers.purgeable)),
                .init(kind: .selected, value: Double(gained), label: L("여유 공간 증가", "Free space increase"), valueText: CleanupFormat.disk(gained)),
                .init(kind: .free, value: Double(numbers.free - gained), label: L("나머지 여유", "Other free space"),
                      valueText: CleanupFormat.disk(numbers.free - gained)),
            ], height: 8, animation: .easeOut(duration: GlintTheme.Motion.emphasized))
            .padding(.top, GlintTheme.Space.xxs)
            Text(caption)
                .font(GlintTheme.Typography.caption)
                .foregroundStyle(p.textSecondary)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.9)
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
        .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.emphasized), value: numbers.free)
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        let before = L("정리 전 ", "Before ") + CleanupFormat.disk(numbers.before)
        guard let after = numbers.after else { return before + L(" · 측정 불가", " · Unavailable") }
        return before + " → " + CleanupFormat.disk(after)
    }
}

/// "감사 기록": the deletion log the run wrote, with a Finder button (Depth).
struct CleanupAuditPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
            Text(L("감사 기록", "Audit log")).font(GlintTheme.Typography.callout.weight(.semibold)).foregroundStyle(p.textPrimary)
            Text(L("지운 항목마다 한 줄씩 남겨요.", "Each removal has its own entry.")).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
            // Cut at a path component, never inside one ("…/Logs/deletions-2026-10.jsonl", §13).
            CleanupPathLine(path: CleanupFormat.path(store.deletionLogURL.path(percentEncoded: false)))
            Button {
                Task { await store.revealAuditLog() }
            } label: {
                Label(L("Finder에서 보기", "Show in Finder"), systemImage: "folder")
            }
            .buttonStyle(GlintInlineButtonStyle())
            .padding(.top, GlintTheme.Space.xxs)
        }
        .padding(GlintTheme.Space.panelPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }
}

// MARK: - Confirmation sheet

/// What the run will do, from the dry-run plan (DESIGN.md §10.12): how many items go to the Trash and how many are
/// removed for good, the bytes, per-category rows, and under a band anything the plan already refused or needs admin
/// rights for. Esc cancels; Return confirms, except when the plan empties a Trash (red, click only). The rows that
/// cannot be undone (an emptied Trash) come first, the list's height stops part-way into a row so it reads as
/// scrollable, and a caption says how many categories it holds when they do not all show (§12.1).
struct CleanupConfirmSheet: View {
    let plan: DisposalPlan
    let summary: CleanupStore.PlanSummary
    var cancel: () -> Void = {}
    var confirm: () -> Void = {}
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        let skipped = summary.refused.count + summary.needsAdmin.count
        let categories = orderedCategories
        let rowCount = categories.count + (skipped > 0 ? 1 + skipped : 0)
        // Nothing the dry run admitted: one 닫기 that answers Return and Esc (no 취소 beside a button that also
        // only cancels). The confirm guard stays as a safety net.
        GlintConfirmSheet(title: title, message: message, confirmTitle: confirmTitle, destructive: isDestructive,
                          dismissOnly: summary.itemCount == 0,
                          cancel: cancel, confirm: summary.itemCount == 0 ? cancel : confirm) {
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(categories.enumerated()), id: \.element.id) { index, c in
                        if index > 0 { GlintHairline(leadingInset: 44) }
                        HStack(spacing: GlintTheme.Space.m) {
                            Image(systemName: store.symbol(forCategory: c.id))
                                .font(GlintTheme.Typography.glyphRow)
                                .foregroundStyle(p.textSecondary)
                                .frame(width: 18)
                                .accessibilityHidden(true)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(store.title(forCategory: c.id)).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                                Text(method(c)).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).monospacedDigit()
                            }
                            Spacer()
                            Text(CleanupFormat.bytes(c.bytes))
                                .font(GlintTheme.Typography.bodyNumeral)
                                .foregroundStyle(p.textPrimary)
                        }
                        .padding(.horizontal, ReviewItemRow.inset)
                        .frame(height: GlintTheme.Space.itemRowHeight)
                    }
                    if skipped > 0 {
                        GlintSectionBand(title: L("건드리지 않는 항목 \(CleanupFormat.count(skipped))개", "\(CleanupFormat.count(skipped)) items left untouched"))
                    }
                    ForEach(summary.refused, id: \.candidateID) { r in
                        skippedRow(name: r.path.split(separator: "/").last.map(String.init) ?? r.path,
                                   reason: r.refusal == .cloudSynced ? L("iCloud 항목이라 건드리지 않아요", "iCloud item left untouched") : L("안전 검사에서 빠져요", "Excluded for safety"))
                    }
                    ForEach(summary.needsAdmin, id: \.id) { c in
                        skippedRow(name: c.name, reason: L("관리자 권한이 필요해서 이번에는 건너뛰어요", "Skipped. Admin access needed."))
                    }
                }
            }
            // 6½ rows: a list that goes on shows half of its next row (a whole number of rows hid that it scrolls).
            .frame(maxHeight: Self.listHeight)
            .fixedSize(horizontal: false, vertical: true)
            if rowCount > Self.visibleRows {
                GlintHairline()
                Text(L("카테고리 \(CleanupFormat.count(categories.count))개\(skipped > 0 ? " · 건드리지 않는 항목 \(CleanupFormat.count(skipped))개" : "") · 스크롤해서 모두 보기", "\(CleanupFormat.count(categories.count)) categories\(skipped > 0 ? " · Excluded \(CleanupFormat.count(skipped))" : "") · Scroll to view all"))
                    .font(GlintTheme.Typography.caption)
                    .foregroundStyle(p.textSecondary)
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, ReviewItemRow.inset)
                    .padding(.vertical, GlintTheme.Space.s)
            }
        }
    }

    /// Whole rows the list shows before it scrolls, and its height: that many rows and half of the next.
    static let visibleRows = 6
    static var listHeight: CGFloat { GlintTheme.Space.itemRowHeight * (CGFloat(visibleRows) + 0.5) }

    private var trashGroup: Set<String> {
        Set(model.cleanup.categories(inGroup: GlintJunkCatalog.Group.trash).map(\.id))
    }

    /// A category whose items are emptied from a Trash for good (not moved: a Trash cannot go to the Trash).
    private func empties(_ c: CleanupStore.PlanSummary.Category) -> Bool {
        Self.empties(c, trashGroup: trashGroup)
    }

    static func empties(_ c: CleanupStore.PlanSummary.Category, trashGroup: Set<String>) -> Bool {
        trashGroup.contains(c.id) && c.trashCount < c.count
    }

    /// The irreversible rows first (in their catalog order), then the rest as the plan lists them.
    private var orderedCategories: [CleanupStore.PlanSummary.Category] {
        summary.categories.filter(empties) + summary.categories.filter { !empties($0) }
    }

    private var title: String {
        summary.itemCount == 0 ? L("정리할 수 있는 항목이 없어요", "Nothing eligible to clean") : L("항목 \(CleanupFormat.count(summary.itemCount))개를 정리할까요?", "Clean \(CleanupFormat.count(summary.itemCount)) items?")
    }

    private var message: String { Self.message(summary, trashGroup: trashGroup) }

    /// Red, click-only confirm (CleanupConfirmCopy.swift): an emptied Trash or a deleted snapshot cannot be undone.
    private var isDestructive: Bool { Self.isDestructive(summary, trashGroup: trashGroup) }

    private var confirmTitle: String { Self.confirmTitle(summary, trashGroup: trashGroup) }

    private func method(_ c: CleanupStore.PlanSummary.Category) -> String {
        let count = L("\(CleanupFormat.count(c.count))개", "\(CleanupFormat.count(c.count))")
        if c.trashCount == 0 { return L("\(count) · 바로 지움", "\(count) · Permanent deletion") }
        if c.trashCount == c.count { return L("\(count) · 휴지통으로", "\(count) · To Trash") }
        return L("\(count) · 휴지통으로 \(CleanupFormat.count(c.trashCount))개", "\(count) · \(CleanupFormat.count(c.trashCount)) to Trash")
    }

    private func skippedRow(name: String, reason: String) -> some View {
        HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "lock.fill").font(GlintTheme.Typography.glyphLock).foregroundStyle(p.textSecondary).frame(width: 18)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(GlintTheme.Typography.body).foregroundStyle(p.textSecondary).lineLimit(1).truncationMode(.middle)
                Text(reason).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
            }
            Spacer()
        }
        .padding(.horizontal, ReviewItemRow.inset)
        .frame(height: GlintTheme.Space.itemRowHeight)
    }
}
