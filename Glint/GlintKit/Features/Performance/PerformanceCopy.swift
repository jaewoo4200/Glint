// GlintFeatures · PerformanceCopy: every string of the 성능 screens in one place, so the review, the bar, the sheet
// and the done screen say the same thing (research/design/DESIGN.md §12.1: 해요체, plain, no exclamation).
import Foundation
import GlintCore

enum PerformanceCopy {
    // MARK: Module

    static let eyebrow = L("성능", "Performance")
    static let safety = L("확인하기 전에는 아무것도 바꾸지 않아요", "Nothing changes before confirmation")
    static let noPreselection = L("미리 고른 항목은 없어요. 바꿀 것만 직접 골라 주세요.", "Nothing preselected. Choose what to change.")
    /// A whole task or a system-scope row while the privileged helper is not registered (the row links to 설정 › 일반).
    static let needsHelper = L("관리자 헬퍼 필요 · 설정에서 등록", "Register the admin helper in Settings")
    static let needsHelperBadge = L("관리자 헬퍼 필요", "Admin helper required")
    static let viaHelperBadge = L("관리자 헬퍼", "Admin helper")
    static let openSettings = L("시스템 설정에서 관리", "Manage in System Settings")
    static let settingsPath = L("시스템 설정 › 일반 › 로그인 항목 및 확장 프로그램", "System Settings › General › Login Items & Extensions")
    /// The System Settings glyph of the module: every "open System Settings' login items" action (toolbar, done panel)
    /// and the review rows' "시스템 설정" badge. Not "gearshape": that is the shell's 설정 right beside the toolbar actions.
    static let settingsSymbol = "person.badge.key"

    // MARK: Numbers

    static func count(_ n: Int) -> String { n.formatted() }

    static func bytes(_ b: ByteCount) -> String {
        let parts = ByteCountText.split(b)
        return "\(parts.value) \(parts.unit)"
    }

