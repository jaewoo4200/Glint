import Foundation
import GlintCore

/// Copy shared by the 앱 screens (one place, so the list, the panel, the sheet and the done screen agree).
enum AppsCopy {
    static func bytes(_ b: ByteCount) -> String { ByteCountText.text(b) }

    static func count(_ n: Int) -> String { n.formatted() }

    /// The details header's facts line: "버전 11.0 · 유니버설 · Apple", each part only when known.
    static func detailLine(_ app: InstalledApp) -> String {
        [app.version.map { L("버전 \($0)", "Version \($0)") }, architecture(app.architecture), app.vendor]
            .compactMap { $0 }
            .joined(separator: " · ")
    }

    /// What the main executable runs on, read only; nothing when it could not be read.
    static func architecture(_ architecture: AppArchitecture?) -> String? {
        switch architecture {
        case .universal?: L("유니버설", "Universal")
        case .appleSilicon?: L("Apple 실리콘", "Apple silicon")
        case .intel?: "Intel"
        case .unknown?, nil: nil
        }
    }

    /// A run's length, spelt as 점검 and 성능 spell it: "3초", "1분 5초", "2분" (at least 1초). Request filed: one shared
    /// duration format in the design system for every done screen.
    static func duration(_ seconds: TimeInterval) -> String {
        let s = max(Int(seconds.rounded()), 1)
        return s < 60 ? L("\(s)초", "\(s)s") : (s % 60 == 0 ? L("\(s / 60)분", "\(s / 60) min") : L("\(s / 60)분 \(s % 60)초", "\(s / 60)m \(s % 60)s"))
    }

    /// Row size: "1.4 GB", "약 1.4 GB" while the catalog still measures it, "계산 중" before the first number.
    /// `catalogFailed`: the catalog stage failed and the scan stopped, so nothing will measure the app any more: a row
    /// without a number says "크기 모름", never a calculation that is not happening (§12.2, §13).
    static func appSize(_ app: InstalledApp, catalogFailed: Bool = false) -> String {
        guard let total = app.totalBytes else { return catalogFailed ? unknownSize : L("계산 중", "Calculating") }
        return app.totalBytesIsProvisional ? L("약 ", "About ") + bytes(total) : bytes(total)
    }

    /// A size nobody measured and nobody is measuring (the scan's 크기 재기 says the same).
    static let unknownSize = L("크기 모름", "Unknown size")

    /// What the browse screen says for a finding the scan never looked for: the catalog failed and the scan stopped
    /// before the unused apps, the leftovers and the installers (never "0", which reads as "none found").
    static let notChecked = L("확인 못 함", "Unknown")

    /// The removing screen's eyebrow: the module and the run, never the stage (the title under it names the stage).
    static func runEyebrow(_ mode: ApplicationsStore.DoneMode?) -> String {
        switch mode {
        case .reset?: L("앱 초기화", "Reset app")
        case .leftovers?: L("잔여 파일 정리", "Clean leftovers")
        case .installers?: L("설치 파일 정리", "Clean installers")
        default: L("앱 삭제", "Uninstall")
        }
    }

    /// "이에요" after a final consonant, "예요" after a vowel ("압축 파일이에요", "디스크 이미지예요").
    static func copula(after word: String) -> String {
        guard let last = word.unicodeScalars.last, (0xAC00...0xD7A3).contains(last.value) else { return L("이에요", ".") }
        return (last.value - 0xAC00) % 28 == 0 ? L("예요", ".") : L("이에요", ".")
    }

    /// The 설치 파일 panel's description, naming exactly the kinds the list holds (an archive is neither a disk image
    /// nor a package, §12.1 "무엇을 지우는지 말한다").
    static func installersDescription(_ kinds: Set<InstallerKind>) -> String {
        let names = [InstallerKind.dmg, .pkg, .zip].filter(kinds.contains).map(installerKind)
        let list = names.isEmpty ? [installerKind(.dmg), installerKind(.pkg), installerKind(.zip)] : names
        let joined = list.joined(separator: " · ")
        return L("다운로드와 데스크탑에서 찾은 \(joined)\(copula(after: joined)).", "Found in Downloads and Desktop · \(joined)\(copula(after: joined)).")
    }

    static let unknownDate = L("알 수 없음", "Unknown")

