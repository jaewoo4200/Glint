import GlintCore
import SwiftUI

/// "기록" sheet (toolbar clock): what Glint removed or moved to the Trash in the last 30 days, one card per cleanup run
/// with its items and Put Back for trashed ones, and the last scan of each module. System sheet chrome, opaque panel,
/// no glass and no halos (DESIGN.md §2 L3, §10.12, §17.8): depth here is opaque elevation (`.glintPanel(level: .card)`:
/// raised cards, e1, a lit lip), wells for the items. The store is the app's (`model.history`), so Put Back state
/// survives the sheet.
struct HistoryScreen: View {
    @AppStorage("privacy.sharing") private var sharing = false
    @AppStorage("privacy.hideHistory") private var hideHistory = false
    enum Tab: Hashable { case cleanups, scans }

    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @Environment(\.glintPalette) private var p
    @State private var tab: Tab = .cleanups
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        if sharing || hideHistory {
            VStack(spacing: 16) {
                Image(systemName: "eye.slash").font(.largeTitle)
                Text(L("정리 기록의 파일 정보를 가렸습니다", "History details are hidden")).font(.headline)
                if !sharing {
                    Button(L("이름과 경로 표시", "Show names and paths")) { hideHistory = false }
                }
                Button(L("닫기", "Close")) { dismiss() }.keyboardShortcut(.cancelAction)
            }.frame(minWidth: 520, minHeight: 340)
        } else { historyContent }
    }

    @ViewBuilder private var historyContent: some View {
        let store = model.history
        VStack(alignment: .leading, spacing: 0) {
            header(store)
                .padding(.horizontal, GlintTheme.Space.xxl)
                .padding(.top, GlintTheme.Space.xxl)
                .padding(.bottom, GlintTheme.Space.l)
            if tab == .cleanups {
                HistoryControls(store: store).padding(.horizontal, 22).padding(.bottom, 10)
            }
            GlintHairline()
            ZStack {
                if store.hasLoaded {
                    content(store, token: Self.revealToken(store))
                        .id(tab)
                        .transition(.opacity)
                } else {
                    ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // A tab switch cross-fades the lists (a fade under Reduce Motion too: nothing travels).
            .animation(.easeOut(duration: GlintTheme.Motion.quick), value: tab)
            // The footer is a bar the lists scroll beneath: their last rows fade under it (the soft scroll edge,
            // DESIGN.md §11) instead of being cut through at its divider.
            // No divider in the bar: a line there is drawn over the scrolling rows (it cut through glyphs); the soft
            // scroll edge alone separates list and footer, and the footer is opaque so no row text shows through it.
            .safeAreaBar(edge: .bottom, spacing: 0) {
                footer(store)
                    .padding(.horizontal, GlintTheme.Space.xxl)
                    .padding(.vertical, GlintTheme.Space.m)
                    .frame(maxWidth: .infinity)
                    .background(p.panel)
            }
        }
        .frame(width: 660, height: 540)
        .interactiveDismissDisabled(store.restoringBatch)
        .onDisappear { store.search = "" }
        .background(p.panel)
        // Reopened: the remembered runs show at once and refresh in place.
        .task(id: scenePhase) {
            // Recheck after changes in Finder without polling or listing the whole Trash.
            if scenePhase == .active || !store.hasLoaded { await store.load() }
        }
    }

    @ViewBuilder private func content(_ store: HistoryStore, token: String) -> some View {
        switch tab {
        case .cleanups: HistoryCleanupsList(store: store, revealToken: token, open: open)
        case .scans: HistoryScansList(store: store, revealToken: token, open: open)
        }
    }

    /// One entrance per set of records (DESIGN.md §7 타일 등장, GlintRevealLedger): the cards rise in the first time the
    /// sheet shows these records. The other tab, cards scrolled into view later, and the sheet reopened over the same
    /// records appear at rest; a new cleanup run or a new scan makes a new set, which plays again.
    static func revealToken(_ store: HistoryStore) -> String {
        let run = store.runs.first.map { "\($0.id.uuidString)@\($0.finishedAt.timeIntervalSinceReferenceDate)" } ?? "-"
        let scan = store.lastScans.first.map { "\($0.module.rawValue)@\($0.finishedAt.timeIntervalSinceReferenceDate)" } ?? "-"
        return "history.\(store.runs.count).\(run).\(store.lastScans.count).\(scan)"
    }

    /// A row or an empty state that leads somewhere: highlight that module and close the sheet.
    private func open(_ module: Module) {
        model.selectedModule = module
        dismiss()
    }

    private func header(_ store: HistoryStore) -> some View {
        HStack(alignment: .top, spacing: GlintTheme.Space.l) {
            VStack(alignment: .leading, spacing: GlintTheme.Space.xs) {
                GlintEyebrow(ko: L("기록", "History"), en: "history")
                Text(tab == .cleanups ? L("최근 30일 정리 기록", "Cleanup history · Last 30 days") : L("지난 스캔", "Last scan"))
                    .font(GlintTheme.Typography.title)
                    .foregroundStyle(p.textPrimary)
                    .contentTransition(.opacity)
                HistorySubtitle(store: store, tab: tab)
            }
            .animation(.easeOut(duration: GlintTheme.Motion.quick), value: tab)
            Spacer(minLength: 0)
            Picker(L("보기", "View"), selection: $tab) {
                Text(L("정리 기록", "Cleanup history")).tag(Tab.cleanups)
                Text(L("지난 스캔", "Last scan")).tag(Tab.scans)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .fixedSize()
        }
    }

    private func footer(_ store: HistoryStore) -> some View {
        HStack(spacing: GlintTheme.Space.s) {
            ZStack(alignment: .leading) {
                if let result = store.lastPutBack {
                    HistoryPutBackLine(result: result)
                        .transition(.opacity)
                } else {
                    Text(L("휴지통을 비우면 그 항목은 더 이상 되돌릴 수 없어요.", "Items cannot be restored after you empty Trash."))
                        .font(GlintTheme.Typography.callout)
                        .foregroundStyle(p.textSecondary)
                        .transition(.opacity)
                }
            }
            Spacer(minLength: GlintTheme.Space.s)
            Button(L("닫기", "Close")) { dismiss() }.disabled(store.restoringBatch)
                .keyboardShortcut(.cancelAction)
                .controlSize(.large)
        }
        .animation(.easeOut(duration: GlintTheme.Motion.quick), value: store.lastPutBack)
    }
}

/// The line under the title: how many runs and items, and how many can still be put back (it counts down as items
/// are restored). A tab switch swaps the sentence with a cross-fade (the header's animation); only the restorable
/// count rolls (`.numericText()`, keyed on that count alone; Reduce Motion: the new value at once).
private struct HistorySubtitle: View {
    let store: HistoryStore
    let tab: HistoryScreen.Tab
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        ZStack(alignment: .topLeading) {
            Text(text)
                .font(GlintTheme.Typography.callout)
                .foregroundStyle(p.textSecondary)
                .monospacedDigit()
                .contentTransition(a.reduceMotion ? .opacity : .numericText())
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: store.restorableCount)
                .id(tab)
                .transition(.opacity)
        }
    }

    private var text: String {
        guard store.hasLoaded else { return " " }
        switch tab {
        case .cleanups:
            if store.damaged || store.expiryFailed { return L("일부 기록을 읽거나 정리할 수 없어요. 원본을 확인하세요.", "Some records could not be read or expired. Check the original files.") }
            if store.restoreReceiptFailed { return L("파일은 되돌렸지만 기록을 저장하지 못했어요. 원래 위치를 확인해 주세요.", "The file was restored but its history couldn’t be saved. Check the original location.") }
            if store.restoringBatch { return L("순서대로 복원 중…", "Restoring items…") }
            if !store.batchSummary.isEmpty { return store.batchSummary }
            guard !store.runs.isEmpty else { return L("최근 30일간 삭제하거나 휴지통으로 옮긴 항목을 보여 줘요.", "See files removed or moved to Trash in the last 30 days.") }
            let base = L("정리 \(RecordText.count(store.runs.count))번 · 항목 \(RecordText.count(store.totalItemCount))개", "\(RecordText.count(store.runs.count)) cleanups · \(RecordText.count(store.totalItemCount)) items")
            let restorable = store.restorableCount
            return restorable > 0 ? L("\(base) · 되돌릴 수 있는 항목 \(RecordText.count(restorable))개", "\(base) · \(RecordText.count(restorable)) restorable items") : base
        case .scans:
            return L("모듈마다 마지막으로 스캔한 결과예요. 스캔은 아무것도 지우지 않아요.", "Latest scan for each section. Scanning never removes files.")
        }
    }
}