    /// "3초", "1분 5초".
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(Int(seconds.rounded()), 1)
        return clock(s)
    }

    private static func clock(_ s: Int) -> String {
        s < 60 ? L("\(s)초", "\(s)s") : (s % 60 == 0 ? L("\(s / 60)분", "\(s / 60) min") : L("\(s / 60)분 \(s % 60)초", "\(s / 60)m \(s % 60)s"))
    }

    // MARK: Dates

    private static let korean = GlintLanguage.locale

    /// "2026. 10. 21. 오전 9:30" (DESIGN.md §12.1).
    static func dateTime(_ d: Date) -> String {
        d.formatted(.dateTime.year().month(.defaultDigits).day().hour().minute().locale(korean))
    }

    /// "10. 21. 오전 9:30": the §12.1 date without its year, for dates that are recent by nature: a local snapshot's
    /// (the row shows its age beside it) and this session's last scan in a narrow panel. The year would only cost the
    /// time its room in the 900 pt window's columns.
    static func shortDateTime(_ d: Date) -> String {
        d.formatted(.dateTime.month(.defaultDigits).day().hour().minute().locale(korean))
    }

    /// "6일 전", "어제".
    static func relative(_ d: Date, now: Date = Date()) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = korean
        f.unitsStyle = .full
        f.dateTimeStyle = .named
        return f.localizedString(for: d, relativeTo: max(now, d))
    }

    /// Snapshot row title: its date ("10. 21. 오전 9:30"), else the raw tmutil date ("2026-10-21-093012").
    static func snapshotTitle(_ s: LocalSnapshot) -> String {
        s.takenAt.map(shortDateTime) ?? s.id
    }

    /// A snapshot named by a plan step or refusal ("localSnapshots.2026-10-21-093012" or the bare date).
    static func snapshotTitle(date raw: String) -> String {
        let date = raw.hasPrefix("localSnapshots.") ? String(raw.dropFirst("localSnapshots.".count)) : raw
        return LocalSnapshot.date(fromSnapshotDate: date).map(shortDateTime) ?? date
    }

    /// The running step line: a snapshot by its date ("스냅샷 10. 21. 오전 9:30"), a login item by its name.
    static func stepName(_ s: String) -> String {
        s.hasPrefix("localSnapshots.") || s.contains(".TimeMachine.") ? L("스냅샷 ", "Snapshot ") + snapshotTitle(date: s) : s
    }

    // MARK: Paths

    /// Shows the home folder as ~ (the tail always stays visible, head truncation).
    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        if let range = path.range(of: #"^/Users/[^/]+"#, options: .regularExpression) {
            return "~" + path[range.upperBound...]
        }
        return path
    }

    /// Second line of a row (two-line rule): the launchd label when the row shows an app name, else the program or
    /// plist path.
    static func detailLine(_ item: LoginItem) -> String {
        if item.name != item.label, item.kind != .classicLoginItem { return item.label }
        if let program = item.program { return tilde(program) }
        if let plist = item.plistURL { return tilde(plist.path(percentEncoded: false)) }
        return item.kind == .classicLoginItem ? L("가리키는 앱이 없어요", "Missing app") : item.label
    }

    /// Hover text with everything the row knows.
    static func help(_ item: LoginItem) -> String {
        var lines = [item.label]
        if let program = item.program { lines.append(L("프로그램: \(tilde(program))", "Program · \(tilde(program))")) }
        if let plist = item.plistURL { lines.append(L("설정 파일: \(tilde(plist.path(percentEncoded: false)))", "Configuration · \(tilde(plist.path(percentEncoded: false)))")) }
        return lines.joined(separator: "\n")
    }

    // MARK: Scan stages

    static func stageTitle(_ stage: PerformanceStore.Stage) -> String {
        switch stage {
        case .maintenance: L("유지관리 작업", "Maintenance")
        case .loginItems: L("로그인 · 백그라운드 항목", "Login and background items")
        case .processes: L("무거운 프로세스", "Heavy processes")
        }
    }

    static func stageState(_ stage: PerformanceStore.Stage, _ state: PerformanceStore.StageState?) -> GlintStageState {
        switch (stage, state ?? .waiting) {
        case (_, .waiting), (_, .failed): .waiting
        case (.maintenance, .active): .active(L("작업 \(MaintenanceTaskID.allCases.count)가지", "\(MaintenanceTaskID.allCases.count) tasks"))
        case (.loginItems, .active): .active(L("종류 \(LoginItemKind.allCases.count)가지", "\(LoginItemKind.allCases.count) kinds"))
        case (.processes, .active): .active(L("CPU · 메모리", "CPU · Memory"))
        case (.maintenance, .done(let n)): .done(L("고를 수 있는 작업 \(count(n))개", "\(count(n)) available tasks"))
        case (.loginItems, .done(let n)): .done(L("항목 \(count(n))개", "\(count(n)) items"))
        case (.processes, .done(let n)): .done(n == 0 ? L("없음", "None") : L("무거운 항목 \(count(n))개", "\(count(n)) heavy items"))
        }
    }

    /// The stage row's verb while it runs: the process stage measures (two readings a moment apart), it does not search.
    static func stageActiveWord(_ stage: PerformanceStore.Stage) -> String {
        stage == .processes ? L("재는 중", "Measuring") : L("찾는 중", "Scanning")
    }

    static func scanTitle(_ store: PerformanceStore) -> String {
        if store.stageStates[.maintenance] == .active { return L("유지관리 작업을 살펴보는 중", "Checking maintenance tasks") }
        if store.stageStates[.loginItems] == .active { return L("로그인 항목을 살펴보는 중", "Checking login items") }
        if store.stageStates[.processes] == .active { return L("무거운 프로세스를 재는 중", "Measuring resource usage") }
        return store.finishedStageCount == PerformanceStore.Stage.allCases.count ? L("다 찾았어요", "Scan complete") : L("살펴볼 준비를 하는 중", "Preparing scan")
    }

    // MARK: Idle

    /// The idle screen's scope cell of a scan stage (one per arc of the hero's ring).
    static func idleScope(_ stage: PerformanceStore.Stage) -> (symbol: String, title: String, detail: String) {
        switch stage {
        case .maintenance: ("wrench.and.screwdriver", L("유지관리 작업", "Maintenance"), L("정리 가능 공간 · 로컬 스냅샷\nDNS 캐시 · Spotlight 색인", "Purgeable space · Local snapshots\nDNS cache · Spotlight index"))
        case .loginItems: ("power", L("로그인 항목", "Login items"), L("LaunchAgents · 앱 백그라운드 항목\n로그인할 때 여는 항목", "LaunchAgents · Background items\nOpen at login"))
        case .processes: ("cpu", L("무거운 프로세스", "Heavy processes"), "\(processesRule)\n\(processesMeasure)")
        }
    }

    /// The idle limits panel's first row, by the helper as it is now.
    static func limitsAdminRow(_ helper: HelperStatus) -> (title: String, detail: String) {
        switch helper {
        case .enabled:
            (L("관리자 작업은 확인한 다음에만", "Admin actions require confirmation"), L("DNS 캐시, Spotlight 색인, /Library의 시스템 항목은 확인 창을 거친 다음 관리자 헬퍼로 바꿔요.", "DNS, Spotlight and /Library changes require confirmation and the admin helper."))
        case .notRegistered:
            (L("관리자 작업은 헬퍼가 필요해요", "Admin actions require a helper"), L("설정 › 일반에서 등록하면 DNS 캐시, Spotlight 색인, /Library의 시스템 항목도 바꿀 수 있어요.", "Register in Settings › General to manage DNS cache, Spotlight and /Library items."))
        case .requiresApproval:
            (L("관리자 헬퍼 승인을 기다려요", "Waiting for admin helper approval"), L("시스템 설정에서 허용하면 DNS 캐시, Spotlight 색인, /Library의 시스템 항목도 바꿀 수 있어요.", "Allow in System Settings to manage DNS cache, Spotlight and /Library items."))
        case .unavailable:
            (L("관리자 작업은 보기만 해요", "Admin actions are view-only"), L("이 Glint에는 관리자 헬퍼가 없어서 DNS 캐시, Spotlight 색인, /Library의 시스템 항목은 바꾸지 않아요.", "This build lacks the admin helper, so DNS, Spotlight and /Library items stay unchanged."))
        }
    }

    // MARK: Maintenance

    static func taskTitle(_ id: MaintenanceTaskID) -> String {
        switch id {
        case .purgeableSpace: L("정리 가능 공간", "Purgeable space")
        case .localSnapshots: L("Time Machine 로컬 스냅샷", "Time Machine local snapshots")
        case .flushDNSCache: L("DNS 캐시 비우기", "Flush DNS cache")
        case .reindexSpotlight: L("Spotlight 색인 다시 만들기", "Rebuild Spotlight index")
        }
    }

    static func taskDetail(_ id: MaintenanceTaskID) -> String {
        switch id {
        case .purgeableSpace: L("macOS가 스스로 비울 수 있는 공간", "Space macOS can reclaim")
        case .localSnapshots: L("백업 데이터라 미리 고르지 않아요", "Backups are never preselected")
        case .flushDNSCache: L("웹 주소가 엉뚱한 곳으로 갈 때 도움이 돼요", "May help with incorrect DNS results")
        case .reindexSpotlight: L("검색 결과가 빠지거나 낡았을 때 도움이 돼요", "May help with missing or outdated search results")
        }
    }

    static func taskSymbol(_ id: MaintenanceTaskID) -> String {
        switch id {
        case .purgeableSpace: "internaldrive"
        case .localSnapshots: "clock.arrow.circlepath"
        case .flushDNSCache: "network"
        case .reindexSpotlight: "magnifyingglass"
        }
    }

    /// The "모두 선택" row's VoiceOver label: the visible words first (Voice Control's "모두 선택 클릭" matches it,
    /// WCAG 2.5.3), then what they cover.
    static func selectAllSnapshotsLabel(_ n: Int) -> String { L("로컬 스냅샷 모두 선택, \(count(n))개", "Select all \(count(n)) local snapshots") }

    /// The purgeable row's note: what checking it asks of macOS, or that this macOS only reports it.
    static func purgeableNote(_ tail: PerformanceStore.TaskTail) -> String {
        tail == .reportOnly ? L("공간이 모자라면 macOS가 알아서 비워요. 이 macOS에서는 보기만 해요.", "macOS reclaims space as needed. View-only on this version.")
            : L("고르면 macOS가 스냅샷·캐시를 지워 이만큼 비워요. 추정치예요.", "Estimated space macOS can reclaim by removing snapshots and caches.")
    }

    /// What a whole task's row says instead of a checkbox it cannot have; nil when it can be checked. The helper's
    /// tail follows the helper as it is now (`helperTail`).
    static func taskTail(_ tail: PerformanceStore.TaskTail, helper: HelperStatus = .notRegistered) -> String? {
        switch tail {
        case .selectable: nil
        case .needsHelper: helperTail(helper).text
        case .reportOnly: L("이 macOS에서는 보기만", "View-only on this macOS")
        case .nothingToDo: L("없음", "None")
        case .failed: L("읽지 못했어요", "Unreadable")
        }
    }

    /// What an admin-only row says while the helper cannot do it, by the helper's live status: a link into 설정 to
    /// register it, a link into System Settings to allow it, or a plain fact when this build has no helper at all
    /// (nothing to press). `enabled` here means the helper was switched on after the scan: the rows come from the scan.
    enum HelperTailAction: Equatable { case openSettings, openApproval, badge }

    static func helperTail(_ status: HelperStatus) -> (text: String, symbol: String, action: HelperTailAction, hint: String) {
        switch status {
        case .notRegistered:
            (needsHelper, "lock.shield", .openSettings, L("설정 › 일반의 관리자 작업을 열어요", "Open admin actions in Settings › General"))
        case .requiresApproval:
            (L("승인 필요 · 시스템 설정에서 허용", "Approve in System Settings"), "lock.shield", .openApproval, L("시스템 설정의 로그인 항목을 열어 관리자 헬퍼를 허용해요", "Open Login Items in System Settings to approve the helper"))
        case .unavailable:
            (L("이 Glint에서는 쓸 수 없음", "Unavailable in this build"), "lock.shield", .badge, L("이 Glint에는 관리자 헬퍼가 들어 있지 않아요", "This build has no admin helper"))
        case .enabled:
            (L("헬퍼 켜짐 · 다시 스캔해 주세요", "Helper enabled · Scan again"), "arrow.clockwise", .badge, L("관리자 헬퍼가 켜졌어요. 다시 스캔하면 고를 수 있어요", "Helper enabled. Scan again to select."))
        }
    }

    /// The done screen's next-steps entry of the admin tasks this run could not do, by the helper's live status.
    static func adminEntryTitle(_ status: HelperStatus) -> String {
        switch status {
        case .notRegistered: L("관리자 헬퍼가 필요한 작업", "Requires admin helper")
        case .requiresApproval: L("헬퍼 승인을 기다리는 작업", "Pending helper approval")
        case .unavailable: L("이 Glint에서는 할 수 없는 작업", "Unavailable in this build")
        case .enabled: L("다시 스캔하면 할 수 있는 작업", "Available after rescanning")
        }
    }

    /// Why admin-only work cannot run, by the helper's live status (hover text, the done screen's next steps).
    static func helperReason(_ status: HelperStatus) -> String {
        switch status {
        case .notRegistered: L("설정 › 일반에서 관리자 헬퍼를 등록하면 할 수 있어요", "Register the helper in Settings › General")
        case .requiresApproval: L("시스템 설정에서 관리자 헬퍼를 허용하면 할 수 있어요", "Approve the admin helper in System Settings")
        case .unavailable: L("이 Glint에는 관리자 헬퍼가 들어 있지 않아요", "This build has no admin helper")
        case .enabled: L("관리자 헬퍼가 켜졌어요. 다시 스캔하면 할 수 있어요", "Helper enabled. Scan again to continue.")
        }
    }

    /// The VoiceOver label of a whole task's row (title, then the estimate the row shows).
    static func taskLabel(_ task: MaintenanceTask) -> String {
        guard task.id == .purgeableSpace, let report = task.purgeable else { return taskTitle(task.id) }
        return L("\(taskTitle(task.id)), 약 \(bytes(report.purgeable))", "\(taskTitle(task.id)), about \(bytes(report.purgeable))")
    }

    /// The confirmation sheet's row of a whole task: what it does · what it means.
    static func taskConfirm(_ id: MaintenanceTaskID) -> (title: String, detail: String) {
        switch id {
        case .flushDNSCache: (L("DNS 캐시 비우기", "Flush DNS cache"), L("되돌릴 필요 없어요", "No undo needed"))
        case .reindexSpotlight: (L("Spotlight 색인 다시 만들기", "Rebuild Spotlight index"), L("검색이 잠시 느려질 수 있어요", "Search may slow down temporarily"))
        case .purgeableSpace: (L("정리 가능 공간 비우기", "Reclaim purgeable space"), L("macOS가 스냅샷·캐시를 지워요", "macOS removes snapshots and caches"))
        case .localSnapshots: (L("스냅샷 삭제", "Delete Snapshot"), L("되돌릴 수 없어요", "Cannot be undone"))
        }
    }

    /// A finished whole task on the done screen; purgeable space says what it really freed (measured).
    static func taskDoneText(_ r: MaintenanceStepResult) -> String {
        switch r.step.task {
        case .flushDNSCache: L("DNS 캐시를 비웠어요", "DNS cache flushed")
        case .reindexSpotlight: L("색인을 다시 만들기 시작했어요 · 검색이 잠시 느려질 수 있어요", "Indexing started · Search may slow down")
        case .purgeableSpace: L("실제로 \(bytes(r.freedBytes)) 비움", "Freed \(bytes(r.freedBytes))")
        case .localSnapshots: L("지웠어요 · 되돌릴 수 없어요", "Deleted · Cannot be undone")
        }
    }

    static func taskDoneBadge(_ id: MaintenanceTaskID) -> String {
        switch id {
        case .flushDNSCache, .purgeableSpace: L("비움", "Emptied")
        case .reindexSpotlight: L("색인 중", "Indexing")
        case .localSnapshots: L("삭제함", "Deleted")
        }
    }

    /// Why a whole task did not finish.
    static func taskFailure(_ r: MaintenanceStepResult) -> String {
        if let text = note(r.note) { return text }
        if r.outcome == .skipped { return L("건너뛰었어요", "Skipped") }
        return r.step.task == .purgeableSpace ? L("macOS가 공간을 비우지 못했어요", "macOS could not free space") : L("관리자 헬퍼가 하지 못했어요", "Admin helper failed")
    }
    static let snapshotNote = L("지운 스냅샷은 되돌릴 수 없어요.", "Deleted snapshots cannot be restored.")
    static let snapshotNoteHelp = L("지운 스냅샷은 되돌릴 수 없어요. 백업 디스크의 Time Machine 백업은 그대로예요.", "Snapshot deletion cannot be undone. Time Machine backups on backup disks remain intact.")

    /// The snapshot row's state when there is nothing to check.
    static func snapshotsUnavailable(_ availability: MaintenanceAvailability?) -> String? {
        switch availability {
        case .nothingToDo?: L("로컬 스냅샷이 없어요", "No local snapshots")
        case .failed?: L("스냅샷 목록을 읽지 못했어요", "Couldn’t read snapshots")
        case nil: L("스냅샷 목록을 읽지 못했어요", "Couldn’t read snapshots")
        default: nil
        }
    }

    // MARK: Login items

    static func kindTitle(_ kind: LoginItemKind) -> String {
        switch kind {
        case .userLaunchAgent: L("내 LaunchAgents", "My LaunchAgents")
        case .appService: L("앱에 들어 있는 백그라운드 항목", "Bundled background items")
        case .classicLoginItem: L("로그인할 때 여는 항목", "Open at login")
        case .localLaunchAgent: L("모든 사용자의 LaunchAgents", "All users’ LaunchAgents")
        case .localLaunchDaemon: L("시스템 LaunchDaemons", "System LaunchDaemons")
        }
    }

    static func kindDetail(_ kind: LoginItemKind) -> String {
        switch kind {
        case .userLaunchAgent: L("~/Library/LaunchAgents · 끄기, 켜기, 제거할 수 있어요", "~/Library/LaunchAgents · Disable, enable or remove")
        case .appService: L("시스템 설정에서 관리해요", "Managed in System Settings")
        case .classicLoginItem: L("시스템 설정에서 관리 · 여기서는 등록 해제만 해요", "Manage in System Settings · Unregister only here")
        case .localLaunchAgent: L("/Library/LaunchAgents · 관리자 헬퍼 필요", "/Library/LaunchAgents · Requires admin helper")
        case .localLaunchDaemon: L("/Library/LaunchDaemons · 관리자 헬퍼 필요", "/Library/LaunchDaemons · Requires admin helper")
        }
    }

    /// A section's second line; the system scope says what the helper allows once it is enabled.
    static func kindDetail(_ kind: LoginItemKind, helperEnabled: Bool) -> String {
        switch kind {
        case .localLaunchAgent where helperEnabled: L("/Library/LaunchAgents · 관리자 헬퍼로 끄기, 켜기, 제거해요", "/Library/LaunchAgents · Manage with the admin helper")
        case .localLaunchDaemon where helperEnabled: L("/Library/LaunchDaemons · 관리자 헬퍼로 끄기, 켜기, 제거해요", "/Library/LaunchDaemons · Manage with the admin helper")
        default: kindDetail(kind)
        }
    }

    static func kindSymbol(_ kind: LoginItemKind) -> String {
        switch kind {
        case .userLaunchAgent: "person.crop.circle"
        case .appService: "app.badge"
        case .classicLoginItem: "arrow.right.circle"
        case .localLaunchAgent: "person.2"
        case .localLaunchDaemon: "gearshape.2"
        }
    }

    static func stateTitle(_ state: LoginItemState) -> String {
        switch state {
        case .running: L("실행 중", "Running")
        case .loaded: L("켜짐", "On")
        case .notLoaded: L("꺼짐", "Off")
        case .disabled: L("시스템 설정에서 끔", "Disabled in System Settings")
        case .unknown: L("알 수 없음", "Unknown")
        }
    }

    static func stateSymbol(_ state: LoginItemState) -> String {
        switch state {
        case .running: "play.fill"
        case .loaded: "power"
        case .notLoaded: "pause.fill"
        case .disabled: "slash.circle"
        case .unknown: "questionmark"
        }
    }

    static func protectionTitle(_ protection: LoginItemProtection) -> String {
        switch protection {
        case .apple: "Apple"
        case .security: L("보안", "Security")
        case .vpn: "VPN"
        case .mdm: L("기기 관리", "Device management")
        case .ownApp: "Glint"
        }
    }

    /// 끄기 / 켜기 / 제거; a classic login item's 제거 only unregisters it (the app stays), so it says so.
    static func actionTitle(_ action: LoginItemAction, kind: LoginItemKind) -> String {
        switch action {
        case .disable: L("끄기", "Turn Off")
        case .enable: L("켜기", "Turn On")
        case .remove: kind == .classicLoginItem ? L("등록 해제", "Unregister") : L("제거", "Remove")
        }
    }

    /// The row's neutral badges: protection, ignore list, scope, System Settings, broken plist (DESIGN.md §10.5).
    static func badges(_ item: LoginItem, ignored: Bool = false) -> [GlintBadgeSpec] {
        var badges: [GlintBadgeSpec] = []
        if let protection = item.protection { badges.append(GlintBadgeSpec(text: protectionTitle(protection), symbol: "checkmark.shield")) }
        if ignored { badges.append(ignoredBadge) }
        if item.kind.isSystemScope {
            badges.append(item.viaHelper ? GlintBadgeSpec(text: viaHelperBadge, symbol: "lock.open")
                                         : GlintBadgeSpec(text: needsHelperBadge, symbol: "lock.shield"))
        }
        if item.kind == .appService { badges.append(GlintBadgeSpec(text: L("시스템 설정", "System Settings"), symbol: settingsSymbol)) }
        if item.isPlaceholder { badges.append(GlintBadgeSpec(text: L("빈 설정 파일", "Empty configuration"), symbol: "doc")) }
        if item.programExists == false, !item.isPlaceholder {
            badges.append(GlintBadgeSpec(text: L("프로그램 없음", "Missing program"), symbol: "exclamationmark.triangle"))
        }
        return badges
    }

    /// Why a row cannot be checked (VoiceOver and hover). A system-scope row says what the helper needs as it is now.
    static func lockReason(_ item: LoginItem, ignored: Bool = false, helper: HelperStatus = .notRegistered) -> String {
        if let protection = item.protection { return L("\(protectionTitle(protection)) 항목이라 보호돼요", "Protected \(protectionTitle(protection)) item") }
        if ignored { return ignoredReason }
        if item.kind.isSystemScope, !item.viaHelper {
            switch helper {
            case .notRegistered: return L("설정 › 일반에서 관리자 헬퍼를 등록하면 바꿀 수 있어요", "Register the helper in Settings › General to edit")
            case .requiresApproval: return L("시스템 설정에서 관리자 헬퍼를 허용하면 바꿀 수 있어요", "Approve the helper in System Settings to edit")
            case .unavailable: return L("이 Glint에는 관리자 헬퍼가 없어서 바꿀 수 없어요", "Requires the admin helper, absent from this build")
            case .enabled: return L("관리자 헬퍼가 켜졌어요. 다시 스캔하면 바꿀 수 있어요", "Helper enabled. Scan again to edit.")
            }
        }
        if item.kind == .appService { return L("시스템 설정에서 관리하는 항목이에요", "Managed in System Settings") }
        return L("바꿀 수 없는 항목이에요", "This item cannot be changed")
    }

    /// A row on the ignore list: its badge and why it is locked (it would be refused at the sheet otherwise).
    static let ignoredBadge = GlintBadgeSpec(text: L("무시 목록", "Ignore List"), symbol: "eye.slash")
    static let ignoredReason = L("무시 목록에 있어서 그대로 둬요 · 설정 › 무시 목록에서 뺄 수 있어요", "Ignored · Remove in Settings › Ignore List")

    // MARK: Plan refusals

    static func refusalBadge(_ r: Refusal) -> String {
        switch r {
        case .denylisted: L("보호된 항목", "Protected items")
        case .ignoredByUser, .containsIgnored: L("무시 목록", "Ignore List")
        case .privilegedTargetNotAllowed, .otherOwner: L("관리자 필요", "Admin required")
        case .changed: L("상태가 바뀜", "State changed")
        case .vanished: L("이미 없음", "Already gone")
        default: L("바꾸지 않음", "Unchanged")
        }
    }

    static func refusal(_ r: Refusal) -> String {
        switch r {
        case .denylisted: L("보호된 항목이라 그대로 둬요", "Protected. Left in place.")
        case .ignoredByUser, .containsIgnored: L("무시 목록에 있어서 그대로 둬요", "Ignored. Left untouched.")
        case .privilegedTargetNotAllowed, .otherOwner: L("관리자 권한이 필요해서 그대로 둬요", "Admin access required. Unchanged.")
        case .changed: L("스캔한 뒤에 상태가 바뀌어서 그대로 둬요. 다시 스캔해 주세요", "State changed since scanning. Scan again.")
        case .vanished: L("이미 없어졌어요", "Already gone")
        case .planExpired: L("검토한 지 오래되었어요. 다시 스캔해 주세요", "Review expired. Scan again.")
        case .busy: L("다른 앱이 쓰고 있어서 그대로 둬요", "In use by another app. Unchanged.")
        default: L("안전 검사를 통과하지 못해 그대로 둬요", "Failed safety checks. Unchanged.")
        }
    }

    static func maintenanceRefusal(_ r: MaintenanceRefusal) -> String {
        switch r.task {
        case .localSnapshots: r.reason == "no longer listed" ? L("스냅샷이 이미 없어요", "Snapshot already gone") : L("스냅샷 목록을 읽지 못해 그대로 둬요", "Couldn’t read snapshots. Unchanged.")
        case .flushDNSCache, .reindexSpotlight: L("관리자 헬퍼가 켜져 있지 않아 그대로 둬요", "Admin helper disabled. Unchanged.")
        case .purgeableSpace: L("비울 공간이 없거나 이 macOS에서는 할 수 없어요", "No space to reclaim or unsupported macOS")
        }
    }

    static func maintenanceRefusalTitle(_ r: MaintenanceRefusal) -> String {
        r.task == .localSnapshots ? L("스냅샷 \(snapshotTitle(date: r.item))", "Snapshot \(snapshotTitle(date: r.item))") : taskTitle(r.task)
    }

    static func maintenanceRefusalBadge(_ r: MaintenanceRefusal) -> String {
        switch r.task {
        case .localSnapshots: L("이미 없음", "Already gone")
        case .flushDNSCache, .reindexSpotlight: needsHelperBadge
        case .purgeableSpace: L("할 수 없음", "Unavailable")
        }
    }

    // MARK: Results

    /// What a finished step did, for the done list.
    static func doneText(_ r: LoginItemResult) -> String {
        switch r.step.action {
        case .disable: L("껐어요 · 다시 켤 수 있어요", "Off · Can be enabled again")
        case .enable: L("켰어요", "Enabled")
        case .remove:
            r.step.item.kind == .classicLoginItem ? L("등록 해제했어요 · 시스템 설정에서 다시 추가할 수 있어요", "Unregistered · Add again in System Settings")
                : L("설정 파일을 휴지통으로 옮겼어요", "Configuration moved to Trash")
        }
    }

    static func doneBadge(_ r: LoginItemResult) -> String {
        switch r.step.action {
        case .disable: L("꺼짐", "Off")
        case .enable: L("켜짐", "On")
        case .remove: r.step.item.kind == .classicLoginItem ? L("등록 해제", "Unregister") : L("휴지통", "Trash")
        }
    }

    /// Why a step did not finish, in plain words.
    static func failure(_ r: LoginItemResult) -> String {
        if r.jobRestored { return L("옮기지 못해 작업을 다시 켰어요", "Move failed. Job re-enabled.") }
        switch r.failure {
        case .refused(let why)?: return refusal(why)
        case .partial?: return L("일부만 옮겼어요", "Partly moved")
        case .error(let e)?: return error(e)
        case nil: return note(r.note) ?? (r.outcome == .skipped ? L("건너뛰었어요", "Skipped") : L("처리하지 못했어요", "Failed to process"))
        }
    }

    static func error(_ e: GlintError) -> String {
        switch e {
        case .toolFailed(let command, _, _):
            command.hasPrefix("launchctl") ? L("launchd가 요청을 거절했어요", "launchd refused the request") : L("macOS가 요청을 거절했어요", "macOS refused the request")
        case .permissionDenied, .needsAdministrator: L("권한이 없어서 하지 못했어요", "Permission denied")
        case .notFound: L("이미 없어졌어요", "Already gone")
        case .trashUnsupported: L("휴지통으로 옮길 수 없는 위치예요", "Trash unavailable here")
        case .cancelled: L("중간에 멈췄어요", "Interrupted")
        default: L("처리하는 중에 오류가 났어요", "An error occurred")
        }
    }

    /// Engine notes of skipped steps.
    static func note(_ note: String?) -> String? {
        switch note {
        case "not loaded any more"?: L("이미 꺼져 있어서 건너뛰었어요", "Already off. Skipped.")
        case "loaded from another plist"?: L("다른 설정 파일에서 실행 중이라 건너뛰었어요", "Running from another configuration. Skipped.")
        case "not a user job"?: L("내 작업이 아니라 건너뛰었어요", "Not your job. Skipped.")
        case "plist gone"?: L("설정 파일이 이미 없어요", "Configuration already gone")
        case "cancelled"?: L("중간에 멈춰서 건너뛰었어요", "Skipped after interruption")
        case "changed since review"?: L("검토한 뒤에 바뀌어서 건너뛰었어요", "Changed after review. Skipped.")
        case "plan expired"?: L("검토한 지 오래되었어요. 다시 스캔해 주세요", "Review expired. Scan again.")
        default: nil
        }
    }

    static func failure(_ r: MaintenanceStepResult) -> String {
        if let text = note(r.note) { return text }
        return r.outcome == .skipped ? L("건너뛰었어요", "Skipped") : L("스냅샷을 지우지 못했어요", "Couldn’t delete snapshot")
    }

    /// A failed row's "다시 시도" as VoiceOver reads it: named after the row it retries (as in 점검, 정리 and 앱), so the
    /// rotor's button list never shows a column of identical "다시 시도".
    static func retryLabel(_ title: String) -> String { L("\(title) 다시 시도", "Retry \(title)") }

    /// Its hint names no object, so it needs no particle: a row title ends in an action word ("Figma · 등록 해제") or a
    /// snapshot's time ("스냅샷 10. 21. 오전 9:30"), and neither picks 을 / 를 reliably from its last letter.
    static let retryHint = L("다시 확인한 다음 적용해요", "Recheck before applying")
}

