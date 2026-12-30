import GlintCore
import SwiftUI

/// Root of the 잡동사니 (clutter) module's detail column: routes the store's phase to its screen and presents the
/// confirm sheet that every removal goes through (research/design/DESIGN.md §10.3–10.6, §10.10–10.12). The shell
/// draws the module's action bar from `ShellBarState.clutter(_:)` below.
///
/// Motion (§7, §17.6): a phase change is a crossfade of the two screens (Reduce Motion keeps the fade). Movement
/// inside a screen is that screen's own: the results tiles and panels reveal with the stagger, the scanning ring
/// sweeps, the done hero plays the completion sequence, so the router adds no travel of its own.
struct ClutterScreen: View {
    private static func coverage(_ issues: ScanIssues) -> ScanCoverage {
        var value = ScanCoverage()
        value.add(issues)
        return value
    }
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var store = model.clutter
        ZStack(alignment: .topLeading) {
            switch store.phase {
            case .idle: ClutterIdleView().transition(.opacity)
            case .scanning: ClutterScanningView().transition(.opacity)
            case .results:
                ClutterReviewView().safeAreaInset(edge: .top) {
                    if store.suggestBuildExclusion && !store.skipBuildFolders {
                        Button(L("개발 빌드 폴더가 많아요. 제외하고 다시 검사", "Many build folders found. Skip them and rescan")) {
                            store.skipBuildFolders = true
                            store.startScan()
                        }.buttonStyle(.glass)
                    }
                    if let issues = store.result?.issues {
                        let coverage = Self.coverage(issues)
                        CoverageNotice(coverage: coverage)
                    }
                }.transition(.opacity)
            case .removing: ClutterRemovingView().transition(.opacity)
            case .done: ClutterDoneView().transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .animation(.easeOut(duration: GlintTheme.Motion.standard), value: store.phase)
        .sheet(item: $store.pending) { item in
            ClutterConfirmSheet(plan: item.plan, cancel: { store.pending = nil }, confirm: { store.confirmPending() })
        }
        // Another module took the column: a dry run still out (or a plan not yet shown) is dropped, so no sheet
        // opens over that module or greets the user when they come back.
        .onDisappear { store.abandonPlanning() }
        #if DEBUG
        .task {
            // Fake data only: `-GlintClutterCapture <step>` for captures without Accessibility (ClutterCaptureHook.swift).
            guard model.mode == .fake, let step = ClutterCaptureHook.step() else { return }
            await ClutterCaptureHook.run(step, store: store)
        }
        #endif
    }
}

// MARK: - Action bar (DESIGN.md §10.10), drawn by the shell

extension ShellBarState {
    /// The Trash primary answers ⌘⌫, as Finder's 휴지통으로 이동 does (it only opens the confirm sheet).
    static let clutterTrashShortcut = KeyboardShortcut(.delete, modifiers: .command)

    /// The removing bar's count: only what reached the Trash reads "옮김", and what stayed behind is counted apart, as
    /// the done screen counts it ("파일 5개 중 1개 옮김 · 1개 건너뜀"); a skipped file is never announced as moved.
    static func clutterRemovingLead(total: Int, moved: Int, skipped: Int) -> String {
        let lead = L("파일 \(total.formatted())개 중 \(moved.formatted())개 옮김", "Moved \(moved.formatted()) of \(total.formatted()) files")
        return skipped > 0 ? L("\(lead) · \(skipped.formatted())개 건너뜀", "\(lead) · \(skipped.formatted()) skipped") : lead
    }

    /// The removing bar's count for the run in progress: its plan's size, and its item results so far.
    static func clutterRemovingLead(_ store: ClutterStore) -> String {
        clutterRemovingLead(total: store.removingOrder.count, moved: store.movedResults.count,
                            skipped: store.failedResults.count)
    }