    /// "2026. 10. 21." (DESIGN.md §12.1).
    static func date(_ d: Date) -> String {
        d.formatted(.dateTime.year().month(.defaultDigits).day().locale(GlintLanguage.locale))
    }

    /// "3일 전", "어제", "2개월 전".
    static func relative(_ d: Date, now: Date = Date()) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = GlintLanguage.locale
        f.unitsStyle = .full
        f.dateTimeStyle = .named
        return f.localizedString(for: d, relativeTo: max(now, d))
    }

    static func lastUsed(_ app: InstalledApp) -> String {
        ApplicationsStore.lastUse(of: app).map { relative($0) } ?? unknownDate
    }

    /// Shows the home folder as ~ (the tail always stays visible, head truncation).
    static func tilde(_ path: String) -> String {
        let home = NSHomeDirectory()
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        if let range = path.range(of: #"^/Users/[^/]+"#, options: .regularExpression) {
            return "~" + path[range.upperBound...]
        }
        return path
    }

    static func sourceTitle(_ source: AppSource) -> String {
        switch source {
        case .appStore, .iOSAppStore: "App Store"
        case .setapp: "Setapp"
        case .steam: "Steam"
        case .direct: L("직접 설치", "Manual install")
        case .system: L("시스템", "System")
        }
    }

    static func sourceSymbol(_ source: AppSource) -> String {
        switch source {
        case .appStore, .iOSAppStore: "bag"
        case .setapp: "square.stack.3d.up"
        case .steam: "gamecontroller"
        case .direct: "arrow.down.app"
        case .system: "apple.logo"
        }
    }

    // MARK: Resources

    static func kindTitle(_ kind: ResourceKind) -> String {
        switch kind {
        case .bundle: L("앱 본체", "App bundle")
        case .applicationSupport: L("지원 파일", "Support files")
        case .caches: L("캐시", "Caches")
        case .preferences: L("환경설정", "Preferences")
        case .savedState: L("창 상태", "Window state")
        case .container: L("컨테이너", "Containers")
        case .groupContainer: L("그룹 컨테이너", "Group containers")
        case .applicationScripts: L("앱 스크립트", "App scripts")
        case .httpStorage: L("웹 저장소", "Web storage")
        case .webKit: L("웹 데이터", "Web data")
        case .cookies: L("쿠키", "Cookies")
        case .logs: L("로그", "Logs")
        case .crashReport: L("충돌 보고서", "Crash reports")
        case .recentDocuments: L("최근 문서", "Recent documents")
        case .launchAgent: L("시작 항목", "Startup items")
        case .launchDaemon: L("시스템 시작 항목", "System startup items")
        case .privilegedHelper: L("권한 도우미", "Privileged helpers")
        case .plugIn: L("플러그인", "Plug-ins")
        case .kernelExtension: L("커널 확장", "Kernel extensions")
        case .systemExtension: L("시스템 확장", "System extensions")
        case .temporaryCache: L("임시 파일", "Temporary files")
        case .dotfile: L("설정 파일", "Configuration files")
        case .sharedFiles: L("공유 파일", "Shared files")
        case .pkgReceipt: L("설치 기록", "Install receipts")
        }
    }

    static func kindSymbol(_ kind: ResourceKind) -> String {
        switch kind {
        case .bundle: "app"
        case .applicationSupport: "folder"
        case .caches, .temporaryCache: "archivebox"
        case .preferences: "slider.horizontal.3"
        case .savedState: "macwindow"
        case .container, .groupContainer: "shippingbox"
        case .applicationScripts: "applescript"
        case .httpStorage, .webKit, .cookies: "globe"
        case .logs: "doc.text"
        case .crashReport: "exclamationmark.triangle"
        case .recentDocuments: "clock"
        case .launchAgent, .launchDaemon: "power"
        case .privilegedHelper: "lock.shield"
        case .plugIn: "puzzlepiece.extension"
        case .kernelExtension, .systemExtension: "cpu"
        case .dotfile: "doc.badge.gearshape"
        case .sharedFiles: "person.2"
        case .pkgReceipt: "list.bullet.rectangle"
        }
    }

    /// Confidence that the file belongs to the app (MatchRule base scores: 80 = name folder, 60 = shared claimant). The
    /// badge carries a link symbol and the panel note explains it ("연관 ‘높음’").
    static func confidence(_ score: Int) -> String {
        score >= 80 ? L("높음", "High") : score >= 60 ? L("보통", "Medium") : L("낮음", "Low")
    }

    /// Display name of a resource: the file or folder name; receipts by their package id.
    static func resourceName(_ r: AppResource) -> String {
        if r.kind == .pkgReceipt, let id = r.evidence.first?.detail { return id }
        let name = r.url.lastPathComponent
        return name.isEmpty ? r.id : name
    }

    static func strengthTitle(_ s: LeftoverStrength) -> String {
        switch s {
        case .strong: L("강함", "Strong")
        case .medium: L("보통", "Medium")
        case .weak: L("약함", "Weak")
        }
    }

    static func strengthDetail(_ s: LeftoverStrength) -> String {
        switch s {
        case .strong: L("앱이 이 Mac에서 사라진 지 오래됐어요.", "This app has been missing for a while.")
        case .medium: L("앱이 없는 것 같지만 확실하지 않아요.", "The app may be gone. Check first.")
        case .weak: L("주인을 확신할 수 없어요. 직접 확인해 주세요.", "Owner uncertain. Check manually.")
        }
    }

    static func installerKind(_ k: InstallerKind) -> String {
        switch k {
        case .dmg: L("디스크 이미지", "Disk image")
        case .pkg: L("설치 패키지", "Installer packages")
        case .zip: L("압축 파일", "Archive")
        }
    }

    // MARK: Reasons

    static func refusal(_ r: Refusal) -> String {
        switch r {
        case .systemApp: L("macOS가 보호하는 시스템 앱이에요", "Protected macOS app")
        case .ownData: L("Glint 자신의 파일이에요", "Glint’s own files")
        case .needsFullDiskAccess: L("전체 디스크 접근 권한이 있어야 지울 수 있어요", "Removal requires Full Disk Access")
        case .cloudSynced: L("iCloud에 동기화되는 항목이에요", "Synced with iCloud")
        case .protectedUserData("installerEvidence"): L("30일 보관 기간, 설치 근거 또는 사용 상태를 확인할 수 없어 보호했어요", "Protected by the 30-day retention, installation or usage check")
        case .containsProtected, .denylisted, .protectedUserData: L("보호된 항목이 들어 있어요", "Contains protected items")
        case .containsIgnored, .ignoredByUser: L("무시 목록에 있어요", "On Ignore List")
        case .otherOwner: L("다른 사용자 소유라 관리자 권한이 필요해요", "Another user’s item. Admin access required.")
        case .privilegedTargetNotAllowed: L("관리자 단계로도 옮길 수 없는 위치예요", "Cannot move even with admin access")
        case .notBeneathRoot: L("Glint가 다루는 위치 밖에 있어요", "Outside supported locations")
        case .busy: L("다른 앱이 쓰고 있어요", "In use by another app")
        case .ownerRunning(let app): L("\(app)이(가) 쓰고 있어요", "In use by \(app)")
        case .vanished: L("이미 없어졌어요", "Already gone")
        case .changed: L("스캔한 뒤에 바뀌었어요", "Changed after scanning")
        case .planExpired: L("검토한 지 오래되었어요. 다시 스캔해 주세요", "Review expired. Scan again.")
        case .sipRestricted, .sealedSystemVolume, .immutable, .noUnlinkFlag: L("macOS가 지우지 못하게 막아 둔 항목이에요", "macOS prevents removal")
        case .readOnlyVolume, .viewOnlyVolume: L("읽기 전용 디스크에 있어요", "On a read-only disk")
        default: L("안전 검사를 통과하지 못했어요", "Failed safety checks")
        }
    }

    /// Short badge for a refused row.
    static func refusalBadge(_ r: Refusal) -> String {
        switch r {
        case .systemApp: L("시스템", "System")
        case .ownData: L("Glint 자신", "Glint itself")
        case .needsFullDiskAccess: L("이름만", "Names only")
        case .protectedUserData("installerEvidence"): L("설치 확인 필요", "Check installation")
        case .cloudSynced: "iCloud"
        case .containsIgnored, .ignoredByUser: L("무시 목록", "Ignore List")
        default: L("보호됨", "Protected")
        }
    }

    /// Why a related file's checkbox is locked (its tooltip), in the order the store locks it (ApplicationsStore.isLocked).
    static func lockReason(_ r: AppResource) -> String? {
        if let why = r.refusal { return refusal(why) }
        if r.tccProtected { return L("전체 디스크 접근 권한이 없어 이름만 보여요", "Names only without Full Disk Access") }
        if r.location?.isReportOnly == true { return L("보기만 하는 위치라 고를 수 없어요", "View-only location") }
        return nil
    }

    /// Why none of an app's files can be chosen (system apps and Glint itself are listed, never uninstalled).
    static func appLockReason(_ removability: Removability) -> String? {
        switch removability {
        case .system: L("macOS가 보호하는 시스템 앱이라 지우지 않아요", "Protected system app. Removal blocked.")
        case .glintItself: L("Glint 자신이라 여기서는 지우지 않아요", "Glint cannot remove itself here")
        default: nil
        }
    }

    /// Why an installer file's checkbox is locked.
    static func lockReason(_ f: InstallerFile) -> String {
        if let why = f.refusal { return refusal(why) }
        if f.isMounted { return L("디스크 이미지가 열려 있어요. 꺼낸 다음 다시 스캔해 주세요", "Eject this disk image and scan again") }
        return L("안전 검사를 통과하지 못했어요", "Failed safety checks")
    }

    /// `SkippedApp.reason` tokens.
    /// The privileged step's words follow its route: Finder asks for the password (and can be cancelled), the helper does not.
    static func skipReason(_ token: String, route: PrivilegedRoute? = nil) -> String {
        switch token {
        case UninstallToken.quitTimedOut: L("앱이 종료되지 않아 건너뛰었어요", "Skipped because the app is still running")
        case UninstallToken.quitRefused: L("앱이 종료를 거부해서 건너뛰었어요", "The app refused to quit. Skipped.")
        case UninstallToken.bootoutFailed: L("백그라운드 작업을 중지하지 못해 앱과 관련 파일을 남겨 두었어요", "Couldn’t stop background tasks. App and files left in place.")
        case UninstallToken.privilegedUnavailable: L("관리자 권한이 없어 건너뛰었어요", "Skipped. Administrator access needed")
        case UninstallToken.historyUnavailable: L("정리 기록을 저장하지 못해 앱을 그대로 두었어요", "History unavailable. App left untouched.")
        case UninstallToken.privilegedFailed where route == .helper: L("관리자 헬퍼가 옮기지 못해 건너뛰었어요", "The admin helper couldn’t move this item")
        case UninstallToken.privilegedFailed: L("관리자 확인이 취소되었거나 실패해서 건너뛰었어요", "Admin authorization canceled or failed. Skipped.")
        default: L("건너뛰었어요", "Skipped")
        }
    }

    /// How the confirmation sheet names the privileged route.
    static func privilegedRouteNote(_ route: PrivilegedRoute?) -> String {
        switch route {
        case .helper?: L("관리자 헬퍼가 휴지통으로 옮겨요", "The admin helper moves this to Trash")
        case nil: L("관리자 권한이 없어 건너뜀", "Skipped. Admin access needed")
        default: L("Finder가 관리자 암호를 물어요", "Finder requests an administrator password")
        }
    }

    /// The removing screen's line while the privileged step runs.
    static func privilegedStageNote(_ route: PrivilegedRoute?) -> String {
        route == .helper ? L("관리자 헬퍼가 관리자 소유 항목을 휴지통으로 옮기는 중이에요.", "Admin helper is moving protected items to Trash.")
            : L("Finder가 관리자 암호를 물으면 입력해 주세요. 취소하면 그 앱은 건드리지 않아요.", "Finder may request an administrator password. Cancel to leave the app in place.")
    }

    static func canForceQuit(_ token: String) -> Bool {
        token == UninstallToken.quitTimedOut || token == UninstallToken.quitRefused
    }

    /// Why a disposal item stayed where it was.
    static func failure(_ r: DisposalItemResult) -> String {
        switch r.failure {
        case .refused(let why)?: refusal(why)
        case .partial(let remaining, _, _)?: L("일부만 옮겼어요 · 항목 \(remaining)개 남음", "Partly moved · \(remaining) items left")
        case .error?: L("옮기는 중에 오류가 났어요", "An error occurred while moving files")
        case nil: r.outcome == .skipped ? L("건너뛰었어요", "Skipped") : L("옮기지 못했어요", "Couldn’t move")
        }
    }

    // MARK: Stages

    static func stageTitle(_ s: UninstallStage) -> String {
        switch s {
        case .revalidating: L("재검증", "Recheck")
        case .bootingOut: L("시작 항목 해제", "Unregister startup items")
        case .quitting: L("앱 종료", "Quit app")
        case .privileged: L("관리자 항목", "Admin items")
        case .trashing: L("휴지통으로 이동", "Move to Trash")
        case .forgettingReceipts: L("영수증 정리", "Clear receipts")
        case .rescanning: L("다시 확인", "Check Again")
        }
    }

    static func stageSentence(_ s: UninstallStage?) -> String {
        switch s {
        case .revalidating?, nil: L("지우기 전에 다시 확인하는 중", "Checking again before removal")
        case .bootingOut?: L("시작 항목을 해제하는 중", "Unregistering startup items")
        case .quitting?: L("앱을 종료하는 중", "Quitting apps")
        case .privileged?: L("관리자 항목을 옮기는 중", "Moving admin items")
        case .trashing?: L("휴지통으로 옮기는 중", "Moving to Trash")
        case .forgettingReceipts?: L("설치 기록을 정리하는 중", "Clearing install receipts")
        case .rescanning?: L("남은 것이 없는지 다시 확인하는 중", "Rechecking for leftovers")
        }
    }

    // MARK: Notes

    /// The confirm sheet's row for the classic "open at login" entries of an app being removed: they are unregistered
    /// once the app is in the Trash, and no file is touched.
    static func loginItemsRow(_ entries: Int) -> (title: String, detail: String, value: String) {
        (L("로그인 항목 등록 해제", "Unregister login items"), L("로그인할 때 여는 항목 \(count(entries))개 · 앱을 옮긴 뒤 등록만 해제해요", "\(count(entries)) login items · Unregister after moving the app"), L("\(count(entries))개", "\(count(entries))"))
    }

    /// Notes that end in "open the Login Items settings": the button under them does that.
    static func offersLoginItemsSettings(_ token: String) -> Bool {
        token == UninstallToken.openLoginItemsSettings || token == UninstallToken.loginItemNotUnregistered
    }

    /// The one note that carries the "open Login Items settings" button: the first that ends in it. Two such notes
    /// (an app with a LaunchAgent whose classic entry also could not be unregistered) must not show two buttons.
    static func loginItemsSettingsNote(in notes: [String]) -> String? {
        notes.first(where: offersLoginItemsSettings)
    }

    static func note(_ token: String) -> (symbol: String, text: String) {
        switch token {
        case UninstallToken.openLoginItemsSettings:
            ("power", L("남은 로그인 항목은 시스템 설정의 ‘로그인 항목’에서 꺼 주세요.", "Disable remaining items in System Settings › Login Items."))
        case UninstallToken.loginItemNotUnregistered:
            ("power", L("로그인할 때 여는 항목의 등록을 해제하지 못했어요. 시스템 설정의 ‘로그인 항목’에서 지워 주세요.", "Unregistration failed. Remove the item in System Settings › Login Items."))
        case UninstallToken.daemonStillLoadedUntilRestart:
            ("arrow.clockwise", L("옮긴 백그라운드 서비스는 Mac을 다시 시작할 때까지 메모리에 남아 있어요.", "Moved background services may stay in memory until restart."))
        case UninstallToken.historyUnavailable:
            ("exclamationmark.triangle", L("일부 정리 결과를 기록하지 못했어요. 원래 위치와 휴지통을 확인해 주세요.", "Some results could not be saved. Check original locations and Trash."))
        case UninstallToken.receiptNeedsAdmin:
            ("list.bullet.rectangle", L("설치 기록은 관리자 권한이 있어야 지울 수 있어 남겨 뒀어요. 공간은 차지하지 않아요.", "Install receipts remain because removal requires admin access. No space is reclaimed."))
        default:
            ("info.circle", token)
        }
    }
}

