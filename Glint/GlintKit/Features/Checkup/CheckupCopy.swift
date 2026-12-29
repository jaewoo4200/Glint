import Foundation
import GlintCore

/// Korean copy of 점검 (DESIGN.md §12.1): area names and symbols, tile detail lines, bar and fact lines.
/// Numbers come from `CheckupStore`; this file only words them.
extension CheckupStore.Area {
    /// An area that spans several 정리 groups is named after all of them, so it never shares a name with one of them:
    /// 정리 shows "시스템 정크" and "Xcode 정크", "휴지통" and "메일 · 기기 백업" as separate groups with their own numbers,
    /// and one name on two screens must mean one number (§12.2). 개발자 캐시 is exactly 정리's group of that name.
    var title: String {
        switch self {
        case .systemJunk: L("시스템 · Xcode 정크", "System · Xcode junk")
        case .devCaches: L("개발자 캐시", "Developer caches")
        case .trash: L("휴지통 · 메일 · 백업", "Trash · Mail · Backups")
        case .clutter: L("잡동사니", "Clutter")
        case .applications: L("앱 잔여 파일", "App leftovers")
        case .performance: L("성능", "Performance")
        }
    }

    /// Same rule as the titles: 개발자 캐시 takes 정리's symbol for that group (`terminal`); the two combined areas take
    /// symbols no single 정리 group uses (정리: internaldrive, hammer, terminal, trash, paperclip).
    var symbol: String {
        switch self {
        case .systemJunk: "laptopcomputer"
        case .devCaches: "terminal"
        case .trash: "trash.square"
        case .clutter: "tray.full"
        case .applications: "square.grid.2x2"
        case .performance: "gauge.with.dots.needle.67percent"
        }
    }

    /// What the idle screen says the stage looks at: the scan's real scope (DESIGN.md §12.2, the copy never promises
    /// an area the scan does not visit).
    var scopeDetail: String {
        switch self {
        case .systemJunk: L("캐시 · 로그 · 깨진 환경설정 · DerivedData", "Caches · Logs · Broken preferences · DerivedData")
        case .devCaches: L("Homebrew · npm · pip 등 다시 생성되는 파일", "Regenerable files from Homebrew, npm, pip and more")
        case .trash: L("휴지통 · 메일 첨부 · 기기 백업", "Trash · Mail attachments · Device backups")
        case .clutter: L("큰 파일 · 오래된 파일 · 중복 · 직접 골라요", "Large · Old · Duplicates · Choose manually")
        case .applications: L("앱 목록 · 잔여 파일 · 설치 파일", "Apps · Leftovers · Installers")
        case .performance: L("유지관리 · 로그인 항목 · 무거운 프로세스", "Maintenance · Login items · Heavy processes")
        }
    }

    /// Scanning screen title while this stage runs: one 28 pt line in the 400 pt column beside the ring, so it names
    /// the stage's main part (the stage list under it carries the full area name).
    var scanTitle: String {
        switch self {
        case .systemJunk: L("시스템 정크를 살펴보는 중", "Checking system junk")
        case .devCaches: L("개발자 캐시를 살펴보는 중", "Checking developer caches")
        case .trash: L("휴지통과 메일 첨부를 살펴보는 중", "Checking Trash and attachments")
        case .clutter: L("큰 파일과 중복을 살펴보는 중", "Checking large files and duplicates")
        case .applications: L("앱과 잔여 파일을 살펴보는 중", "Checking apps and leftovers")
        case .performance: L("성능을 살펴보는 중", "Checking performance")
        }
    }
}

enum CheckupCopy {
    /// "31.0 GB" (one formatter for every 점검 number, the same split the numerals use).
    static func bytes(_ value: ByteCount) -> String {
        let parts = ByteCountText.split(value)
        return "\(parts.value) \(parts.unit)"
    }

    /// Free space in the sidebar footer's own format (ByteCountText.gigabytes over bytes / 1e9), so the done screen and
    /// the footer show the same number in the same spelling.
    static func diskGB(_ value: ByteCount) -> String { ByteCountText.gigabytes(Double(value) / 1_000_000_000) }

    /// Korean whatever the system language, like 정리's CleanupFormat.
    private static let korean = GlintLanguage.locale

