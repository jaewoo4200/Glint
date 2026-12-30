import GlintCore
import SwiftUI

// MARK: - Removing

/// The stages of the running plan, in the engine's order (revalidate → bootout → quit → privileged → trash →
/// forget receipts → rescan), only those the plan needs. An installer run has the Trash stage only.
enum AppsRunStages {
    static func stages(_ store: ApplicationsStore) -> [UninstallStage] {
        guard let plan = store.activePlan else { return [.trashing] }
        var out: [UninstallStage] = [.revalidating]
        if !plan.bootouts.isEmpty { out.append(.bootingOut) }
        if !plan.toQuit.isEmpty { out.append(.quitting) }
        if !plan.privileged.isEmpty { out.append(.privileged) }
        out.append(.trashing)
        if !plan.receiptsToForget.isEmpty { out.append(.forgettingReceipts) }
        out.append(.rescanning)
        return out
    }

    static func currentIndex(_ store: ApplicationsStore, in stages: [UninstallStage]) -> Int {
        store.stage.flatMap { stages.firstIndex(of: $0) } ?? 0
    }

    /// The Trash stage's share of its items, when the engine has reported progress (no other stage reports any).
    static func fraction(_ progress: DisposalProgress?) -> Double? {
        guard let progress, progress.total > 0 else { return nil }
        return Double(progress.completed) / Double(progress.total)
    }

    /// One arc per stage: the stages before the current one are done, the Trash stage fills with its progress, and
    /// nothing else fills (no stage but the Trash measures its work; the comet runs over the current arc instead).
    static func segments(_ stages: [UninstallStage], current: Int, progress: DisposalProgress?) -> [Double] {
        stages.indices.map { i in
            if i < current { return 1 }
            guard i == current, stages[i] == .trashing else { return 0 }
            return fraction(progress) ?? 0
        }
    }

    /// Arcs with no known total (every stage but the Trash with progress): no fill while they run, the comet loops the
    /// whole arc (a still quarter arc under Reduce Motion).
    static func indeterminateStages(_ stages: [UninstallStage], progress: DisposalProgress?) -> Set<Int> {
        Set(stages.indices.filter { stages[$0] != .trashing || fraction(progress) == nil })
    }

    /// What a stage row says beside its title: what the stage works on, from the plan (the Trash stage: n/total once
    /// the engine reports progress).
    static func value(_ stage: UninstallStage, _ store: ApplicationsStore) -> String {
        let plan = store.activePlan
        switch stage {
        case .revalidating:
            return L("항목 \(AppsCopy.count((plan?.userDisposal.items.count ?? 0) + (plan?.privileged.count ?? 0)))개", "\(AppsCopy.count((plan?.userDisposal.items.count ?? 0) + (plan?.privileged.count ?? 0))) items")
        case .bootingOut: return L("작업 \(AppsCopy.count(plan?.bootouts.count ?? 0))개", "\(AppsCopy.count(plan?.bootouts.count ?? 0)) tasks")
        case .quitting: return L("앱 \(AppsCopy.count(plan?.toQuit.count ?? 0))개", "\(AppsCopy.count(plan?.toQuit.count ?? 0)) apps")
        case .privileged: return L("항목 \(AppsCopy.count(plan?.privileged.count ?? 0))개", "\(AppsCopy.count(plan?.privileged.count ?? 0)) items")
        case .trashing:
            if let progress = store.removingProgress, progress.total > 0 {
                return "\(AppsCopy.count(progress.completed))/\(AppsCopy.count(progress.total))"
            }
            return L("항목 \(AppsCopy.count(plan?.userDisposal.items.count ?? store.activeInstallerPlan?.items.count ?? 0))개", "\(AppsCopy.count(plan?.userDisposal.items.count ?? store.activeInstallerPlan?.items.count ?? 0)) items")
        case .forgettingReceipts: return L("기록 \(AppsCopy.count(plan?.receiptsToForget.count ?? 0))개", "\(AppsCopy.count(plan?.receiptsToForget.count ?? 0)) entries")
        case .rescanning:
            let n = AppsCopy.count(plan?.selections.count ?? 0)
            return plan?.mode == .leftovers ? L("\(n)그룹", "\(n) groups") : L("앱 \(n)개", "\(n) apps")
        }
    }