// MARK: - Frost v2 screens (bar tails, run list, hero, next steps)

extension PerformanceCopy {
    /// Short stage name for the bar ("로그인 항목 찾는 중").
    static func stageShortTitle(_ stage: PerformanceStore.Stage) -> String {
        switch stage {
        case .maintenance: L("유지관리 작업", "Maintenance")
        case .loginItems: L("로그인 항목", "Login items")
        case .processes: L("프로세스", "Process")
        }
    }

    /// Scanning bar lead: how long the scan has been looking ("3초째"), then how long it took ("2초 만에") while the
    /// closed ring holds. The ring's centre and its VoiceOver value already carry the stage count, so the bar does not.
    static func barScanLead(_ store: PerformanceStore, now: Date) -> String {
        if let took = store.scanDuration { return L("\(duration(took)) 만에", "In \(duration(took))") }
        guard let elapsed = store.scanElapsed(now: now), elapsed >= 1 else { return L("방금 시작", "Just started") }
        return L("\(clock(Int(elapsed)))째", "\(clock(Int(elapsed))) elapsed")
    }

    /// Scanning bar tail: the stage in progress (the screen's body already says nothing changes yet).
    static func barScanTail(_ store: PerformanceStore) -> String {
        if let stage = store.activeStage { return "\(stageShortTitle(stage)) \(stageActiveWord(stage))" }
        return store.finishedStageCount == PerformanceStore.Stage.allCases.count ? L("다 찾았어요", "Scan complete") : L("준비하는 중", "Preparing")
    }