// MARK: - 정리 기록

struct HistoryCleanupsList: View {
    let store: HistoryStore
    let revealToken: String
    let open: (Module) -> Void
    @GlintA11yState private var a
    /// The newest run starts open. View state only: expanding and "모두 보기" animate on the list below.
    @State private var expanded: Set<UUID>
    /// Items shown per run beyond the first page ("모두 보기").
    @State private var limits: [UUID: Int] = [:]

    init(store: HistoryStore, revealToken: String, open: @escaping (Module) -> Void) {
        self.store = store
        self.revealToken = revealToken
        self.open = open
        _expanded = State(initialValue: store.runs.first.map { [$0.id] } ?? [])
    }

    var body: some View {
        let shown = store.matches
        if !store.search.isEmpty && shown.isEmpty {
            Text(L("검색 결과가 없어요", "No matches"))
        } else if store.runs.isEmpty {
            GlintEmptyState(symbol: "clock.arrow.circlepath", title: L("아직 정리한 기록이 없어요", "No cleanups yet"),
                            detail: L("정리하면 무엇을 지웠고 무엇을 휴지통으로 옮겼는지 여기에 30일 동안 남겨요.\n휴지통으로 옮긴 항목은 여기서 되돌릴 수 있어요.", "Review the last 30 days of removals and moves to Trash.\nRestore eligible items here."),
                            actionTitle: L("정리 열기", "Open Cleanup"), action: { open(.cleanup) })
                .glintReveal(index: 0, token: revealToken)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: GlintTheme.Space.l) {
                    if store.search.isEmpty { HistorySpaceReport(store: store) }
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, run in
                        HistoryRunCard(run: run, store: store, isExpanded: store.search.isEmpty ? expansion(run.id) : .constant(true), limit: limit(run.id))
                            .disabled(store.restoringBatch)
                            .glintReveal(index: index, token: revealToken)
                    }
                    HistoryAuditLine(store: store)
                        .padding(.top, GlintTheme.Space.xs)
                        .glintReveal(index: store.runs.count, token: revealToken)
                }
                .padding(.horizontal, GlintTheme.Space.xxl)
                .padding(.vertical, GlintTheme.Space.l)
                // A run opening or closing, or showing all its items, moves the cards below with it (scoped to this
                // list, so nothing else animates); Reduce Motion: at once.
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: expanded)
                .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.standard), value: limits)
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
            // The list had no runs when it was built (a refresh brought the first one): open the newest now.
            .onAppear { if expanded.isEmpty, let first = store.runs.first { expanded = [first.id] } }
        }
    }

    private func expansion(_ id: UUID) -> Binding<Bool> {
        Binding(get: { expanded.contains(id) }, set: { on in if on { expanded.insert(id) } else { expanded.remove(id) } })
    }

    private func limit(_ id: UUID) -> Binding<Int> {
        Binding(get: { limits[id] ?? HistoryRunCard.pageSize }, set: { limits[id] = $0 })
    }
}