    static func state(_ i: Int, current: Int, value: String) -> GlintStageState {
        i < current ? .done(value) : i == current ? .active(value) : .waiting
    }
}

/// Removing: one arc per stage of the plan (232 pt, the scan ring), the step as the centre number, the stage sentence,
/// the current path, the stage list and the apps skipped so far (a force-quit retry is offered once the run ends).
struct AppsRemovingView: View {
    @AppStorage("privacy.hidePaths") private var maskPaths = false
    @AppStorage("privacy.sharing") private var sharing = false
    private var hidePaths: Bool { maskPaths || sharing }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.applications
        let stages = AppsRunStages.stages(store)
        let current = AppsRunStages.currentIndex(store, in: stages)
        HStack(alignment: .center, spacing: GlintTheme.Size.heroGap) {
            // Only the Trash stage reports progress; every other running stage shows the comet over its whole arc,
            // never a fill that claims progress nobody measured. A run is not a scan: the ring says what it is.
            ScanProgressRing(segments: AppsRunStages.segments(stages, current: current, progress: store.removingProgress),
                             diameter: GlintTheme.Size.progressRing, lineWidth: GlintTheme.Size.progressRingLine,
                             sweeping: true,
                             indeterminateStages: AppsRunStages.indeterminateStages(stages, progress: store.removingProgress),
                             activeStage: current, accessibilityTitle: L("정리 진행률", "Cleanup progress"),
                             accessibilityValueText: L("\(stages.count)단계 중 \(current + 1)단계 · \(AppsCopy.stageTitle(stages[current]))", "Step \(current + 1) of \(stages.count) · \(AppsCopy.stageTitle(stages[current]))")) {
                GlintNumeral(value: "\(current + 1)/\(stages.count)", unit: L("단계", "Stage"), size: .ring)
                    .animation(AppsMotion.count(reduceMotion: a.reduceMotion), value: current)
            }
            // Seven stages and a few skipped apps outgrow the 600 pt minimum window: the column then scrolls (soft edge
            // at the bottom) instead of running under the bar. Inset inside the scroll view so the stage panel's shadow
            // is not clipped at its sides.
            ViewThatFits(in: .vertical) {
                column(store, stages: stages, current: current)
                ScrollView {
                    column(store, stages: stages, current: current)
                        .padding(.horizontal, GlintTheme.Space.l)
                        .padding(.vertical, GlintTheme.Space.s)
                }
                .padding(.horizontal, -GlintTheme.Space.l)
                .scrollBounceBehavior(.basedOnSize)
                .scrollEdgeEffectStyle(.soft, for: .bottom)
            }
            .frame(maxWidth: 460, alignment: .leading)
            .animation(AppsMotion.stage(reduceMotion: a.reduceMotion), value: store.skipped.count)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }

    /// The text column: eyebrow, stage sentence, current path, the note, the stage list and the apps skipped so far.
    @ViewBuilder private func column(_ store: ApplicationsStore, stages: [UninstallStage], current: Int) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // Secondary ink, as on the scanning screen, so the two run screens read alike (removing sits on the
            // calm sky, where secondary is comfortably above 4.5:1). The module and the run ("앱 삭제"), never the
            // stage's verb: the title under it says that ("휴지통으로 옮기는 중").
            GlintEyebrow(ko: AppsCopy.runEyebrow(store.doneMode), en: "removing")
            Text(AppsCopy.stageSentence(store.stage))
                .font(GlintTheme.Typography.titleLarge)
                .foregroundStyle(p.textPrimary)
                .padding(.top, GlintTheme.Space.s)
                .contentTransition(.opacity)
                .animation(AppsMotion.stage(reduceMotion: a.reduceMotion), value: store.stage)
            Text(hidePaths ? L("경로 가림", "Hidden path") : store.removingProgress?.currentPath.map(AppsCopy.tilde) ?? " ")
                .font(GlintTheme.Typography.path)
                .foregroundStyle(p.textSecondary)
                .lineLimit(1)
                .truncationMode(.head)
                .padding(.top, GlintTheme.Space.xs)
            Text(store.stage == .privileged ? AppsCopy.privilegedStageNote(store.activePlan?.privilegedRoute)
                                            : AppsDoneCopy.removingNote(permanent: permanentCount(store)))
                .font(GlintTheme.Typography.body)
                .foregroundStyle(p.textSecondary)
                .padding(.top, GlintTheme.Space.s)
            VStack(spacing: 0) {
                ForEach(Array(stages.enumerated()), id: \.offset) { i, stage in
                    if i > 0 { GlintHairline() }
                    // The scan's stage row with the run's word ("진행 중 · 항목 12개"): every stage of a run has a
                    // verb of its own in its title, so the word stays neutral.
                    ScanStageRow(title: AppsCopy.stageTitle(stage),
                                 state: AppsRunStages.state(i, current: current, value: AppsRunStages.value(stage, store)),
                                 activeWord: L("진행 중", "In progress"))
                }
            }
            .appsStageListPanel()
            .padding(.top, GlintTheme.Space.l)
            if !store.skipped.isEmpty {
                VStack(spacing: GlintTheme.Space.xs) {
                    ForEach(store.skipped, id: \.appID) { skip in
                        skippedRow(skip, store: store)
                            .transition(a.reduceMotion ? .opacity : .opacity.combined(with: .offset(y: 8)))
                    }
                }
                .padding(.top, GlintTheme.Space.m)
            }
        }
    }

    /// Items of the running plan deleted for good (the sheet said so; the undo line must not promise otherwise).
    private func permanentCount(_ store: ApplicationsStore) -> Int {
        if let plan = store.activePlan { return AppsConfirmSheet.permanentCount(plan) }
        return store.activeInstallerPlan.map { AppsConfirmSheet.permanentCount($0.items) } ?? 0
    }

    private func skippedRow(_ skip: SkippedApp, store: ApplicationsStore) -> some View {
        let name = store.activePlan?.selections.first { ApplicationsStore.subjectID($0.subject) == skip.appID }
            .map { ApplicationsStore.subjectName($0.subject) } ?? (skip.appID as NSString).lastPathComponent
        return HStack(spacing: 10) {
            Image(systemName: "exclamationmark.circle.fill").font(GlintTheme.Typography.glyphStage).foregroundStyle(p.dangerText)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                Text(AppsCopy.skipReason(skip.reason, route: store.activePlan?.privilegedRoute) + (AppsCopy.canForceQuit(skip.reason) ? L(" · 끝나면 강제 종료 후 다시 시도할 수 있어요", " · Force quit and retry when finished") : ""))
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textPrimary)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, GlintTheme.Space.m)
        .padding(.vertical, GlintTheme.Space.s)
        .glintDangerRow()
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Done

/// Done: the moved size as the hero (SummaryHero plays ring close → check → count-up), per-subject results (skipped
/// apps with their reason and a force-quit retry, items that stayed with theirs), the engine's notes and next steps,
/// and under them the audit log the session wrote (§10.11 감사 기록). The panels arrive once the ring has closed and
/// fill the window down to the bar, so the facts and next steps carry the lower half instead of bare sky. The disk
/// footer refreshes as the sequence's last step (§7 완료). One token per run (AppsRevealTokens.done): a sidebar return
/// shows the result at rest, a force-quit retry plays again.
struct AppsDoneView: View {
    var onRetry: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a
    /// Width of the two panels' row (read, not animated), for the notes column's width.
    @State private var panelsWidth: CGFloat = 0

    /// The notes column: 300 pt, 248 pt when the row is narrow (the 900 pt minimum window), so the result panel keeps
    /// room for a skipped row's name, reason and retry button.
    static func notesWidth(_ rowWidth: CGFloat) -> CGFloat { rowWidth > 0 && rowWidth < 680 ? 248 : 300 }