    /// Running bar tail: the group being applied right now. What can be undone is the screen body's note, so the bar
    /// does not repeat it.
    static func barRunTail(_ store: PerformanceStore) -> String {
        switch store.runActiveGroup {
        case .snapshots?: return L("로컬 스냅샷 지우는 중", "Deleting local snapshots")
        case .tasks?: return L("유지관리 작업 하는 중", "Running maintenance")
        case .loginItems?: return L("로그인 항목 바꾸는 중", "Updating login items")
        case .processes?: return L("앱과 프로세스 종료하는 중", "Quitting apps and processes")
        case nil: return store.runCompleted == 0 ? L("준비하는 중", "Preparing") : L("마무리하는 중", "Finishing")
        }
    }

    static func runGroupTitle(_ group: PerformanceStore.RunGroup) -> String {
        switch group {
        case .snapshots: L("로컬 스냅샷 삭제", "Delete local snapshots")
        case .tasks: L("유지관리 작업", "Maintenance")
        case .loginItems: L("로그인 · 백그라운드 항목", "Login and background items")
        case .processes: L("앱 · 프로세스 종료", "Quit apps and processes")
        }
    }

    /// Row state of a run group (ScanStageRow with the run's verb): never a check before its engine has finished it.
    static func runGroupState(_ group: PerformanceStore.RunGroup, _ store: PerformanceStore) -> GlintStageState {
        let total = store.runGroupTotals[group] ?? 0
        switch store.runState(of: group) {
        case .waiting, .failed: return .waiting
        case .active: return .active("\(count(store.runGroupCompleted[group] ?? 0)) / \(count(total))")
        case .done(let n): return .done(L("\(count(n))개 처리", "\(count(n)) processed"))
        }
    }