/// One run: a header row button (module, when, how much) that expands into the run's items, in a well.
struct HistoryRunCard: View {
    static let pageSize = 50
    /// Where the run title starts (padding 14 + chevron 10 + gap 12 + well 28 + gap 12): item rows and their
    /// separators start there too, so the names line up under the title.
    static let textInset: CGFloat = 14 + 10 + GlintTheme.Space.m + GlintTheme.Size.iconWellRow + GlintTheme.Space.m
    /// The Put Back column at the end of an item row.
    static let putBackColumn: CGFloat = 72

    let run: HistoryStore.Run
    let store: HistoryStore
    @Binding var isExpanded: Bool
    @Binding var limit: Int
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let card = RoundedRectangle(cornerRadius: GlintPanelLevel.card.radius, style: .continuous)
        VStack(spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                header
            }
            // The card is opaque (a sheet has no aurora): hover is the plain wash, not the white frost.
            .buttonStyle(GlintRowButtonStyle(inset: 4, opaqueSurface: true))
            .accessibilityLabel(L("\(run.module.plainTitle) 실행 기록, \(RecordText.stamp(run.finishedAt)), \(primary.amount) \(primary.verb), \(facts)", "\(run.module.plainTitle) history, \(RecordText.stamp(run.finishedAt)), \(primary.amount) \(primary.verb), \(facts)"))
            .accessibilityValue(isExpanded ? L("펼침", "Expanded") : L("접힘", "Collapsed"))
            .accessibilityHint(L("항목을 보거나 숨겨요", "Show or hide items"))