    /// Each pill carries its own key (중지 = Esc, 휴지통으로 옮기기 = ⌘⌫, 완료 = Return), enabled state and busy
    /// spinner; the shell draws them. Nothing disables the whole bar: with nothing selected the review's two pills
    /// are off, and a slow dry run spins the primary while 선택 해제 stays live (the store plans the new selection).
    /// While the toolbar search field has the keys, the primary drops ⌘⌫ so the field deletes to the start of the line
    /// (as 앱 does, `isEditingSearch`).
    static func clutter(_ model: AppModel) -> ShellBarState? {
        let store = model.clutter
        switch store.phase {
        case .idle:
            return nil
        case .scanning:
            return ShellBarState(lead: store.progress.map { L("파일 \($0.filesSeen.formatted())개", "\($0.filesSeen.formatted()) files") } ?? L("파일 살펴보는 중", "Checking files"),
                                 tail: store.paused ? L("일시 정지됨", "Paused") : ClutterScanStage.summary(store.progress),
                                 secondary: GlintBarAction(title: L("중지", "Stop"), symbol: "stop.fill", shortcut: .cancelAction) {
                                     store.cancelScan()
                                 }, primary: store.scanPauseAction)
        case .results:
            let count = store.selectedCount
            let parts = ByteCountText.split(store.selectedBytes)
            // A dry run that takes a moment says so on the primary: it keeps its title, and the shell draws the spinner
            // and gives VoiceOver "준비 중" (`isBusy`, presses ignored), as on 정리, 앱 and 성능. A quick one never shows.
            let planning = store.showsPlanning
            return ShellBarState(lead: L("항목 \(count.formatted())개 선택", "\(count.formatted()) items selected"), tail: count > 0 ? L("휴지통으로 옮겨요", "Move to Trash") : L("직접 골라 주세요", "Choose manually"),
                                 secondary: GlintBarAction(title: L("선택 해제", "Deselect"), isEnabled: count > 0) { store.clearSelection() },
                                 primary: GlintBarAction(title: L("휴지통으로 옮기기", "Move to Trash"),
                                                         amount: "\(parts.value) \(parts.unit)", symbol: "trash",
                                                         shortcut: store.isEditingSearch ? nil : clutterTrashShortcut,
                                                         isEnabled: count > 0, isBusy: planning) {
                                     store.requestPlan()
                                 })
        case .removing:
            return ShellBarState(lead: clutterRemovingLead(store), tail: L("휴지통으로 옮기는 중", "Moving to Trash"))
        case .done:
            let parts = ByteCountText.split(store.movedBytes)
            let failed = store.failedResults.count
            return ShellBarState(lead: L("\(parts.value) \(parts.unit) 옮김", "Moved \(parts.value) \(parts.unit)"),
                                 tail: failed > 0 ? L("\(failed.formatted())개 옮기지 못함", "Couldn’t move \(failed.formatted())") : L("모두 휴지통에 있어요", "All in Trash"),
                                 secondary: GlintBarAction(title: L("결과로 돌아가기", "Back to Results")) { store.backToResults() },
                                 primary: GlintBarAction(title: L("완료", "Done"), shortcut: .defaultAction) {
                                     Task {
                                         await model.refreshDisk()
                                         store.startOver()
                                     }
                                 })
        }
    }
}

/// A plan waiting for the confirm sheet (`DisposalPlan` is not Identifiable). `merging`: a done-screen retry, whose
/// results replace the earlier ones in the same report.
struct ClutterPendingPlan: Identifiable {
    let plan: DisposalPlan
    var merging = false
    var id: UUID { plan.runID }
}

/// Copy shared by the clutter screens (one place, so the idle panel, the review header and the sheet agree).
enum ClutterCopy {
    static let safety = L("내 파일이라 자동으로 고르지 않아요", "Personal files are never preselected")

    static func threshold(mb: Int) -> String {
        mb >= 1000 && mb % 1000 == 0 ? "\(mb / 1000) GB" : "\(mb) MB"
    }

    static func months(_ m: Int) -> String { L("\(m)개월", "\(m) months") }

