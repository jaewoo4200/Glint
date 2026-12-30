import GlintCore
import SwiftUI

// MARK: - Review sheet

/// "휴지통으로 옮길까요?": exactly the plan that will run (candidates → dry-run plan), what moves and what cannot,
/// each refusal named in Korean. Return confirms, Esc cancels (DESIGN.md §10.12). A plan that removes something for
/// good (an item already in the Trash) is destructive: the confirm turns red and is not the Return default, so only a
/// deliberate click removes it. No glass and no halos in a sheet.
struct SpaceMapReviewSheet: View {
    let review: SpaceMapReview
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.spaceMap
        let count = review.admitted.count
        GlintConfirmSheet(title: count > 0 ? (review.hasPermanent ? L("옮기거나 지울까요?", "Move or delete?") : L("휴지통으로 옮길까요?", "Move to Trash?")) : L("옮길 수 있는 항목이 없어요", "No eligible items"),
                          message: message,
                          confirmTitle: count > 0 ? (review.hasPermanent ? L("옮기고 지우기", "Move and Delete") : L("휴지통으로 옮기기", "Move to Trash")) : L("확인", "OK"),
                          destructive: count > 0 && review.hasPermanent,
                          cancel: { store.cancelReview() },
                          confirm: { count > 0 ? store.acceptReview() : store.cancelReview() }) {
            // The rows add up to the total the message (and the bar behind the sheet) states (§12.2).
            let sizes = SpaceMapText.sizes(review.admitted.map(\.bytes), addingUpTo: review.bytes)
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(Array(review.admitted.enumerated()), id: \.element.id) { index, item in
                        if index > 0 { divider }
                        admittedRow(item, size: sizes[index])
                    }
                    if !review.refused.isEmpty {
                        GlintSectionBand(title: L("옮기지 않는 항목 \(SpaceMapText.count(review.refused.count))개", "\(SpaceMapText.count(review.refused.count)) items excluded"))
                        ForEach(Array(review.refused.enumerated()), id: \.element.id) { index, item in
                            if index > 0 { divider }
                            refusedRow(item)
                        }
                    }
                }
            }
            .frame(maxHeight: 300)
            .fixedSize(horizontal: false, vertical: true)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private var message: String {
        let count = review.admitted.count
        let size = SpaceMapText.size(review.bytes)
        var lines: [String] = []
        if count > 0 {
            if review.hasPermanent {
                lines.append(L("항목 \(SpaceMapText.count(count))개, \(size)를 옮겨요. 이미 휴지통에 있던 항목은 바로 지워져 되돌릴 수 없어요.", "Process \(SpaceMapText.count(count)) items (\(size)). Items already in Trash will be permanently deleted. This cannot be undone."))
            } else {
                lines.append(L("항목 \(SpaceMapText.count(count))개, \(size)를 휴지통으로 옮겨요. 휴지통에서 되돌릴 수 있고, 휴지통을 비우면 공간이 돌아와요.", "Move \(SpaceMapText.count(count)) items (\(size)) to Trash. Restore before emptying Trash. Empty to reclaim space."))
            }
        }
        if !review.refused.isEmpty {
            lines.append(L("\(SpaceMapText.count(review.refused.count))개는 아래 이유로 옮기지 않아요.", "\(SpaceMapText.count(review.refused.count)) will stay in place for the reasons below."))
        }
        return lines.joined(separator: " ")
    }

    /// Under the text column, as the review table's rows separate (inset, icon column, spacing).
    private var divider: some View {
        GlintHairline(leadingInset: ReviewItemRow.inset + ReviewItemRow.iconColumn + ReviewItemRow.columnSpacing)
    }

    private func admittedRow(_ item: SpaceMapReview.Admitted, size: String) -> some View {
        HStack(spacing: ReviewItemRow.columnSpacing) {
            Image(systemName: item.permanent ? "xmark.bin" : "trash")
                .font(GlintTheme.Typography.glyphRow).foregroundStyle(p.textSecondary).frame(width: ReviewItemRow.iconColumn)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary).lineLimit(1).truncationMode(.middle)
                Text(item.path).font(GlintTheme.Typography.path).foregroundStyle(p.textTertiary).lineLimit(1).truncationMode(.head)
            }
            Spacer(minLength: 8)
            if item.permanent { GlintBadge(text: L("바로 지움", "Delete permanently")) }
            Text(size).font(GlintTheme.Typography.bodyNumeral).foregroundStyle(p.textPrimary)
                .fixedSize()
                .frame(minWidth: ReviewItemRow.sizeColumn, alignment: .trailing)
        }
        .padding(.horizontal, ReviewItemRow.inset)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .accessibilityElement(children: .combine)
    }

    private func refusedRow(_ item: SpaceMapReview.Refused) -> some View {
        HStack(spacing: ReviewItemRow.columnSpacing) {
            Image(systemName: "lock.fill").font(GlintTheme.Typography.glyphRow).foregroundStyle(p.textSecondary)
                .frame(width: ReviewItemRow.iconColumn)
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary).lineLimit(1).truncationMode(.middle)
                Text(item.reason).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(L("옮기지 않음", "Not moved")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
        }
        .padding(.horizontal, ReviewItemRow.inset)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Removing

/// 옮기는 중: one ring by items done (a real fraction; the ring interpolates its arc), the moved size and the count
/// rolling as they change, the item in hand (path head-truncated). VoiceOver names the ring as the move it is.
struct SpaceMapRemovingView: View {
    @AppStorage("privacy.hidePaths") private var maskPaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    private var hidePaths: Bool { maskPaths || sharing }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.spaceMap
        let progress = store.removingProgress
        let total = max(progress?.total ?? 0, 1)
        let done = progress?.completed ?? 0
        let moved = ByteCountText.split(progress?.trashedBytes ?? 0)
        let roll: Animation? = a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.progress)
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            ScanProgressRing(segments: [Double(done) / Double(total)], diameter: GlintTheme.Size.progressRing,
                             lineWidth: GlintTheme.Size.progressRingLine, sweeping: true,
                             accessibilityTitle: L("휴지통으로 옮기기 진행률", "Move to Trash progress")) {
                VStack(spacing: 4) {
                    GlintNumeral(value: moved.value, unit: moved.unit, size: .ring)
                    Text(L("휴지통으로 옮김", "Move to Trash")).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                }
                .animation(roll, value: progress?.trashedBytes)
            }
            VStack(alignment: .leading, spacing: 0) {
                // accentText is allowed here: moving is a working screen on the calm wash, not the vivid sky (§3.2).
                GlintEyebrow(ko: L("옮기는 중", "Moving"), en: "moving", color: p.accentText)
                Text(L("휴지통으로 옮기는 중", "Moving to Trash"))
                    .font(GlintTheme.Typography.titleLarge)
                    .foregroundStyle(p.textPrimary)
                    .padding(.top, GlintTheme.Space.s)
                Text(hidePaths ? L("경로 가림", "Hidden path") : progress?.currentPath ?? " ")
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textSecondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .padding(.top, GlintTheme.Space.s)
                Text(L("\(SpaceMapText.count(total))개 중 \(SpaceMapText.count(done))개 끝남 · 옮기기 직전에 한 번 더 확인해요", "\(SpaceMapText.count(done)) of \(SpaceMapText.count(total)) complete · Rechecking before each move"))
                    .font(GlintTheme.Typography.body)
                    .monospacedDigit()
                    .foregroundStyle(p.textSecondary)
                    .contentTransition(.numericText())
                    .animation(roll, value: done)
                    .padding(.top, GlintTheme.Space.s)
            }
            .frame(maxWidth: SpaceMapMetrics.runColumnMaxWidth, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }
}