    static func runTitle(_ store: PerformanceStore) -> String {
        store.runTotal > 0 && store.runCompleted >= store.runTotal ? L("다 적용했어요", "Changes applied") : L("고른 항목을 적용하는 중", "Applying selection")
    }

    /// The step that just finished, else what the engines do first.
    static func runStepLine(_ store: PerformanceStore) -> String {
        store.currentStep.map { L("방금 끝남 · \(stepName($0))", "Just finished · \(stepName($0))") } ?? L("바꾸기 직전에 상태를 한 번 더 확인하는 중", "Rechecking status before changes")
    }

    /// What can be undone, for what the running plan does.
    static func runNote(_ plan: PerformanceStore.Plan?) -> String {
        guard let plan else { return "" }
        var lines: [String] = []
        if plan.snapshotCount > 0 { lines.append(L("스냅샷 삭제는 되돌릴 수 없어요.", "Deleting snapshots cannot be undone.")) }
        if plan.tasks.contains(.purgeableSpace) { lines.append(L("정리 가능 공간은 macOS가 스냅샷·캐시를 지워 비워요.", "macOS may remove snapshots and caches to reclaim space.")) }
        if plan.disableCount > 0 { lines.append(L("끈 항목은 다시 켤 수 있어요.", "You can turn disabled items back on.")) }
        if plan.trashCount > 0 { lines.append(L("옮긴 설정 파일은 휴지통에 있어요.", "Moved configuration files are in Trash.")) }
        if plan.unregisterCount > 0 { lines.append(L("등록 해제한 항목은 시스템 설정에서 다시 추가할 수 있어요.", "Add unregistered items again in System Settings.")) }
        if plan.appQuitCount > 0 { lines.append(L("종료한 앱은 다시 열 수 있어요.", "You can reopen apps after quitting.")) }
        return lines.joined(separator: " ")
    }