    /// A review tile's caption under its title. `compact` (the 900 pt window's five-tile row): the old-files caption
    /// drops its trailing words, so it shows whole instead of cut.
    static func tileCaption(_ tab: ClutterStore.Tab, largeThresholdMB: Int, oldMonths: Int, compact: Bool) -> String {
        switch tab {
        case .large: L("\(threshold(mb: largeThresholdMB)) 이상", "At least \(threshold(mb: largeThresholdMB))")
        case .old: compact ? L("\(months(oldMonths)) 넘게", "Over \(months(oldMonths))") : L("\(months(oldMonths)) 넘게 안 씀", "Unused for over \(months(oldMonths))")
        case .duplicates: L("회수 가능", "Reclaimable")
        case .similar: L("한 장씩 보관", "Keep one each")
        case .downloads: downloadsPlace
        }
    }

    /// The review header's note when the scan could not read the ignore list.
    static let ignoreListNotice = L("무시 목록을 읽지 못해서 무시한 파일도 목록에 보여요", "Can’t read the Ignore List. Ignored files may appear.")

    /// Why a locked row's checkbox cannot be checked (its tooltip and VoiceOver hint); nil when it is not locked.
    /// `arriving`: an unfinished download its browser may still be writing (or an item inside one).
    static func lockedReason(lastCopy: Bool, cloud: Bool, arriving: Bool = false) -> String? {
        if arriving { return arrivingReason }
        if lastCopy { return lastCopyReason }
        if cloud { return L("iCloud에 동기화되는 파일이라 고를 수 없어요", "Files synced with iCloud cannot be selected") }
        return nil
    }

    static let lastCopyReason = L("그룹마다 하나는 남겨야 해서 고를 수 없어요", "Keep at least one copy per group")

    /// The badge of a duplicate the keeper rule pins, worded the same in every list: "남겨 둘 사본" on the copy that has
    /// to stay (every other copy of its group is selected, so it cannot be), "유지" on a group's oldest copy while it
    /// can still be picked (the copy "복사본 선택" leaves, so only the duplicates list, which has that button, passes
    /// `keeper`). Nil for any other copy.
    static func pinBadge(keeper: Bool, lastCopy: Bool) -> GlintBadgeSpec? {
        if lastCopy { return GlintBadgeSpec(text: L("남겨 둘 사본", "Copy to keep"), symbol: "pin.fill") }
        if keeper { return GlintBadgeSpec(text: L("유지", "Keep"), symbol: "pin.fill") }
        return nil
    }

    /// The shortest detail a compact tile falls back to in the narrowest row: the selection alone, else the count.
    static func tileDetailTiny(_ tab: ClutterStore.Tab, count: Int, copies: Int, selected: Int) -> String {
        if selected > 0 { return L("\(selected.formatted())개 선택", "\(selected.formatted()) selected") }
        guard count > 0 else { return L("없음", "None") }
        return switch tab {
        case .duplicates: L("\(copies.formatted())개", "\(copies.formatted())")
        case .similar: L("\(copies.formatted())장", "\(copies.formatted()) photos")
        default: L("\(count.formatted())개", "\(count.formatted())")
        }
    }

    /// A review tab tile's detail line: how much it lists, then how many of those are selected. `short`: the line a
    /// compact tile falls back to when the full one would be cut (the selection as "N개 중 M개 선택", the duplicates
    /// as their copies only).
    static func tileDetail(_ tab: ClutterStore.Tab, count: Int, copies: Int, selected: Int, short: Bool = false) -> String {
        guard count > 0 else {
            return switch tab {
            case .large, .old: L("찾은 파일 없음", "No files found")
            case .duplicates: L("찾은 중복 없음", "No duplicates found")
            case .similar: L("비슷한 사진 없음", "No similar photos")
            case .downloads: L("받은 항목 없음", "No downloads")
            }
        }
        let base: String = switch tab {
        case .large, .old: L("파일 \(count.formatted())개", "\(count.formatted()) files")
        case .duplicates: short ? L("복사본 \(copies.formatted())개", "\(copies.formatted()) copies") : L("그룹 \(count.formatted())개 · 복사본 \(copies.formatted())개", "\(count.formatted()) groups · \(copies.formatted()) copies")
        case .similar: short ? L("사본 \(copies.formatted())장", "\(copies.formatted()) copies") : L("그룹 \(count.formatted())개 · 사본 \(copies.formatted())장", "\(count.formatted()) groups · \(copies.formatted()) copies")
        case .downloads: L("항목 \(count.formatted())개", "\(count.formatted()) items")
        }
        guard selected > 0 else { return base }
        guard short else { return L("\(base) · \(selected.formatted())개 선택", "\(base) · \(selected.formatted()) selected") }
        let grouped = tab == .duplicates || tab == .similar
        return L("\((grouped ? copies : count).formatted())개 중 \(selected.formatted())개 선택", "\(selected.formatted()) of \((grouped ? copies : count).formatted()) selected")
    }