// MARK: - Done wording (Trash vs deleted for good)

/// The done screen and its bar say where the items went, from the results (`Outcome.removedCount`), never from the
/// module's usual rule: an item deleted for good (no Put Back) is never called "in the Trash". The live engine moves
/// every item to the Trash, so there this is always the Trash wording.
enum AppsDoneCopy {
    /// The hero's verb after the amount.
    static func verb(moved: Int, removed: Int, nothing: Bool) -> String {
        if nothing { return L("아무것도 옮기지 않았어요", "Nothing moved") }
        if removed == 0 { return L("휴지통으로 옮겼어요", "Moved to Trash") }
        return removed >= moved ? L("영구 삭제했어요", "Permanently deleted") : L("정리했어요", "cleaned")
    }

    /// The bar's lead: "1.2 GB 옮김".
    static func barLead(_ bytes: ByteCount, moved: Int, removed: Int) -> String {
        let amount = AppsCopy.bytes(bytes)
        if removed == 0 { return L("\(amount) 옮김", "Moved \(amount)") }
        return removed >= moved ? L("\(amount) 영구 삭제", "Permanently delete \(amount)") : L("\(amount) 정리함", "Cleaned \(amount)")
    }

    /// The bar's tail when nothing was skipped.
    static func barTail(moved: Int, removed: Int) -> String {
        if removed == 0 { return L("모두 휴지통에 있어요", "All in Trash") }
        return removed >= moved ? L("되돌릴 수 없어요", "Cannot be undone") : L("\(AppsCopy.count(removed))개는 되돌릴 수 없어요", "\(AppsCopy.count(removed)) cannot be restored")
    }