            if isExpanded {
                items
                    .transition(a.reduceMotion ? AnyTransition.opacity : AnyTransition.opacity.combined(with: .offset(y: -6)))
            }
        }
        // The items' well runs to the card's bottom edge: clipped to the card so its corners stay round.
        .clipShape(card)
        .glintPanel(level: .card)
    }

    private var items: some View {
        VStack(spacing: 0) {
            GlintHairline()
            LazyVStack(spacing: 0) {
                ForEach(Array(run.items.prefix(limit).enumerated()), id: \.element.id) { index, item in
                    if index > 0 { GlintHairline(leadingInset: Self.textInset) }
                    HistoryItemRow(item: item, store: store)
                }
            }
            if run.items.count > limit {
                GlintHairline(leadingInset: Self.textInset)
                HStack {
                    Text(L("외 \(RecordText.count(run.items.count - limit))개 · 크기순으로 보여 줘요", "\(RecordText.count(run.items.count - limit)) more · Sorted by size"))
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                    Spacer()
                    Button(L("모두 보기", "Show All")) { limit = run.items.count }
                        .buttonStyle(GlintInlineButtonStyle())
                }
                .padding(.leading, Self.textInset)
                .padding(.trailing, 14)
                .padding(.vertical, 8)
            }
        }
        // The items sit in a well under the header (§2: inner sections are opaque sunken).
        .background(p.sunken)
    }

    private var header: some View {
        HStack(spacing: GlintTheme.Space.m) {
            Image(systemName: "chevron.right")
                .font(GlintTheme.Typography.glyphInline)
                .foregroundStyle(p.textSecondary)
                .rotationEffect(.degrees(isExpanded ? 90 : 0))
                .frame(width: 10)
            GlintIconWell(symbol: run.module.symbol, size: GlintTheme.Size.iconWellRow)
            VStack(alignment: .leading, spacing: 2) {
                Text(run.module.plainTitle)
                    .font(GlintTheme.Typography.headline)
                    .foregroundStyle(p.textPrimary)
                Text(RecordText.stamp(run.finishedAt))
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
            }
            Spacer(minLength: GlintTheme.Space.s)
            VStack(alignment: .trailing, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(primary.amount).font(GlintTheme.Typography.numeralInline).foregroundStyle(p.textPrimary)
                    Text(primary.verb).font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                }
                Text(facts)
                    .font(GlintTheme.Typography.captionNumeral)
                    .foregroundStyle(p.textSecondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    /// The run's amount in its done screen's words (§12.2): 점검's hero counts what went to the Trash in what it freed
    /// (CheckupStore.Report.cleanedBytes), 정리's counts what was freed and names the Trash apart, and a run that only
    /// moved things (잡동사니, 공간 지도) says how much went to the Trash.
    private var primary: (amount: String, verb: String) {
        if run.module == .checkup, run.cleanedBytes > 0 { return (RecordText.bytes(run.cleanedBytes), L("처리", "processed")) }
        if run.freedBytes > 0 { return (RecordText.bytes(run.freedBytes), L("삭제 처리", "removed")) }
        if run.trashedBytes > 0 { return (RecordText.bytes(run.trashedBytes), L("휴지통으로", "to Trash")) }
        return ("0 B", L("처리", "processed"))
    }

    private var facts: String {
        var parts = [L("항목 \(RecordText.count(run.items.count))개", "\(RecordText.count(run.items.count)) items")]
        if run.module == .checkup {
            if run.freedBytes > 0, run.trashedBytes > 0 { parts.append(L("그중 휴지통 \(RecordText.bytes(run.trashedBytes))", "Including \(RecordText.bytes(run.trashedBytes)) in Trash")) }
        } else if run.freedBytes > 0, run.trashedBytes > 0 {
            parts.append(L("휴지통 \(RecordText.bytes(run.trashedBytes))", "Trash \(RecordText.bytes(run.trashedBytes))"))
        }
        if run.failedCount > 0 { parts.append(L("실패 \(RecordText.count(run.failedCount))개", "\(RecordText.count(run.failedCount)) failed")) }
        if run.skippedCount > 0 { parts.append(L("건너뜀 \(RecordText.count(run.skippedCount))개", "\(RecordText.count(run.skippedCount)) skipped")) }
        if run.interruptedCount > 0 { parts.append(L("중단 \(RecordText.count(run.interruptedCount))개", "\(RecordText.count(run.interruptedCount)) interrupted")) }
        return parts.joined(separator: " · ")
    }
}

/// One item of a run: name + full path (head truncation), what happened (shape + words), size, and Put Back for an
/// item that is still in the Trash. Restoring shows progress in the button's place; the outcome badge swaps with a
/// small scale + fade; a failed Put Back says why on the row itself.
struct HistoryItemRow: View {
    let item: HistoryStore.Item
    let store: HistoryStore
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    var body: some View {
        let restored = store.isRestored(item)
        let restoring = store.restoring.contains(item.id)
        let failure = restored ? nil : store.failedPutBack[item.id]
        let motion: Animation? = a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick)
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(item.name)
                    .font(GlintTheme.Typography.body)
                    .foregroundStyle(p.textPrimary)
                    .lineLimit(1)
                Text(RecordText.abbreviated(item.path))
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textTertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                if item.outcome == .failed || item.outcome == .partial || item.outcome == .skipped {
                    Text(RecordText.actionAdvice(item.record.error)).font(.caption).foregroundStyle(.secondary)
                }
                if let failure {
                    Label {
                        Text(failure)
                    } icon: {
                        Image(systemName: "exclamationmark.circle.fill")
                    }
                    .font(GlintTheme.Typography.caption)
                    .foregroundStyle(p.dangerText)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                    if let path = item.record.trashedPath {
                        HStack {
                            Button(L("휴지통에서 보기", "Show in Trash")) { Task { await store.reveal(URL(filePath: path)) } }
                            if store.needsRestoreAccess.contains(item.id) {
                                Button(L("접근 권한 설정", "Access Settings")) { Task { await store.openRestoreSettings() } }
                            }
                        }
                        .buttonStyle(GlintInlineButtonStyle())
                        if store.needsRestoreAccess.contains(item.id), let help = store.settingsHelp {
                            Text(help).font(GlintTheme.Typography.caption).foregroundStyle(p.textSecondary)
                        }
                    }
                }
            }
            .layoutPriority(1)
            Spacer(minLength: 8)
            ZStack(alignment: .trailing) {
                outcome(restored: restored)
                    .id(restored)
                    .transition(a.reduceMotion ? AnyTransition.opacity
                                : AnyTransition.scale(scale: 0.85).combined(with: .opacity))
            }
            Text(RecordText.bytes(item.bytes))
                .font(GlintTheme.Typography.captionNumeral.weight(.semibold))
                .foregroundStyle(p.textPrimary)
                .frame(width: ReviewItemRow.sizeColumn, alignment: .trailing)
            ZStack(alignment: .trailing) {
                if restoring {
                    ProgressView()
                        .controlSize(.mini)
                        .accessibilityLabel(L("\(item.name) 되돌리는 중", "Restoring \(item.name)"))
                } else if store.canPutBack(item) {
                    Button(L("되돌리기", "Restore")) { Task { await store.putBack(item) } }
                        .buttonStyle(GlintInlineButtonStyle())
                        .accessibilityLabel(L("\(item.name) 되돌리기", "Restore \(item.name)"))
                        .accessibilityHint(L("휴지통에서 원래 위치로 옮겨요", "Return this item from Trash to its original location"))
                }
            }
            .frame(width: HistoryRunCard.putBackColumn, alignment: .trailing)
        }
        .padding(.leading, HistoryRunCard.textInset)
        .padding(.trailing, 14)
        .padding(.vertical, 7)
        .animation(motion, value: restored)
        .animation(motion, value: restoring)
        .animation(motion, value: failure)
        .accessibilityElement(children: .contain)
    }

    @ViewBuilder private func outcome(restored: Bool) -> some View {
        if restored {
            GlintBadge(text: L("되돌림", "Restored"), symbol: "arrow.uturn.backward", tone: .accent)
        } else if store.missing.contains(item.id) {
            GlintBadge(text: L("휴지통에 없음", "Missing from Trash"), symbol: "trash.slash", tone: .accent)
        } else {
            switch item.outcome {
            case .removed: GlintBadge(text: L("삭제됨", "Deleted"), symbol: "checkmark")
            case .trashed: GlintBadge(text: L("휴지통", "Trash"), symbol: "trash")
            case .skipped: GlintBadge(text: L("건너뜀", "Skipped"), symbol: "arrow.uturn.forward")
            case .partial: failure(L("일부만 지움", "Partly removed"))
            case .failed: failure(L("지우지 않음", "Not removed"))
            case nil: GlintBadge(text: L("중단됨", "Interrupted"), symbol: "questionmark.circle")
            }
        }
    }

    private func failure(_ text: String) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "exclamationmark.circle.fill").font(GlintTheme.Typography.glyphLock.weight(.semibold))
            Text(text).font(GlintTheme.Typography.badge)
        }
        .foregroundStyle(p.dangerText)
        .fixedSize()
        .accessibilityElement(children: .combine)
    }
}