    var body: some View {
        let store = model.applications
        let token = AppsRevealTokens.done(store)
        VStack(alignment: .leading, spacing: GlintTheme.Space.xxl) {
            SummaryHero(amount: .bytes(store.doneBytes),
                        verb: AppsDoneCopy.verb(moved: store.doneItemCount, removed: store.doneRemovedCount,
                                                nothing: store.doneSubjectCount == 0 && store.doneBytes == 0),
                        facts: Self.facts(store), eyebrowKo: eyebrow(store.doneMode), eyebrowEn: "done", playID: token)
            HStack(alignment: .top, spacing: GlintTheme.Space.gridGap) {
                AppsResultPanel(onRetry: onRetry)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .glintReveal(index: 0, token: token, delay: AppsMotion.doneRevealDelay)
                VStack(spacing: GlintTheme.Space.gridGap) {
                    AppsNotesPanel()
                        .frame(maxHeight: .infinity, alignment: .top)
                        .glintReveal(index: 1, token: token, delay: AppsMotion.doneRevealDelay)
                    AppsAuditPanel()
                        .glintReveal(index: 2, token: token, delay: AppsMotion.doneRevealDelay)
                }
                .frame(width: Self.notesWidth(panelsWidth))
                .frame(maxHeight: .infinity, alignment: .top)
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { panelsWidth = $0 }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, GlintTheme.Space.huge)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
        .task(id: token) { refreshDisk(token: token) }
    }

    /// The sidebar's disk bar shrinks last, once the hero's sequence (ring, check, count-up) has played; a return
    /// visit (the sequence already played for this run) or Reduce Motion re-reads it at once. Not tied to the view's
    /// task: leaving the screen during the sequence still lands the refresh.
    private func refreshDisk(token: String) {
        let wait = a.reduceMotion || GlintRevealLedger.hasPlayed(token) ? 0 : GlintTheme.Motion.completionSequence
        Task {
            if wait > 0 { try? await Task.sleep(for: .seconds(wait)) }
            await model.refreshDisk()
        }
    }

    private func eyebrow(_ mode: ApplicationsStore.DoneMode?) -> String {
        switch mode {
        case .reset?: L("초기화 완료", "Reset complete")
        case .leftovers?, .installers?: L("정리 완료", "Cleanup complete")
        default: L("삭제 완료", "Removed")
        }
    }

    /// The hero's facts (§10.11): what the session did · skipped · its run time; then the free space before → after,
    /// only when it really moved (moving to the Trash frees nothing yet, as on 잡동사니 and 공간 지도); the apps force
    /// quit; and the Trash sentence the other done screens say ("휴지통을 비우면 X가 확보돼요"; the result panel's
    /// footer says how to put items back).
    static func facts(_ store: ApplicationsStore) -> [String] {
        let done = store.doneSubjectCount
        let skipped = store.doneSkipped.count
        let failed = store.failedItems.count
        var first: String = switch store.doneMode {
        case .reset?: L("앱 \(AppsCopy.count(done))개 초기화 · 항목 \(AppsCopy.count(store.doneItemCount))개", "Reset \(AppsCopy.count(done)) apps · \(AppsCopy.count(store.doneItemCount)) items")
        case .leftovers?: L("잔여 파일 \(AppsCopy.count(done))그룹 · 항목 \(AppsCopy.count(store.doneItemCount))개", "\(AppsCopy.count(done)) groups of leftovers · \(AppsCopy.count(store.doneItemCount)) items")
        case .installers?: L("설치 파일 \(AppsCopy.count(store.doneItemCount))개", "\(AppsCopy.count(store.doneItemCount)) installers")
        default: L("앱 \(AppsCopy.count(done))개 삭제 · 항목 \(AppsCopy.count(store.doneItemCount))개", "Removed \(AppsCopy.count(done)) apps · \(AppsCopy.count(store.doneItemCount)) items")
        }
        if skipped > 0 { first += L(" · 앱 \(AppsCopy.count(skipped))개 건너뜀", " · \(AppsCopy.count(skipped)) apps skipped") }
        if failed > 0 { first += L(" · \(AppsCopy.count(failed))개 옮기지 못함", " · \(AppsCopy.count(failed)) not moved") }
        // The session's run time, spelt like every module's ("14초", "1분 5초"; §10.11's fact line).
        if store.runFinishedAt != nil { first += " · " + AppsCopy.duration(store.doneDuration) }
        var lines = [first]
        if let before = store.doneFreeBefore, let after = store.doneFreeAfter, AppsCopy.bytes(before) != AppsCopy.bytes(after) {
            lines.append(L("여유 공간 \(AppsCopy.bytes(before)) → \(AppsCopy.bytes(after))", "Free space \(AppsCopy.bytes(before)) → \(AppsCopy.bytes(after))"))
        }
        if !store.forceQuitApps.isEmpty {
            let names = store.forceQuitApps.compactMap { id in store.outcomes.first { $0.id == id }?.name }
            if !names.isEmpty { lines.append(L("강제 종료한 앱: ", "Forced quit · ") + names.joined(separator: ", ")) }
        }
        if store.doneBytes > 0 {
            lines.append(AppsDoneCopy.undoFact(moved: store.doneItemCount, removed: store.doneRemovedCount,
                                               trashedBytes: store.doneTrashedBytes))
        }
        return lines
    }
}

/// "결과": one row per subject, skipped apps (danger rows, reason, force-quit retry), then items that stayed. The rows
/// scroll inside the panel; the undo explanation sits at its foot.
struct AppsResultPanel: View {
    var onRetry: (String) -> Void
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let store = model.applications
        let done = store.outcomes.filter { $0.state == .done }
        let skipped = store.doneSkipped
        let failed = store.failedItems
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(L("결과", "Results")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                Spacer()
                Text(L("항목 \(AppsCopy.count(store.doneItemCount))개 옮김", "Moved \(AppsCopy.count(store.doneItemCount)) items") + (skipped.isEmpty && failed.isEmpty ? "" : L(" · \(AppsCopy.count(skipped.count + failed.count))개 건너뜀", " · \(AppsCopy.count(skipped.count + failed.count)) skipped")))
                    .font(GlintTheme.Typography.callout)
                    .monospacedDigit()
                    .foregroundStyle(p.textSecondary)
                    .appsRollingCount(store.doneItemCount, reduceMotion: a.reduceMotion)
            }
            .padding(.horizontal, GlintTheme.Space.xl)
            .frame(height: GlintTheme.Size.bandHeight)
            GlintHairline()
            ScrollView {
                VStack(spacing: 0) {
                    ForEach(done) { outcome in
                        doneRow(outcome)
                        GlintHairline(leadingInset: 56)
                    }
                    ForEach(skipped) { outcome in
                        skippedRow(outcome)
                    }
                    ForEach(Array(failed.enumerated()), id: \.offset) { _, entry in
                        failedRow(entry.result, subject: store.outcomes.first { $0.id == entry.subjectID }?.name)
                    }
                }
            }
            .frame(maxHeight: .infinity, alignment: .top)
            .scrollBounceBehavior(.basedOnSize)
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            // Up to four lines: at the 900 pt minimum width the panel is narrow and the footer wraps rather than cutting
            // the undo sentence. Never `fixedSize` here: the window's minimum-size pass proposes this panel a width
            // near zero, and a footer free to grow then reported one glyph per line (~1,300 pt), which became the
            // whole split view's minimum height and pushed the hero and the bar out of the window. The priority lets
            // the rows' scroll view give up height first.
            Text(AppsDoneCopy.resultFooter(moved: store.doneItemCount, removed: store.doneRemovedCount))
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .lineSpacing(2)
                .lineLimit(4)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, GlintTheme.Space.xl)
                .padding(.vertical, 14)
                .overlay(alignment: .top) { GlintHairline() }
                .layoutPriority(1)
        }
        // Never probed narrower than a skipped row's name, reason and retry button need (the notes column takes 248 pt
        // at the minimum window, which leaves this panel ~350 pt; with the 300 pt notes column and the insets the
        // screen's minimum stays inside the 900 pt window's detail column).
        .frame(minWidth: Self.minWidth)
        .glintPanel()
    }

    static let minWidth: CGFloat = 240

    private func doneRow(_ outcome: ApplicationsStore.Outcome) -> some View {
        HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "checkmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(p.accentText)
                .frame(width: 24)
            if let app = outcome.app {
                AppsAppIcon(app: app, size: AppsMetrics.iconResult)
            }
            Text(outcome.name).font(GlintTheme.Typography.body).foregroundStyle(p.textPrimary).lineLimit(1)
            if outcome.failedCount > 0 {
                GlintBadge(text: L("\(outcome.failedCount)개 남음", "\(outcome.failedCount) left"), symbol: "exclamationmark.circle")
            }
            Spacer()
            Text(L("항목 \(AppsCopy.count(outcome.movedCount))개", "\(AppsCopy.count(outcome.movedCount)) items"))
                .font(GlintTheme.Typography.bodyNumeral)
                .foregroundStyle(p.textSecondary)
            Text(AppsCopy.bytes(outcome.movedBytes))
                .font(GlintTheme.Typography.numeralInline)
                .foregroundStyle(p.textPrimary)
                .frame(width: 80, alignment: .trailing)
        }
        .padding(.horizontal, GlintTheme.Space.xl)
        .frame(height: AppsMetrics.resultRowHeight)
        .accessibilityElement(children: .combine)
        .accessibilityValue(AppsDoneCopy.rowValue(outcome))
    }

    private func skippedRow(_ outcome: ApplicationsStore.Outcome) -> some View {
        let token: String = if case .skipped(let t) = outcome.state { t } else { "" }
        return HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(p.dangerText)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text(outcome.name).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary).lineLimit(1)
                // Two lines: next to the retry button in a narrow result panel one line cut the reason.
                Text(AppsCopy.skipReason(token) + L(" · 아무것도 옮기지 않았어요", " · Nothing moved"))
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textPrimary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: GlintTheme.Space.s)
            if AppsCopy.canForceQuit(token), outcome.app != nil {
                Button(L("강제 종료 후 다시 시도", "Force Quit and Retry")) { onRetry(outcome.id) }
                    .buttonStyle(GlintInlineButtonStyle())
                    .accessibilityLabel(L("\(outcome.name) 강제 종료 후 다시 시도", "Force quit \(outcome.name) and retry"))
            } else {
                Text(L("지우지 않음", "Not removed")).font(GlintTheme.Typography.callout.weight(.semibold)).foregroundStyle(p.dangerText)
            }
        }
        .padding(.horizontal, GlintTheme.Space.m)
        .padding(.vertical, 6)
        .frame(minHeight: AppsMetrics.dangerRowHeight)
        .glintDangerRow()
        .padding(.horizontal, GlintTheme.Space.s)
        .padding(.vertical, GlintTheme.Space.xs)
        .accessibilityElement(children: .contain)
    }

    private func failedRow(_ r: DisposalItemResult, subject: String?) -> some View {
        HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "exclamationmark.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(p.dangerText)
                .frame(width: 24)
            VStack(alignment: .leading, spacing: 2) {
                Text((r.path as NSString).lastPathComponent)
                    .font(GlintTheme.Typography.body.weight(.semibold))
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text([subject, AppsCopy.failure(r)].compactMap { $0 }.joined(separator: " · "))
                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textPrimary).lineLimit(1)
            }
            Spacer(minLength: GlintTheme.Space.s)
            Text(r.outcome == .partial ? L("일부 남음", "Some left") : L("옮기지 않음", "Not moved"))
                .font(GlintTheme.Typography.callout.weight(.semibold))
                .foregroundStyle(p.dangerText)
        }
        .padding(.horizontal, GlintTheme.Space.m)
        .frame(height: AppsMetrics.dangerRowHeight)
        .glintDangerRow()
        .padding(.horizontal, GlintTheme.Space.s)
        .padding(.vertical, GlintTheme.Space.xs)
        .accessibilityElement(children: .combine)
    }
}