    /// The results hero's breakdown under "살펴볼 만한 항목".
    static func attentionBreakdown(broken: Int, snapshots: Int) -> String {
        switch (broken, snapshots) {
        case (0, 0): L("깨진 항목도 로컬 스냅샷도 없어요", "No broken items or local snapshots")
        case (_, 0): L("깨진 항목 \(count(broken))개", "\(count(broken)) broken items")
        case (0, _): L("로컬 스냅샷 \(count(snapshots))개", "\(count(snapshots)) local snapshots")
        default: L("깨진 항목 \(count(broken))개 · 로컬 스냅샷 \(count(snapshots))개", "\(count(broken)) broken items · \(count(snapshots)) local snapshots")
        }
    }

    /// Sheet title: the bar's selection, minus what the dry run refused ("4개 중 3개를 적용할까요?"); a retry asks
    /// to try again, refusals or not.
    static func confirmTitle(_ plan: PerformanceStore.Plan) -> String {
        if plan.isEmpty { return plan.isRetry ? L("다시 시도할 수 있는 항목이 없어요", "Nothing to retry") : L("적용할 수 있는 항목이 없어요", "No eligible items") }
        let verb = plan.isRetry ? L("다시 시도할까요?", "Try again?") : L("적용할까요?", "Apply changes?")
        if plan.refusedCount > 0 {
            return L("\(count(plan.stepCount + plan.refusedCount))개 중 \(count(plan.stepCount))개를 \(verb)", "\(verb) · \(count(plan.stepCount)) of \(count(plan.stepCount + plan.refusedCount))")
        }
        return L("항목 \(count(plan.stepCount))개를 \(verb)", "\(verb) · \(count(plan.stepCount)) items")
    }