/// "감사 기록" path under the run list, with Finder에서 보기.
struct HistoryAuditLine: View {
    let store: HistoryStore
    @Environment(\.glintPalette) private var p

    var body: some View {
        HStack(spacing: GlintTheme.Space.s) {
            Image(systemName: "doc.text").font(GlintTheme.Typography.glyphRow).foregroundStyle(p.textSecondary)
            Text(L("감사 기록", "Audit log")).font(GlintTheme.Typography.caption.weight(.semibold)).foregroundStyle(p.textSecondary)
            Text(RecordText.abbreviated(store.auditLogDirectory.path(percentEncoded: false)))
                .font(GlintTheme.Typography.path)
                .foregroundStyle(p.textTertiary)
                .lineLimit(1)
                .truncationMode(.head)
            Spacer(minLength: GlintTheme.Space.s)
            Button(L("Finder에서 보기", "Show in Finder")) { Task { await store.reveal(store.auditLogDirectory) } }
                .buttonStyle(GlintInlineButtonStyle())
        }
        .padding(.horizontal, GlintTheme.Space.xs)
    }
}

/// The sheet's status line after a Put Back: ✓ where it went, or ! why it could not. The destination folder is
/// truncated at its head so the meaningful tail always shows (DESIGN.md §5).
struct HistoryPutBackLine: View {
    let result: HistoryStore.PutBackResult
    @Environment(\.glintPalette) private var p