/// "알아 둘 것" (the engine's notes: login items, daemons until restart, receipts needing admin) and next steps. The
/// next steps are row buttons (hover thickens the frost, press darkens it, focus ring on the row). "옮긴 기록" opens
/// the history; the audit log's own path sits in the panel under this one (AppsAuditPanel).
struct AppsNotesPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @State private var loginItemsRefused = false

    var body: some View {
        let store = model.applications
        // The panel fills the column down to the bar; at the 600 pt minimum height the notes and the two next-step rows
        // can be taller than that, so they scroll inside the panel instead of spilling past its background.
        ScrollView {
            content(store)
                .padding(GlintTheme.Space.panelPadding)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .scrollEdgeEffectStyle(.soft, for: .bottom)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .glintPanel()
    }

    private func content(_ store: ApplicationsStore) -> some View {
        VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
            if !store.notes.isEmpty {
                Text(L("알아 둘 것", "Good to know")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                ForEach(store.notes, id: \.self) { token in
                    let note = AppsCopy.note(token)
                    VStack(alignment: .leading, spacing: GlintTheme.Space.s) {
                        HStack(alignment: .firstTextBaseline, spacing: GlintTheme.Space.s) {
                            Image(systemName: note.symbol).font(GlintTheme.Typography.glyphRow).foregroundStyle(p.textSecondary)
                                .frame(width: 16)
                            Text(note.text).font(GlintTheme.Typography.callout).foregroundStyle(p.textPrimary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if token == AppsCopy.loginItemsSettingsNote(in: store.notes) {
                            Button(L("로그인 항목 설정 열기", "Open Login Items")) {
                                Task { loginItemsRefused = !(await store.openLoginItemsSettings()) }
                            }
                            .buttonStyle(GlintInlineButtonStyle())
                            .padding(.leading, 24)
                            if loginItemsRefused {
                                Text(L("열지 못했어요. 시스템 설정 › 일반 › 로그인 항목에서 확인해 주세요.", "Couldn’t open. See System Settings › General › Login Items."))
                                    .font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                                    .padding(.leading, 24)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                    .accessibilityElement(children: .contain)
                }
                GlintHairline().padding(.vertical, GlintTheme.Space.xs)
            }
            Text(L("다음에 해 볼 만한 것", "Next steps")).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
            VStack(spacing: 2) {
                next(symbol: "trash", title: L("휴지통 비우기", "Empty Trash"), detail: L("정리에서 비우면 공간이 생겨요", "Empty Trash in Cleanup to free space")) {
                    model.selectedModule = .cleanup
                }
                next(symbol: "clock.arrow.circlepath", title: L("옮긴 기록", "Move history"), detail: L("언제 무엇을 옮겼는지 보기", "View items and move times")) {
                    model.showHistory = true
                }
            }
            // The rows' hover backgrounds reach a little past the text column, which stays aligned with the headings.
            .padding(.horizontal, -GlintTheme.Space.s)
        }
    }

    private func next(symbol: String, title: String, detail: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: GlintTheme.Space.m) {
                GlintIconWell(symbol: symbol)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(GlintTheme.Typography.body.weight(.semibold)).foregroundStyle(p.textPrimary)
                    Text(detail).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right").font(GlintTheme.Typography.glyphInline).foregroundStyle(p.textSecondary)
            }
            .padding(.horizontal, GlintTheme.Space.s)
            .frame(minHeight: GlintTheme.Space.itemRowHeight)
            .contentShape(Rectangle())
        }
        .buttonStyle(GlintRowButtonStyle())
        .accessibilityLabel(title)
        .accessibilityHint(detail)
    }
}