    /// The sheet's confirm button names its result (DESIGN.md §10.12): a plan that deletes snapshots says
    /// "영구 삭제" (with what else it does when it does more), one that only moves plists to the Trash says
    /// "휴지통으로 옮기기"; a mixed, undoable plan keeps the bar's 적용 / 다시 시도.
    static func confirmButton(_ plan: PerformanceStore.Plan) -> String {
        if plan.isEmpty { return L("닫기", "Close") }
        let verb = plan.isRetry ? L("다시 시도", "Retry") : L("적용", "Apply")
        if plan.snapshotCount > 0 {
            return plan.stepCount == plan.snapshotCount ? L("영구 삭제", "Delete Permanently") : L("영구 삭제하고 \(verb)", "Delete Permanently and \(verb)")
        }
        if plan.trashCount == plan.stepCount { return L("휴지통으로 옮기기", "Move to Trash") }
        return plan.processStepCount == plan.stepCount ? L("종료", "Quit") : verb
    }

    /// What VoiceOver hears when the review replaces the scanning screen; a stopped scan says it stopped.
    static func resultsAnnouncement(_ store: PerformanceStore) -> String {
        let attention = L("살펴볼 만한 항목 \(count(store.attentionCount))개.", "\(count(store.attentionCount)) items to review.")
        if store.scanStopped { return L("스캔을 멈췄어요. 찾은 데까지 보여 드려요. ", "Scan stopped. Partial results shown. ") + attention }
        return L("스캔이 끝났어요. 로그인 항목 \(count(store.items.count))개, 무거운 프로세스 \(count(store.processes.count))개, ", "Scan complete. \(count(store.items.count)) login items, \(count(store.processes.count)) heavy processes, ") + attention
    }

    /// The login-items panel when it has no row to show. A search miss quotes what was searched for (the trimmed
    /// needle, so stray spaces never show inside the quotes).
    static func loginItemsEmpty(_ store: PerformanceStore) -> (text: String, symbol: String) {
        if store.scanStopped && store.loginItems == nil { return (L("스캔을 멈춰서 로그인 항목은 살펴보지 않았어요.", "Scan stopped before checking login items."), "pause.circle") }
        if store.isSearching { return (L("‘\(store.searchNeedle)’ 검색 결과가 없어요.", "No results for “\(store.searchNeedle)”."), "magnifyingglass") }
        return (L("로그인 항목이 없어요.", "No login items."), "checkmark.circle")
    }