    var body: some View {
        HStack(spacing: 6) {
            switch result {
            case .restored(let name, let to):
                Image(systemName: "checkmark.circle.fill").foregroundStyle(p.accentText)
                Text(L("되돌렸어요 · \(name)", "Restored · \(name)"))
                    .foregroundStyle(p.textPrimary)
                    .layoutPriority(1)
                Text("→ \(RecordText.abbreviated((to as NSString).deletingLastPathComponent))")
                    .font(GlintTheme.Typography.path)
                    .foregroundStyle(p.textTertiary)
                    .truncationMode(.head)
            case .failed(let name, let reason):
                Image(systemName: "exclamationmark.circle.fill").foregroundStyle(p.dangerText)
                Text(L("되돌리지 못했어요 · \(name)", "Restore failed · \(name)"))
                    .foregroundStyle(p.textPrimary)
                    .layoutPriority(1)
                Text(reason)
                    .foregroundStyle(p.textSecondary)
                    .truncationMode(.tail)
            }
        }
        .font(GlintTheme.Typography.callout)
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - 지난 스캔

struct HistoryScansList: View {
    let store: HistoryStore
    let revealToken: String
    let open: (Module) -> Void
    @Environment(\.glintPalette) private var p

    var body: some View {
        if let error = store.lastScansError {
            GlintEmptyState(symbol: "exclamationmark.circle", title: L("지난 스캔 기록을 읽지 못했어요", "Couldn’t read scan history"),
                            detail: RecordText.failure(error) + L("\n다음 스캔이 끝나면 새로 기록해요.", "\nThe next scan will update this record."))
                .glintReveal(index: 0, token: revealToken)
        } else if store.lastScans.isEmpty {
            GlintEmptyState(symbol: "magnifyingglass", title: L("아직 스캔한 적이 없어요", "No scans yet"),
                            detail: L("스캔이 끝나면 찾은 용량과 항목 수가 여기에 쌓여요.\n확인하기 전에는 아무것도 지우지 않아요.", "After a scan, see how many items were found and their size.\nNothing is removed until you confirm."),
                            actionTitle: L("점검 열기", "Open Checkup"), action: { open(.checkup) })
                .glintReveal(index: 0, token: revealToken)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: GlintTheme.Space.m) {
                    VStack(spacing: 0) {
                        ForEach(Array(store.lastScans.enumerated()), id: \.element.module) { index, scan in
                            if index > 0 { GlintHairline(leadingInset: HistoryScanRow.textInset) }
                            HistoryScanRow(scan: scan) { open(scan.module) }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: GlintPanelLevel.card.radius, style: .continuous))
                    .glintPanel(level: .card)
                    .glintReveal(index: 0, token: revealToken)
                    Text(L("행을 누르면 그 모듈을 열어요. 다시 스캔하면 결과가 새로 바뀌어요.", "Click a row to open its section. Scan again to refresh results."))
                        .font(GlintTheme.Typography.caption)
                        .foregroundStyle(p.textSecondary)
                        .padding(.horizontal, GlintTheme.Space.xs)
                        .glintReveal(index: 1, token: revealToken)
                }
                .padding(.horizontal, GlintTheme.Space.xxl)
                .padding(.vertical, GlintTheme.Space.l)
            }
            .scrollEdgeEffectStyle(.soft, for: .bottom)
        }
    }
}