    /// The hero's Trash fact (only when something moved): every mode says it as the other done screens do; how to put
    /// an item back is the result panel's footer.
    static func undoFact(moved: Int, removed: Int, trashedBytes: ByteCount) -> String {
        if removed == 0 { return SpaceReading.trash(trashedBytes) }
        if removed >= moved { return L("휴지통을 거치지 않고 바로 지워서 되돌릴 수 없어요", "Permanently deleted without Trash. Cannot be undone.") }
        return L("\(AppsCopy.count(removed))개는 바로 지워서 되돌릴 수 없어요 · 나머지는 휴지통에서 되돌릴 수 있어요", "\(AppsCopy.count(removed)) permanently deleted · Restore the rest from Trash")
    }

    /// The result panel's footer.
    static func resultFooter(moved: Int, removed: Int) -> String {
        let trash = L("휴지통을 비우기 전까지 Finder의 휴지통에서 ‘되돌려 놓기’로 되돌릴 수 있어요. 비운 휴지통은 되돌릴 수 없어요.", "Use Put Back in Finder before emptying Trash. Emptying Trash cannot be undone.")
        if removed == 0 { return L("옮긴 항목은 휴지통에 있어요. ", "Moved items are in Trash. ") + trash }
        if removed >= moved { return L("휴지통을 거치지 않고 바로 지운 항목이라 되돌릴 수 없어요.", "Permanently deleted without Trash. Cannot be undone.") }
        return L("\(AppsCopy.count(removed))개는 휴지통을 거치지 않고 바로 지워서 되돌릴 수 없어요. 나머지는 ", "\(AppsCopy.count(removed)) items were permanently deleted. For the rest, ") + trash
    }

    /// A done row's accessibility value.
    static func rowValue(_ outcome: ApplicationsStore.Outcome) -> String {
        if outcome.removedCount == 0 { return L("휴지통으로 옮김", "Move to Trash") }
        if outcome.removedCount >= outcome.movedCount { return L("영구 삭제함", "Deleted permanently") }
        return L("휴지통으로 옮김, \(AppsCopy.count(outcome.removedCount))개는 영구 삭제함", "Moved to Trash, \(AppsCopy.count(outcome.removedCount)) permanently deleted")
    }

    /// The removing screen's undo line, from the plan being run.
    static func removingNote(permanent: Int) -> String {
        permanent == 0 ? L("옮긴 항목은 휴지통을 비우기 전까지 되돌릴 수 있어요.", "Restore moved items until Trash is emptied.")
            : L("휴지통으로 옮긴 항목은 비우기 전까지 되돌릴 수 있어요. 바로 지우는 \(AppsCopy.count(permanent))개는 되돌릴 수 없어요.", "Restore moved items until Trash is emptied. \(AppsCopy.count(permanent)) permanent deletions cannot be undone.")
    }
}
