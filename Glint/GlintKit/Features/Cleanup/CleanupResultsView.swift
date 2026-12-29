import GlintCore
import SwiftUI

/// 정리 results (DESIGN.md §10.3, render smartcare-results-*, this module's copy): what the run would clean as the one
/// hero numeral, the total found beside it, one ResultTile per catalog group in a 3-column grid (the whole tile opens
/// its review, the include toggle checks or clears the group's smart picks), and the "정리하면" projection under the
/// grid so the spare height carries the disk numbers. The tiles, the hero, the bar and the run read one selection.
struct CleanupResultsView: View {
    var onReview: (String?) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p
    @GlintA11yState private var a

    private let columns = Array(repeating: GridItem(.flexible(), spacing: GlintTheme.Space.gridGap, alignment: .top), count: 3)

    /// The entrance plays once per result set (one scan): back from the review or a sidebar visit, the tiles are at rest.
    static func revealToken(_ store: CleanupStore) -> String {
        "cleanup.results.\(store.scanStartedAt?.timeIntervalSince1970 ?? 0)"
    }

    var body: some View {
        let store = model.cleanup
        let groups = store.listedGroups
        let token = Self.revealToken(store)
        VStack(alignment: .leading, spacing: 0) {
            GlintEyebrow(ko: L("정리 결과", "Cleanup results"), en: "results")
            if groups.isEmpty {
                // A check: nothing is left to do (§8). The bar offers 완료; the way forward here is a new scan.
                GlintEmptyState(symbol: "checkmark.circle", title: L("정리할 정크가 없어요", "No junk to clean"),
                                detail: L("\(Self.scanLine(store)). 다시 만들어지는 파일이 쌓이면 다음 스캔에서 보여 드릴게요.", "\(Self.scanLine(store)). Regenerable files will appear here as they accumulate."),
                                actionTitle: L("다시 스캔", "Rescan"), actionSymbol: "arrow.clockwise", action: { store.startScan() })
                    .glintPanel()
                    .padding(.top, GlintTheme.Space.xxl)
                    .frame(maxHeight: 360)
                Spacer(minLength: 0)
            } else {
                header(store)
                LazyVGrid(columns: columns, alignment: .leading, spacing: GlintTheme.Space.gridGap) {
                    ForEach(Array(groups.enumerated()), id: \.element.id) { index, group in
                        tile(group, store)
                            .frame(minHeight: 150, maxHeight: 176)
                            .glintReveal(index: index, token: token)
                    }
                }
                .padding(.top, GlintTheme.Space.xxl)
                if store.scanWasStopped {
                    CleanupStoppedNotice()
                        .glintReveal(index: groups.count, token: token)
                        .padding(.top, GlintTheme.Space.gridGap)
                }
                projection(store, index: groups.count + 1, token: token)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .padding(.horizontal, GlintTheme.Space.contentInset)
        .padding(.top, GlintTheme.Space.l)
        .padding(.bottom, GlintTheme.Space.actionBarReserve)
    }

    private func header(_ store: CleanupStore) -> some View {
        let hero = ByteCountText.split(store.selectedBytes)
        return HStack(alignment: .lastTextBaseline) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                GlintNumeral(value: hero.value, unit: hero.unit, size: .hero)
                Text(store.selectedCount > 0 ? L("바로 정리할 수 있어요", "Ready to clean") : L("고른 항목이 없어요", "Nothing selected"))
                    .font(GlintTheme.Typography.title)
                    .foregroundStyle(p.textPrimary)
                    .contentTransition(.opacity)
            }
            .accessibilityElement(children: .combine)
            // The numeral rolls when a tile is included or excluded, with the tile's own 0.18 s change (§7 포함 토글),
            // so the hero never lags the tile it follows (the change is the store's; only this view moves).
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: store.selectedBytes)
            Spacer(minLength: GlintTheme.Space.xl)
            VStack(alignment: .trailing, spacing: 3) {
                Text(L("찾은 \(CleanupFormat.bytes(store.totalBytes)) · 항목 \(CleanupFormat.count(store.totalItems))개", "Found \(CleanupFormat.bytes(store.totalBytes)) · \(CleanupFormat.count(store.totalItems)) items"))
                    .font(GlintTheme.Typography.body.weight(.semibold))
                    .foregroundStyle(p.textPrimary)
                Text(Self.scanLine(store))
                    .font(GlintTheme.Typography.callout)
                    .foregroundStyle(p.textSecondary)
            }
            .monospacedDigit()
            .accessibilityElement(children: .combine)
        }
        .padding(.top, GlintTheme.Space.xs)
    }

    // MARK: Tiles

    private func tile(_ group: CleanupStore.GroupRow, _ store: CleanupStore) -> some View {
        let included = group.selectedCount > 0
        let readable = group.itemCount > 0
        let picksItself = group.smartSelectedCount > 0
        // Included: what the run takes from the group. Excluded: what is there, in secondary ink (never opacity).
        let parts = ByteCountText.split(included ? group.selectedBytes : group.totalBytes)
        let guidance = !readable ? L("권한이 필요해요", "Permission required") : !picksItself ? L("직접 골라 주세요", "Choose manually") : L("포함 안 함", "Excluded")
        let tileModel = ResultTileModel(id: group.id, symbol: store.symbol(forGroup: group.id), title: store.title(forGroup: group.id),
                                        value: parts.value, unit: parts.unit, detail: detail(group), included: included,
                                        guidance: guidance, reviewTitle: L("검토", "Review"), runVerb: L("정리", "Cleanup"))
        let first = group.categories.first { $0.itemCount > 0 }?.id ?? group.categories.first(where: \.isBlocked)?.id
        return ResultTile(model: tileModel,
                          // Including takes the group's smart picks. A group with none (휴지통, 기기 백업: "직접 골라 주세요")
                          // or that could not be read has nothing to include that way: its toggle opens the review,
                          // where the user picks (or reads why). Excluding always clears the group.
                          onToggle: {
                              if included { store.setGroupIncluded(group.id, false) }
                              else if readable && picksItself { store.setGroupIncluded(group.id, true) }
                              else { onReview(first) }
                          },
                          onReview: { onReview(first) })
            // VoiceOver: on a group the toggle cannot include by itself, say that it opens the review instead.
            .accessibilityHint(included || (readable && picksItself) ? ""
                               : readable ? L("검토 화면을 열어요. 항목은 거기서 직접 골라요", "Open review to choose items manually")
                               : L("검토 화면을 열어요. 읽지 못한 이유를 거기서 알려 드려요", "Open review to see why this couldn’t be read"))
            // Include toggle (§7): fill ↔ ring, the shadow lifts off and the dashed edge draws, 0.18 s. Reduce Motion: at once.
            .animation(a.reduceMotion ? nil : .easeOut(duration: GlintTheme.Motion.quick), value: included)
    }

    private func detail(_ group: CleanupStore.GroupRow) -> String {
        if group.itemCount == 0 { return L("읽지 못한 카테고리가 있어요", "Some categories could not be read") }
        let items = L("항목 \(CleanupFormat.count(group.itemCount))개", "\(CleanupFormat.count(group.itemCount)) items")
        // A group the stopped scan was cut off in never reads as complete (§12.1): what it found is only part of it.
        if model.cleanup.partlyScannedGroups.contains(group.id) { return L("\(items) · 일부만 찾음", "\(items) · Partial results") }
        if group.selectedCount == 0 { return group.smartSelectedCount == 0 ? L("\(items) · 자동 선택 안 함", "\(items) · Not preselected") : L("\(items) · 고르지 않음", "\(items) · None selected") }
        if group.selectedCount == group.itemCount { return L("\(items) · 모두 골라 둠", "\(items) · All selected") }
        return L("\(items) 중 \(CleanupFormat.count(group.selectedCount))개 골라 둠", "\(CleanupFormat.count(group.selectedCount)) of \(items) selected")
    }

    // MARK: Projection

    /// "정리하면 A GB 사용 가능 · 여유 공간 B → A" under the grid (two-pane graft): the spare height carries the disk
    /// numbers, which reconcile with the sidebar footer (정리 가능 is its own segment, so the bar's total is the disk's).
    /// Dropped when the window is too short to hold it.
    @ViewBuilder private func projection(_ store: CleanupStore, index: Int, token: String) -> some View {
        if let usage = model.startupDisk?.usage {
            ViewThatFits(in: .vertical) {
                GlintProjectionPanel(usage: usage, selectedBytes: store.selectedBytes)
                    .glintReveal(index: index, token: token)
                    .padding(.top, GlintTheme.Space.gridGap)
                Color.clear.frame(height: 0)
            }
            .frame(maxHeight: .infinity, alignment: .top)
        } else {
            Spacer(minLength: 0)
        }
    }

    /// "방금 스캔함 · 12초 걸림 · 빈 카테고리 3개" (the header, the empty state and the empty result's bar). A stopped
    /// scan says so instead of reading as a complete one: "스캔을 중지했어요 · 그룹 5개 중 3개 살펴봄".
    static func scanLine(_ store: CleanupStore) -> String {
        if store.scanWasStopped {
            let total = store.groups.count
            let read = total - store.unscannedGroups.count
            return L("스캔을 중지했어요 · 그룹 \(total)개 중 \(read)개 살펴봄", "Scan stopped · \(read) of \(total) groups checked")
        }
        var parts = [L("방금 스캔함", "Just scanned")]
        if let seconds = store.scanDurationSeconds { parts.append(L("\(seconds)초 걸림", "Took \(seconds)s")) }
        if store.emptyCategoryCount > 0 { parts.append(L("빈 카테고리 \(store.emptyCategoryCount)개", "\(store.emptyCategoryCount) empty categories")) }
        return parts.joined(separator: " · ")
    }
}