    static func bytes(_ b: ByteCount) -> String {
        let parts = ByteCountText.split(b)
        return "\(parts.value) \(parts.unit)"
    }

    static func kindTitle(_ kind: ClutterKind) -> String {
        switch kind {
        case .large: L("큰 파일", "Large files")
        case .old: L("오래된 파일", "Old files")
        case .duplicate: L("중복 복사본", "Duplicate copies")
        case .download: L("다운로드", "Downloads")
        case .similarImage: L("유사 이미지", "Similar photos")
        case .incompleteDownload: L("미완료 다운로드", "Incomplete downloads")
        }
    }

    static func kindSymbol(_ kind: ClutterKind) -> String {
        switch kind {
        case .large: "scalemass"
        case .old: "calendar.badge.clock"
        case .duplicate: "doc.on.doc"
        case .download: "arrow.down.circle"
        case .similarImage: "photo.on.rectangle"
        case .incompleteDownload: "arrow.down.circle.dotted"
        }
    }

    /// "~/Downloads/Docker.dmg": the home root shows as ~ (the tail always stays visible, head truncation).
    static func displayPath(_ c: Candidate) -> String {
        switch c.root.kind {
        case .clutter(.home): return "~/" + c.relativeComponents.joined(separator: "/")
        case .clutter(.downloads): return "~/Downloads/" + c.relativeComponents.joined(separator: "/")
        default: return c.path
        }
    }

    // MARK: Downloads

    static let downloadsPlace = "~/Downloads"
    /// The downloads panel's subtitle (and its tab tile's caption says the place).
    static let downloadsSubtitle = L("~/Downloads에 있는 항목", "Items in ~/Downloads")

    /// "12일 전 받음": how long before the scan an item arrived ("오늘 받음" the same day).
    static func received(days: Int) -> String {
        days == 0 ? L("오늘 받음", "Downloaded today") : L("\(days.formatted())일 전 받음", "Downloaded \(days.formatted()) days ago")
    }

    /// An age chip's title (items that arrived at least that long ago).
    static func ageChip(_ age: ClutterStore.DownloadAge) -> String {
        switch age {
        case .week: L("1주", "1 week")
        case .month: L("1달", "1 month")
        case .halfYear: L("6달", "6 months")
        case .year: L("1년", "1 year")
        }
    }

    /// The chip's VoiceOver label: what it filters to.
    static func ageChipLabel(_ age: ClutterStore.DownloadAge) -> String { L("\(ageChip(age)) 넘게 지난 항목", "Older than \(ageChip(age))") }

    static func orderTitle(_ order: ClutterStore.DownloadOrder) -> String {
        switch order {
        case .largest: L("크기순", "By size")
        case .oldest: L("오래된 순", "Oldest first")
        }
    }

    /// Folders Finder shows as one file (apps, installers, documents saved as bundles).
    static let packageExtensions: Set<String> = ["app", "pkg", "mpkg", "bundle", "framework", "plugin", "rtfd",
                                                 "pages", "numbers", "key", "xcarchive", "photoslibrary"]

    /// A folder or package row's badge (it is listed as one item, its size the sum of what is inside).
    static func folderBadge(_ file: ClutterFile) -> GlintBadgeSpec? {
        guard ClutterStore.isFolder(file) else { return nil }
        let ext = (file.candidate.name as NSString).pathExtension.lowercased()
        return !packageExtensions.contains(ext) ? GlintBadgeSpec(text: L("폴더", "Folder"), symbol: "folder") : GlintBadgeSpec(text: L("패키지", "Package"), symbol: "shippingbox")
    }