// MARK: - Done

/// 완료: moved bytes as the hero (SummaryHero plays the completion sequence once per run; a return visit shows the
/// final frame), what moved and what stayed (with reasons) beside what to do next, and that the space returns only when
/// the Trash is emptied (DESIGN.md §10.11; same structure as 잡동사니's done screen). The two panels rise in once the
/// hero's ring has closed and its check is drawn (§7 완료, one thing at a time), once per run. The sidebar disk
/// re-read waits for the whole hero sequence (SpaceMapScreen).
struct SpaceMapDoneView: View {
    @Environment(AppModel.self) private var model

    /// The hero's play id (GlintRevealLedger): one completion sequence per run.
    static func heroPlayID(_ report: DisposalReport) -> String { "spacemap.done.hero.\(report.runID.uuidString)" }

    /// The panels' entrance token: one entrance per run.
    static func panelsToken(_ report: DisposalReport) -> String { "spacemap.done.panels.\(report.runID.uuidString)" }

    /// The panels wait for the hero's ring to close and its check to draw, as 앱 지우기's done panels do. Stands in for
    /// the requested design-system `Motion.doneRevealDelay`.
    static let panelRevealDelay: Double = GlintTheme.Motion.ringClose + GlintTheme.Motion.checkDraw

    var body: some View {
        let store = model.spaceMap
        let report = store.report
        let moved = store.movedResults
        let notMoved = store.failedResults.count + store.skippedAtReview.count
        let token = report.map(Self.panelsToken)
        ScrollView {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xxxl) {
                SummaryHero(amount: .bytes(report?.trashedBytes ?? 0), verb: L("휴지통으로 옮겼어요", "Moved to Trash"),
                            facts: facts(moved: moved.count, notMoved: notMoved, report: report),
                            eyebrowKo: L("옮기기 완료", "Move complete"), eyebrowEn: "done", playID: report.map(Self.heroPlayID))
                HStack(alignment: .top, spacing: GlintTheme.Space.gridGap) {
                    SpaceMapResultPanel()
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .glintReveal(index: 0, token: token, delay: Self.panelRevealDelay)
                    SpaceMapNextPanel()
                        .frame(width: GlintTheme.Size.sideColumn)
                        .glintReveal(index: 1, token: token, delay: Self.panelRevealDelay)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, GlintTheme.Space.contentInset)
            .padding(.top, SpaceMapMetrics.doneTop)
            .padding(.bottom, GlintTheme.Space.actionBarReserve)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
    }

    private func facts(moved: Int, notMoved: Int, report: DisposalReport?) -> [String] {
        var first = L("항목 \(SpaceMapText.count(moved))개 옮김", "Moved \(SpaceMapText.count(moved)) items")
        if notMoved > 0 { first += L(" · \(SpaceMapText.count(notMoved))개 옮기지 않음", " · \(SpaceMapText.count(notMoved)) not moved") }
        if let report {
            let seconds = max(Int(report.finishedAt.timeIntervalSince(report.startedAt).rounded()), 1)
            first += L(" · \(seconds)초", " · \(seconds)s")
        }
        var lines = [first]
        // Moving to the Trash frees nothing yet: the before → after line only when the free space really moved.
        if let before = report?.availableImportantBefore, let after = report?.availableImportantAfter,
           SpaceMapText.size(before) != SpaceMapText.size(after) {
            lines.append(L("여유 공간 \(SpaceMapText.size(before)) → \(SpaceMapText.size(after))", "Free space \(SpaceMapText.size(before)) → \(SpaceMapText.size(after))"))
        }
        if let trashed = report?.trashedBytes, trashed > 0 {
            lines.append(SpaceReading.trash(trashed))
        } else {
            lines.append(L("휴지통을 비우면 공간이 돌아와요", "Empty Trash to reclaim space"))
        }
        return lines
    }
}

/// "옮긴 결과": moved rows (check + where it went + size), then every row that stayed, by name with the reason, and
/// what can be undone.
private struct SpaceMapResultPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.spaceMap
        let moved = store.movedResults
        let failed = store.failedResults
        let skipped = store.skippedAtReview
        let notMoved = failed.count + skipped.count
        VStack(spacing: 0) {
            HStack {
                Text(L("옮긴 결과", "Move results")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer()
                Text(notMoved > 0 ? L("\(SpaceMapText.count(moved.count))개 옮김 · \(SpaceMapText.count(notMoved))개 옮기지 않음", "\(SpaceMapText.count(moved.count)) moved · \(SpaceMapText.count(notMoved)) not moved")
                                  : L("\(SpaceMapText.count(moved.count))개 옮김", "\(SpaceMapText.count(moved.count)) moved"))
                    .font(GlintTheme.Typography.callout).monospacedDigit().foregroundStyle(p.textSecondary)
            }
            .padding(.horizontal, GlintTheme.Space.panelPadding)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            // The panel arrives as one (SpaceMapDoneView), so its rows sit still inside it.
            // The moved rows add up to the hero's amount (§12.2): one more decimal when rounding alone would not.
            let sizes = SpaceMapText.sizes(moved.map { bytes(of: $0, store: store) },
                                           addingUpTo: store.report?.trashedBytes ?? 0)
            VStack(spacing: 0) {
                ForEach(Array(moved.enumerated()), id: \.element.id) { index, r in movedRow(r, size: sizes[index]) }
                ForEach(failed, id: \.id) { r in
                    failedRow(name: store.runName(path: r.path), reason: SpaceMapText.failure(r))
                }
                ForEach(skipped) { r in failedRow(name: r.name, reason: r.reason) }
            }
            .padding(.vertical, 6)
            Text(L("휴지통으로 옮긴 항목은 Finder 휴지통에서 ‘되돌려 놓기’로 되돌릴 수 있어요. 휴지통을 비우면 되돌릴 수 없어요.", "Use Put Back in Finder’s Trash. Emptying Trash cannot be undone."))
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, GlintTheme.Space.panelPadding)
                .padding(.top, GlintTheme.Space.xs)
                .padding(.bottom, GlintTheme.Space.l)
        }
        .glintPanel()
    }

    private func movedRow(_ r: DisposalItemResult, size: String) -> some View {
        let store = model.spaceMap
        return HStack(spacing: 12) {
            Image(systemName: "checkmark.circle.fill").font(GlintTheme.Typography.glyphStage).foregroundStyle(p.accentText)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(store.runName(path: r.path)).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Text(r.method == .removePermanently ? L("바로 지움 · 되돌릴 수 없어요", "Permanent deletion · Cannot be undone") : L("휴지통으로 옮김", "Move to Trash"))
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
            }
            Spacer(minLength: 8)
            Text(size).font(GlintTheme.Typography.numeralInline).foregroundStyle(p.textPrimary)
        }
        .padding(.horizontal, GlintTheme.Space.panelPadding)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .accessibilityElement(children: .combine)
    }

    private func failedRow(name: String, reason: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.circle.fill").font(GlintTheme.Typography.glyphStage).foregroundStyle(p.dangerText)
                .frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(name).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                    .lineLimit(1).truncationMode(.middle)
                Text(reason).font(GlintTheme.Typography.caption).foregroundStyle(p.textPrimary).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(L("옮기지 않음", "Not moved")).font(GlintTheme.Typography.callout.weight(.semibold)).foregroundStyle(p.dangerText)
        }
        .padding(.horizontal, 12)
        .frame(height: GlintTheme.Space.itemRowHeight)
        .glintDangerRow()
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(L("\(name), 옮기지 않음, \(reason)", "\(name), not moved, \(reason)"))
    }

    /// A trashed item's size: the run reports freed bytes only for unlinked items, so use the plan's size.
    private func bytes(of r: DisposalItemResult, store: SpaceMapStore) -> ByteCount {
        r.freedBytes > 0 ? r.freedBytes : (store.movedBytes[r.id] ?? 0)
    }
}