/// Under the results of a stopped scan: the groups it never reached and the one it was cut off in, by name, with the
/// one way to read them (a new scan; the scanner keeps nothing to resume from).
struct CleanupStoppedNotice: View {
    @Environment(AppModel.self) private var model
    @Environment(\.glintPalette) private var p

    var body: some View {
        let store = model.cleanup
        let missing = store.unscannedGroups.map { store.title(forGroup: $0) }
        let partial = store.groups.filter(store.partlyScannedGroups.contains).map { store.title(forGroup: $0) }
        HStack(alignment: .center, spacing: GlintTheme.Space.m) {
            Image(systemName: "pause.circle.fill")
                .font(GlintTheme.Typography.glyphStatus)
                .foregroundStyle(p.textSecondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.headline(missing: missing))
                    .font(GlintTheme.Typography.body.weight(.semibold))
                    .foregroundStyle(p.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if !partial.isEmpty {
                    Text(L("\(partial.joined(separator: " · "))\(CleanupCopy.josa(partial.last ?? "", "은", "는")) 중간에 멈춰서 일부만 찾았어요", "Scan stopped during \(partial.joined(separator: " · ")). Partial results."))
                        .font(GlintTheme.Typography.callout)
                        .foregroundStyle(p.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: GlintTheme.Space.m)
            Button { store.startScan() } label: {
                Label(L("다시 스캔", "Rescan"), systemImage: "arrow.clockwise")
            }
            .buttonStyle(GlintInlineButtonStyle())
            .fixedSize()
            .accessibilityHint(L("처음부터 다시 찾아요. 아직 아무것도 지우지 않아요.", "Start a new scan without deleting anything."))
        }
        .padding(.horizontal, GlintTheme.Space.panelPadding)
        .padding(.vertical, GlintTheme.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glintPanel()
        .accessibilityElement(children: .contain)
    }

    static func headline(missing: [String]) -> String {
        guard !missing.isEmpty else { return L("스캔을 중지했어요", "Scan stopped") }
        return L("스캔을 중지해서 \(missing.joined(separator: " · "))\(CleanupCopy.josa(missing.last ?? "", "은", "는")) 살펴보지 않았어요", "Scan stopped before checking \(missing.joined(separator: " · "))")
    }
}