    /// Already inside a Trash: removing it is permanent (the confirm sheet says so), so the row says where it is.
    static func isInTrash(_ c: Candidate) -> Bool {
        c.mustRemovePermanently || c.relativeComponents.first == ".Trash" || c.path.contains("/.Trashes/")
    }

    static func date(_ d: Date) -> String {
        d.formatted(.dateTime.year().month(.defaultDigits).day().locale(GlintLanguage.locale))
    }

    /// The idle "지난 잡동사니 스캔" fact line, in 점검's and 정리's order: what was found, when, how many files.
    static func lastScanFacts(_ last: ModuleScanSummary) -> String {
        L("찾음 · \(date(last.finishedAt)) · 파일 \(last.itemCount.formatted())개", "Found · \(date(last.finishedAt)) · \(last.itemCount.formatted()) files")
    }

    /// 이/가, 과/와, 을/를: picked by the last syllable's final consonant (Latin text counts as vowel-final). The same
    /// rule as `CleanupCopy.josa`; kept here until the design system has one shared copy helper (requested), so this
    /// module does not reach into 정리's code.
    static func josa(_ word: String, _ withFinal: String, _ withoutFinal: String) -> String {
        guard let last = word.unicodeScalars.last, (0xAC00...0xD7A3).contains(last.value) else { return withoutFinal }
        return (last.value - 0xAC00) % 28 == 0 ? withoutFinal : withFinal
    }

    /// The search-miss title: the query as typed (trimmed) with the particle that fits it, as 정리's review says it.
    static func searchMissTitle(_ query: String) -> String {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return L("‘\(q)’\(josa(q, "과", "와")) 맞는 파일이 없어요", "No matches for “\(q)”")
    }

    /// Plain-language reason for an item that stayed where it was. `canRetry`: the row offers "다시 시도" beside it,
    /// so the reason points there instead of asking for a new scan.
    static func reason(_ r: DisposalItemResult, canRetry: Bool = false) -> String {
        switch r.failure {
        case .refused(let refusal)?:
            switch refusal {
            case .busy: return L("다른 앱이 쓰고 있어서 건너뛰었어요", "Skipped because another app is using it")
            case .ownerRunning(let app): return L("\(app)이(가) 쓰고 있어서 건너뛰었어요", "Skipped because \(app) is using it")
            case .vanished: return L("이미 없어진 파일이에요", "File no longer exists")
            case .changed("retainedCopy"): return L("보관할 파일을 확인할 수 없어 건너뛰었어요. 다시 검사해 주세요.", "Kept file unavailable or changed. Scan again.")
            case .changed: return L("스캔한 뒤에 바뀌어서 건너뛰었어요", "Skipped because it changed after scanning")
            case .ignoredByUser, .containsIgnored: return L("무시 목록에 있어서 건너뛰었어요", "Skipped because it is ignored")
            case .cloudSynced: return L("iCloud에 동기화되는 파일이라 건너뛰었어요", "Skipped because it syncs with iCloud")
            case .planExpired:
                return canRetry ? L("검토한 지 오래되어 건너뛰었어요. 다시 시도하면 지금 상태로 다시 확인해요", "Review expired. Retry to recheck the current state.")
                                : L("검토한 지 오래되어 건너뛰었어요. 다시 스캔해 주세요", "Review expired. Scan again.")
            default: return L("안전 검사를 통과하지 못해 건너뛰었어요", "Skipped because it failed safety checks")
            }
        case .partial(let remaining, _, _)?:
            return L("일부만 옮겼어요 · 항목 \(remaining)개 남음", "Partly moved · \(remaining) items left")
        case .error?:
            return L("옮기는 중에 오류가 났어요", "An error occurred while moving files")
        case nil:
            return r.outcome == .skipped ? L("건너뛰었어요", "Skipped") : L("옮기지 못했어요", "Couldn’t move")
        }
    }
}