    static func count(_ n: Int) -> String { n.formatted(.number.locale(korean)) }

    /// "2026. 10. 21." (DESIGN.md §12.1 date style, the one 정리, 앱 and 잡동사니 print).
    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.year().month(.defaultDigits).day().locale(korean))
    }

    /// "2026. 10. 21. 오후 9:42": the §12.1 date, then the time.
    static func dateTime(_ date: Date) -> String {
        "\(Self.date(date)) \(date.formatted(.dateTime.hour().minute().locale(korean)))"
    }

    /// "2시간 전", "어제".
    static func relative(_ date: Date) -> String {
        date.formatted(.relative(presentation: .named).locale(korean))
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(1, Int(seconds.rounded()))
        return s < 60 ? L("\(s)초", "\(s)s") : (s % 60 == 0 ? L("\(s / 60)분", "\(s / 60) min") : L("\(s / 60)분 \(s % 60)초", "\(s / 60)m \(s % 60)s"))
    }

    static func remaining(_ seconds: Int?) -> String {
        guard let seconds else { return L("남은 시간 계산 중", "Estimating time left") }
        return seconds < 90 ? L("약 \(seconds)초 남음", "About \(seconds)s left") : L("약 \(Int((Double(seconds) / 60).rounded()))분 남음", "About \(Int((Double(seconds) / 60).rounded())) min left")
    }

    /// "~/Library/Caches/…": the home folder shortened (any /Users/<name> prefix, so the fake world reads the same).
    static func path(_ path: String?) -> String {
        guard let path, !path.isEmpty else { return " " }
        let home = NSHomeDirectory()
        if path == home || path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        if parts.count > 2, parts[0].isEmpty, parts[1] == "Users" {
            return "~" + (parts.count > 3 ? "/" + parts[3...].joined(separator: "/") : "")
        }
        return path
    }

    /// A path and its shorter forms, longest first: whole folders after the first component ("~" or the root) give
    /// way to "…" one at a time, so a cut never lands inside a name. "~/A/B/C/f" -> "~/…/B/C/f", "~/…/C/f", "~/…/f".
    static func pathForms(_ path: String) -> [String] {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard parts.count > 2 else { return [path] }
        return [path] + stride(from: parts.count - 2, through: 1, by: -1).map { keep in
            parts[0] + "/…/" + parts.suffix(keep).joined(separator: "/")
        }
    }

    /// "시스템 · Xcode 정크, 개발자 캐시, 휴지통 · 메일 · 백업, 잡동사니": every stage the scan runs, in order.
    static var scopeList: String { CheckupStore.Area.allCases.map(\.title).joined(separator: ", ") }

    /// VoiceOver hint of the hero: the same scope the screen lists.
    static var heroHint: String { L("\(scopeList) 영역을 살펴봐요. 지우기 전에 확인을 받아요.", "Check \(scopeList). You confirm before removal.") }

    /// The disposal 점검 waits for (`CheckupStore.runningModule`), as the subject of "…가 끝나면".
    static func runningWork(_ module: Module) -> String {
        switch module {
        case .clutter: L("잡동사니 옮기기", "Move clutter")
        case .applications: L("앱 정리", "App cleanup")
        case .performance: L("성능 작업", "Performance tasks")
        default: L("정리", "Cleanup")
        }
    }

    /// "정리가 끝나면 다시 스캔할 수 있어요": why a control that would drive the module stores waits.
    static func waitsFor(_ module: Module, then action: String) -> String {
        L("\(runningWork(module))가 끝나면 \(action) 수 있어요", "You can \(action) after \(runningWork(module)) finishes")
    }

    /// "잡동사니 옮기기를 기다리는 중": a stage waiting for a disposal started on that module's screen
    /// (`CheckupStore.waitingFor`). One 28 pt line in the column beside the scanning ring, and the bars' summary.
    static func waiting(for module: Module) -> String { L("\(runningWork(module))를 기다리는 중", "Waiting for \(runningWork(module))") }

    /// Spoken when a scan or a run finishes while the screen is up (VoiceOver users cannot see the phase change).
    static func resultsAnnouncement(runnable: ByteCount, stopped: Bool = false, itemCount: Int = 0) -> String {
        let lead = stopped ? L("스캔을 멈췄어요.", "Scan stopped.") : L("스캔이 끝났어요.", "Scan complete.")
        if runnable > 0 { return L("\(lead) \(bytes(runnable)) 정리할 수 있어요.", "\(lead) \(bytes(runnable)) can be cleaned.") }
        return itemCount > 0 ? L("\(lead) \(count(itemCount))개 작업을 실행할 수 있어요.", "\(lead) \(count(itemCount)) tasks available.") : L("\(lead) 실행할 항목이 없어요.", "\(lead) Nothing to run.")
    }

    static func doneAnnouncement(cleaned: ByteCount, skipped: Int, itemCount: Int = 0) -> String {
        let amount = cleaned > 0 ? L("\(bytes(cleaned)) 정리했어요.", "Cleaned \(bytes(cleaned)).") : L("\(count(itemCount))개 작업을 완료했어요.", "Completed \(count(itemCount)) tasks.")
        let base = L("점검을 마쳤어요. \(amount)", "Checkup complete. \(amount)")
        return skipped > 0 ? base + L(" \(count(skipped))개는 건너뛰었어요.", " Skipped \(count(skipped)).") : base
    }

    static func scannedLine(finishedAt: Date?, duration: TimeInterval?, now: Date = Date()) -> String {
        guard let finishedAt else { return L("스캔을 멈췄어요", "Scan stopped") }
        let ago = now.timeIntervalSince(finishedAt)
        let when = ago < 60 ? L("방금 스캔함", "Just scanned") : L("\(relative(finishedAt)) 스캔함", "Scanned \(relative(finishedAt))")
        guard let duration else { return when }
        return L("\(when) · \(Self.duration(duration)) 걸림", "\(when) · \(Self.duration(duration)) elapsed")
    }
}