    /// Done facts: what changed, before → after ("켜져 있는 항목 11개 → 9개 · 로컬 스냅샷 2개 → 1개").
    static func beforeAfter(_ store: PerformanceStore) -> String? {
        guard let report = store.report else { return nil }
        var parts: [String] = []
        if let after = store.switchedOnAfterRun, after != store.switchedOnCount {
            parts.append(L("켜져 있는 항목 \(count(store.switchedOnCount))개 → \(count(after))개", "Enabled items \(count(store.switchedOnCount)) → \(count(after))"))
        }
        if report.snapshotCount > 0 {
            parts.append(L("로컬 스냅샷 \(count(store.snapshots.count))개 → \(count(store.remainingSnapshots.count))개", "Local snapshots \(count(store.snapshots.count)) → \(count(store.remainingSnapshots.count))"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

// MARK: - Heavy processes (D7-3a)

extension PerformanceCopy {
    static let processesTitle = L("무거운 프로세스", "Heavy processes")
    /// The panel's second line: what makes a row heavy, in the units the rows use; how it was measured follows it
    /// (on the same line while there is room, on the hover text in a narrow window).
    static let processesRule = L("CPU 25 % 이상 또는 메모리 1 GB 이상", "CPU ≥ 25% or memory ≥ 1 GB")
    static let processesMeasure = L("2초 동안 잰 값", "Measured over 2s")
    /// The panel's third line: what checking a row does (the verb the rows' checkboxes stand for).
    static let processesNote = L("고른 앱과 프로세스는 확인한 다음에 종료해요", "Quit selected apps and processes after confirmation")
    static let processesNoteHelp = L("앱은 종료하고, 헬퍼 프로세스에는 종료 요청을 보내요. 강제 종료는 기본이 아니에요.", "Quit apps and ask helper processes to exit. Force quit is off by default.")

    static func cpu(_ process: ProcessLoad) -> String { PerformanceProcessRules.cpuText(process.cpuCores) }

    static func processProtectionTitle(_ protection: ProcessProtection) -> String {
        switch protection {
        case .system: L("시스템", "System")
        case .glint: "Glint"
        }
    }

    /// Why a row cannot be checked (hover and VoiceOver).
    static func processLockReason(_ protection: ProcessProtection) -> String {
        switch protection {
        case .system: L("시스템이나 다른 사용자의 프로세스라 종료할 수 없어요", "Cannot quit system or other users’ processes")
        case .glint: L("Glint 자신이라 종료할 수 없어요", "Glint cannot quit itself here")
        }
    }

    /// The row's second line: an app is quit, anything else is a helper process that gets a termination request.
    static func processKind(_ process: ProcessLoad) -> String {
        if let protection = process.protection { return processLockReason(protection) }
        return process.isApp ? L("앱 · 종료하면 다시 열 수 있어요", "App · Can be reopened") : L("헬퍼 프로세스 · 종료 요청을 보내요", "Helper process · Request termination")
    }

    /// The word after a row's name: what it is (앱 / 헬퍼), or once checked what 적용 will do to it (종료 / 종료 요청).
    static func processRowWord(_ process: ProcessLoad, checked: Bool) -> String {
        checked ? (process.isApp ? L("종료", "Quit") : L("종료 요청", "Request quit")) : (process.isApp ? L("앱", "Apps") : L("헬퍼", "Helper"))
    }

    static func processLabel(_ process: ProcessLoad) -> String {
        L("\(process.name), CPU \(cpu(process)), 메모리 \(bytes(process.memoryBytes))", "\(process.name), CPU \(cpu(process)), memory \(bytes(process.memoryBytes))")
    }

    /// The panel when it has no row to show.
    static func processesEmpty(_ store: PerformanceStore) -> (text: String, symbol: String) {
        if store.scanStopped && store.processScan == nil { return (L("스캔을 멈춰서 프로세스는 재지 않았어요.", "Scan stopped before measuring processes."), "pause.circle") }
        return (L("지금은 무거운 프로세스가 없어요.", "No heavy processes right now."), "checkmark.circle")
    }

    /// The sheet's summary row: "앱 종료 1개 · 헬퍼 2개".
    static func processPlanTitle(_ plan: PerformanceStore.Plan) -> String {
        var parts: [String] = []
        if plan.appQuitCount > 0 { parts.append(L("앱 종료 \(count(plan.appQuitCount))개", "Quit \(count(plan.appQuitCount)) apps")) }
        if plan.helperCount > 0 { parts.append(L("헬퍼 \(count(plan.helperCount))개", "\(count(plan.helperCount)) helpers")) }
        return parts.joined(separator: " · ")
    }

    static func processPlanDetail(_ plan: PerformanceStore.Plan) -> String {
        let names = ((plan.processes?.apps ?? []) + (plan.processes?.helpers ?? [])).map(\.name)
        let shown = names.prefix(3).joined(separator: ", ")
        let list = names.count > 3 ? L("\(shown) 외 \(names.count - 3)개", "\(shown) and \(names.count - 3) more") : shown
        return L("다시 열 수 있어요 · ", "Can be reopened · ") + list
    }

    /// The results bar's tail, a short status (DESIGN.md §10.10): one kind alone ("스냅샷만"), else the two kinds with
    /// the most rows (in screen order) and how many kinds more ("로그인 항목 3개 · 프로세스 종료 2개 외 2가지"), so the
    /// bar keeps its pills inside the 900 pt window.
    static func selectionBreakdown(_ store: PerformanceStore) -> String {
        let kinds = [(L("유지관리 작업", "Maintenance"), store.chosenTaskCount), (L("로그인 항목", "Login items"), store.checkedItemCount), (L("스냅샷", "Snapshots"), store.selectedSnapshotCount),
                     (L("프로세스 종료", "End Process"), store.checkedProcessCount)].enumerated().filter { $0.element.1 > 0 }
        if kinds.count == 1, let only = kinds.first { return L("\(only.element.0)만", "Only \(only.element.0)") }
        let shown = kinds.sorted { $0.element.1 != $1.element.1 ? $0.element.1 > $1.element.1 : $0.offset < $1.offset }
            .prefix(2).sorted { $0.offset < $1.offset }
        let text = shown.map { L("\($0.element.0) \(count($0.element.1))개", "\($0.element.0) \(count($0.element.1))") }.joined(separator: " · ")
        return kinds.count > shown.count ? L("\(text) 외 \(count(kinds.count - shown.count))가지", "\(text) and \(count(kinds.count - shown.count)) more") : text
    }

    static let forceQuitTitle = L("응답하지 않는 앱은 강제 종료", "Force quit unresponsive apps")
    static let forceQuitDetail = L("10초 안에 끝나지 않으면 강제로 종료해요. 저장하지 않은 작업을 잃을 수 있어요.", "Force quit after 10 seconds. Unsaved work may be lost.")
    static let processRefusedBadge = L("이미 종료됨", "Already quit")
    static let processRefusedReason = L("검토한 뒤에 끝났거나 다른 프로그램이 되어서 그대로 둬요", "The process ended or changed after review. Skipped.")

    static func processResultTitle(_ r: PerformanceStore.ProcessResult) -> String {
        L("\(r.process.name) · \(r.process.isApp ? "종료" : "종료 요청")", "\(r.process.name) · \(r.process.isApp ? "Quit" : "Request quit")")
    }

    static func processDoneText(_ r: PerformanceStore.ProcessResult) -> String {
        switch r.outcome {
        case .forceQuit: L("강제 종료했어요", "Forced quit")
        case .signalled: L("종료 신호를 보냈어요", "Sent termination signal")
        default: L("종료했어요 · 다시 열 수 있어요", "Quit · Can be reopened")
        }
    }

    static func processDoneBadge(_ r: PerformanceStore.ProcessResult) -> String {
        switch r.outcome {
        case .forceQuit: L("강제 종료", "Force Quit")
        case .signalled: L("종료 요청", "Request quit")
        default: L("종료함", "Quit")
        }
    }

    /// Why a process step did not finish. A quit that timed out says where a force quit lives instead.
    static func processFailure(_ r: PerformanceStore.ProcessResult) -> String {
        switch r.outcome {
        case .timedOut: L("응답 없음 · 강제 종료는 활성 상태 보기에서", "Unresponsive · Use Activity Monitor to force quit")
        case .refused: L("앱이 종료를 거절했어요 · 저장하지 않은 작업이 있는지 확인해 주세요", "App refused to quit. Check for unsaved work.")
        default: L("이미 종료되어서 건너뛰었어요", "Already quit. Skipped.")
        }
    }
}