/// "다음에 해 볼 만한 것": empty the Trash in 정리 (that is when the space comes back), go back to the map for more,
/// draw another place, see the record. Row buttons (hover frost, press, row focus ring). The 정리 row promises no
/// amount: 정리 leaves what Glint trashed in the last 30 days unselected, so the user would not find these items picked.
private struct SpaceMapNextPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.spaceMap
        let folder = store.currentFolder.map(store.displayName) ?? store.mapTitle
        VStack(alignment: .leading, spacing: 2) {
            Text(L("다음에 해 볼 만한 것", "Next steps")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                .padding(.horizontal, GlintTheme.Space.s)
                .padding(.top, GlintTheme.Space.xs)
                .padding(.bottom, GlintTheme.Space.s)
                .accessibilityAddTraits(.isHeader)
            next(symbol: "trash", title: L("휴지통 비우기", "Empty Trash"), detail: L("정리에서 비우면 공간이 생겨요", "Empty Trash in Cleanup to free space")) {
                model.selectedModule = .cleanup
            }
            next(symbol: "circle.hexagongrid", title: L("지도에서 더 고르기", "Select More on Map"),
                 detail: L("\(folder) · 항목 \(SpaceMapText.count(store.currentRows.count))개", "\(folder) · \(SpaceMapText.count(store.currentRows.count)) items")) {
                store.backToMap()
            }
            next(symbol: "internaldrive", title: L("다른 위치 그리기", "Map Another Location"), detail: L("다른 볼륨이나 폴더를 그려요", "Map another volume or folder")) {
                store.startOver()
            }
            next(symbol: "clock.arrow.circlepath", title: L("옮긴 기록", "Move history"), detail: L("언제 무엇을 옮겼는지 보기", "View items and move times")) {
                model.showHistory = true
            }
        }
        .padding(GlintTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
    }

    private func next(symbol: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: GlintTheme.Space.m) {
                GlintIconWell(symbol: symbol)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                    Text(detail).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary).monospacedDigit()
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(GlintTheme.Typography.glyphInline).foregroundStyle(p.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, GlintTheme.Space.s)
            .frame(minHeight: SpaceMapMetrics.nextRowMinHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle())
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}