extension CheckupStore {
    /// The one-line detail of a tile: counts from the module rows, plus the safety phrase the area needs.
    func detailLine(_ area: Area) -> String {
        switch state(of: area) {
        case .stopped: return L("스캔을 멈춰서 일부만 찾았어요", "Scan stopped. Results are partial.")
        case .failed: return L("이번에는 살펴보지 못했어요", "Couldn’t check this time")
        case .waiting, .scanning: return L("찾는 중", "Scanning")
        case .clean, .found: break
        }
        let rows = categoryRows(area)
        func picked(_ row: CleanupStore.CategoryRow) -> Int {
            isIncluded(area) ? row.selectedCount : (row.result?.items.filter(\.isSmartSelected).count ?? 0)
        }
        func sum(_ ids: Set<String>) -> Int { rows.filter { ids.contains($0.id) }.reduce(0) { $0 + picked($1) } }
        switch area {
        case .systemJunk:
            let developer = rows.filter { $0.group == GlintJunkCatalog.Group.developer }.reduce(0) { $0 + picked($1) }
            let parts = [(L("캐시", "Caches"), sum(["userCaches", "savedState", "httpStorages"])), (L("로그", "Logs"), sum(["userLogs"])),
                         (L("환경설정", "Preferences"), sum(["brokenPreferences", "brokenLaunchAgents", GlintJunkCatalog.brokenLoginItemsID])),
                         ("Xcode", developer)]
                .filter { $0.1 > 0 }.prefix(3).map { L("\($0.0) \(CheckupCopy.count($0.1))개", "\($0.0) \(CheckupCopy.count($0.1))") }
            return parts.isEmpty ? L("고를 만한 항목이 없어요", "Nothing to select") : parts.joined(separator: " · ")
        case .devCaches:
            let used = rows.filter { picked($0) > 0 }.sorted { ($0.result?.smartSelectedBytes ?? 0) > ($1.result?.smartSelectedBytes ?? 0) }
            guard let top = used.first else { return L("고를 만한 캐시가 없어요", "No eligible caches") }
            let name = categoryTitle(top.id)
            return used.count > 1 ? L("\(name) 외 \(used.count - 1)개 · 다시 생성되는 파일", "\(name) and \(used.count - 1) more · Regenerable files") : L("\(name) · 다시 생성되는 파일", "\(name) · Regenerable files")
        case .trash:
            var parts: [String] = []
            let mail = sum(["mailDownloads"]), backups = sum(["iosBackups"])
            let trashRows = rows.filter { $0.group == GlintJunkCatalog.Group.trash }
            let trashPicked = trashRows.reduce(0) { $0 + picked($1) }
            if mail > 0 { parts.append(L("메일 첨부 \(CheckupCopy.count(mail))개", "\(CheckupCopy.count(mail)) mail attachments")) }
            if backups > 0 { parts.append(L("기기 백업 \(CheckupCopy.count(backups))개", "\(CheckupCopy.count(backups)) device backups")) }
            if trashPicked > 0 {
                parts.append(L("휴지통 \(CheckupCopy.count(trashPicked))개", "\(CheckupCopy.count(trashPicked)) Trash items"))
            } else if trashRows.contains(where: { !($0.result?.items.isEmpty ?? true) }) {
                parts.append(L("휴지통은 직접 골라요", "Select Trash manually"))
            }
            return parts.isEmpty ? L("비울 항목이 없어요", "Nothing to empty") : parts.joined(separator: " · ")
        case .applications:
            return L("잔여 파일 \(CheckupCopy.count(count(area)))개 · 앱 삭제는 앱에서 검토해요", "\(CheckupCopy.count(count(area))) leftovers · Review uninstalls in Apps")
        case .performance:
            return isIncluded(area) ? L("직접 고른 작업 \(count(area))개 · 공간 회수는 성능에서 실행해요", "\(count(area)) selected tasks · Recover space in Performance") : L("살펴볼 항목 \(count(area))개 · 자동 선택 안 함", "\(count(area)) to review · Nothing preselected")
        case .clutter:
            if isIncluded(.clutter) {
                return count(.clutter) > 0 ? L("고른 파일 \(CheckupCopy.count(count(.clutter)))개 · 휴지통으로 옮겨요", "\(CheckupCopy.count(count(.clutter))) selected files · Move to Trash") : L("아직 고른 파일이 없어요", "No files selected yet")
            }
            return L("파일 \(CheckupCopy.count(count(.clutter)))개 · 자동 선택 안 함", "\(CheckupCopy.count(count(.clutter))) files · No automatic selection")
        }
    }