/// One module's last scan; the row opens that module.
struct HistoryScanRow: View {
    /// Where the module name starts (padding 14 + well 28 + gap 12): separators start there.
    static let textInset: CGFloat = 14 + GlintTheme.Size.iconWellRow + GlintTheme.Space.m

    let scan: ModuleScanSummary
    var onOpen: () -> Void = {}
    @Environment(\.glintPalette) private var p

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: GlintTheme.Space.m) {
                GlintIconWell(symbol: scan.module.symbol, size: GlintTheme.Size.iconWellRow)
                VStack(alignment: .leading, spacing: 2) {
                    Text(scan.module.plainTitle).font(GlintTheme.Typography.headline).foregroundStyle(p.textPrimary)
                    Text(RecordText.stamp(scan.finishedAt))
                        .font(GlintTheme.Typography.captionNumeral)
                        .foregroundStyle(p.textSecondary)
                }
                Spacer(minLength: GlintTheme.Space.s)
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(RecordText.bytes(scan.totalBytes)).font(GlintTheme.Typography.numeralInline).foregroundStyle(p.textPrimary)
                        Text(scan.module == .spaceMap ? L("살펴봄", "Checked") : L("찾음", "Found"))
                            .font(GlintTheme.Typography.callout).foregroundStyle(p.textSecondary)
                    }
                    Text(L("항목 \(RecordText.count(scan.itemCount))개", "\(RecordText.count(scan.itemCount)) items"))
                        .font(GlintTheme.Typography.captionNumeral)
                        .foregroundStyle(p.textSecondary)
                }
                Image(systemName: "chevron.right")
                    .font(GlintTheme.Typography.glyphInline)
                    .foregroundStyle(p.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .buttonStyle(GlintRowButtonStyle(inset: 4, opaqueSurface: true))
        .accessibilityHint(L("\(scan.module.plainTitle) 화면을 열어요", "Open \(scan.module.plainTitle)"))
    }
}