    /// What the results panel footer says can and cannot be undone, matching what the run did (§12.2): caches and
    /// logs removed for good are rebuilt by their apps; a Trash the run emptied is gone for good and is named as such.
    func undoExplanation(_ report: Report) -> String {
        let permanent = report.areas.reduce(0) { $0 + $1.permanentCount }
        let trashed = report.areas.reduce(0) { $0 + $1.trashedCount }
        let emptied = min(report.emptiedTrashCount, permanent)
        var lines: [String] = []
        if permanent > emptied { lines.append(L("캐시와 로그는 바로 지웠고, 앱이 필요할 때 다시 만들어요.", "Caches and logs were permanently removed. Apps recreate them when needed.")) }
        if emptied > 0 { lines.append(L("휴지통을 비워서 그 안의 \(CheckupCopy.count(emptied))개는 영구히 지웠어요.", "Emptying Trash permanently deleted \(CheckupCopy.count(emptied)) items.")) }
        if permanent > 0 { lines.append(L("바로 지운 항목은 되돌릴 수 없어요.", "Permanent deletions cannot be undone.")) }
        if trashed > 0 { lines.append(L("휴지통으로 옮긴 \(CheckupCopy.count(trashed))개는 휴지통에서 되돌릴 수 있어요.", "Restore the \(CheckupCopy.count(trashed)) moved items from Trash.")) }
        if report.skippedCount > 0 { lines.append(L("건너뛴 항목은 그대로 두었어요.", "Skipped items were left in place.")) }
        if report.performance != nil { lines.append(L("성능 작업의 상세 결과와 재시도는 성능에서 확인해요.", "See Performance for details and retries.")) }
        return lines.joined(separator: " ")
    }

    func failureReason(_ item: Report.FailedItem) -> String {
        guard item.canRetry else { return L("보호된 항목이라 건드리지 않았어요", "Protected items were left untouched") }
        if item.outcome == .skipped, item.failure == nil { return L("건너뛰었어요", "Skipped") }
        return CleanupCopy.failureText(DisposalItemResult(id: item.id, origin: .diskMap, path: item.path, method: .removePermanently,
                                                          outcome: item.outcome, freedBytes: 0, failure: item.failure))
    }
}
