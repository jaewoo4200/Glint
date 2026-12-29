import Foundation
import GlintCore

/// Korean copy for the 공간 지도 screens: row names for synthetic buckets, protection badges, refusal reasons,
/// volume policies and counts. One place, so the list, the bubbles, the inspector and the sheet say the same thing.
enum SpaceMapText {
    // MARK: Names

    /// What a row is called on screen. Synthetic rows carry no file name; the volume root shows the volume name.
    static func name(_ node: MapNode, rootTitle: String? = nil) -> String {
        if node.kind.contains(.aggregate) || node.synthetic == .otherFiles {
            return L("기타 \(count(max(node.itemCount, 1)))개", "\(count(max(node.itemCount, 1))) others")
        }
        switch node.synthetic {
        case .otherVolumes?: return L("시스템 · 다른 볼륨", "System · Other volumes")
        case .unscanned?: return L("스캔하지 못한 공간", "Unscanned space")
        case .otherFiles?, nil: break
        }
        if node.name == "/" || node.name.isEmpty { return rootTitle ?? "Macintosh HD" }
        return node.name
    }

    /// The forms of a name the map writes itself, longest first, for a bubble too small to carry the long one on one
    /// line (`SpaceMapBubbleButton` picks the longest that fits; VoiceOver always reads the first). File and folder
    /// names have one form: a bubble cuts them in the middle, since both ends of a file name carry meaning.
    static func bubbleForms(_ node: MapNode) -> [String] {
        if node.kind.contains(.aggregate) || node.synthetic == .otherFiles { return [name(node), L("기타", "Other")] }
        switch node.synthetic {
        case .otherVolumes?: return [name(node), L("시스템 등", "System and more")]
        case .unscanned?: return [name(node), L("못 잰 공간", "Unmeasured")]
        case .otherFiles?, nil: return []
        }
    }

    /// "작은 항목 N개", then without the count (the inspector and VoiceOver keep it).
    static func smallItemsForms(count n: Int) -> [String] { [L("작은 항목 \(count(n))개", "\(count(n)) small items"), L("작은 항목", "Small items")] }

    /// The longest of `forms` whose one line is at most `width` wide (`measure` gives a line's width), else the
    /// shortest, which the bubble then cuts.
    static func longestFitting(_ forms: [String], width: Double, measure: (String) -> Double) -> String? {
        forms.first { measure($0) <= width } ?? forms.last
    }

    // MARK: Finder names

    /// Finder's Korean names of the folders macOS localizes, by place, as Finder names them (the ko.lproj table of
    /// /System/Library/CoreServices/SystemFolderLocalizations): "/Users" → "사용자", "~/Downloads" → "다운로드". A
    /// folder of the same name elsewhere keeps its own name; nil for anything else.
    nonisolated static func finderFolderName(path: String) -> String? {
        let parts = path.split(separator: "/").map(String.init)
        switch parts.count {
        case 1:
            return topLevelFolders[parts[0]]
        case 2:
            if parts == ["Users", "Shared"] { return L("공유", "Shared") }
            if parts == ["Applications", "Utilities"] { return L("유틸리티", "Utilities") }
            return nil
        case 3:
            guard parts[0] == "Users", parts[1] != "Shared" else { return nil }
            return homeFolders[parts[2]]
        default:
            return nil
        }
    }

    nonisolated private static let topLevelFolders = ["Users": L("사용자", "Users"), "Applications": L("응용 프로그램", "Applications"),
                                                      "Library": L("라이브러리", "Library"), "System": L("시스템", "System")]
    nonisolated private static let homeFolders = ["Desktop": L("데스크탑", "Desktop"), "Documents": L("문서", "Documents"), "Downloads": L("다운로드", "Downloads"),
                                                  "Movies": L("동영상", "Videos"), "Music": L("음악", "Music"), "Pictures": L("그림", "Pictures"), "Public": L("공용", "Public"),
                                                  "Library": L("라이브러리", "Library"), "Applications": L("응용 프로그램", "Applications")]

    /// What a folder is called on screen: Finder's Korean name of a folder macOS localizes, else the localized name
    /// the file system gives (a folder with its own .localized names), else nil (the POSIX name stands). Plain
    /// folders only: for files and packages the localized name follows Finder's "show all filename extensions"
    /// setting and can drop the extension the map shows. Reads the disk: call it off the main actor.
    nonisolated static func folderDisplayName(path: String, posixName: String) -> String? {
        if let known = finderFolderName(path: path) { return known }
        let url = URL(filePath: path, directoryHint: .isDirectory)
        guard let localized = try? url.resourceValues(forKeys: [.localizedNameKey]).localizedName,
              !localized.isEmpty, localized != posixName else { return nil }
        return localized
    }

    // MARK: Volume root

    /// The volume root measures used + purgeable (the scan fills it up to the container's space used), so it reads
    /// more than the legend's "사용 중", which leaves 정리 가능 out (DESIGN.md §10.7). Said wherever the root's size is
    /// written: "정리 가능 12.9 GB 포함". nil when nothing is purgeable.
    static func purgeableNote(_ purgeable: ByteCount) -> String? {
        purgeable > 0 ? L("정리 가능 \(size(purgeable)) 포함", "Includes \(size(purgeable)) purgeable") : nil
    }

    static func size(_ bytes: ByteCount) -> String {
        let parts = ByteCountText.split(bytes)
        return "\(parts.value) \(parts.unit)"
    }

    /// Sizes of rows shown with their total (the map's selected rows, the review sheet, the done screen), written so
    /// they visibly add up to the total as `size(total)` writes it everywhere else (DESIGN.md §12.2). Rounded
    /// independently, 6.34 + 1.62 GB read 6.3 + 1.6 beside an 8.0 GB total; when that happens the rows in the total's
    /// unit take one more decimal (two at most), as the spec's own figures do ("로그 0.412 + Xcode 1.268"): 6.34 +
    /// 1.62 = 7.96, which reads 8.0. A row in a smaller unit is already finer than that ("910 MB" is 0.910 GB) and keeps
    /// its form, never "910.0 MB". The total keeps its usual form, so the bar, the legend and the hero never change
    /// precision. Rows that do not add up to the total at any of those precisions (they are not its parts) are
    /// written as usual.
    static func sizes(_ parts: [ByteCount], addingUpTo total: ByteCount) -> [String] {
        let usual = parts.map(size)
        guard parts.count > 1 else { return usual }
        let unit = ByteCountText.unitIndex(total)
        for extra in 0...2 {
            let written = parts.map { size($0, extraDecimals: ByteCountText.unitIndex($0) >= unit ? extra : 0) }
            if addsUp(written.map(\.shown), to: total) { return written.map(\.text) }
        }
        return usual
    }

    /// `size` with `extraDecimals` more decimals (never on plain bytes), and the value the text shows, in bytes.
    static func size(_ bytes: ByteCount, extraDecimals: Int) -> (text: String, shown: Double) {
        let usual = ByteCountText.split(bytes)
        let index = ByteCountText.unitIndex(bytes)
        let scale = pow(1000, Double(index))
        let places = index == 0 ? 0 : decimals(usual.value) + extraDecimals
        let value = String(format: "%.\(places)f", Double(max(bytes, 0)) / scale)
        return ("\(value) \(usual.unit)", (Double(value) ?? 0) * scale)
    }

    /// The shown parts, summed and written at the total's own precision, read the total.
    static func addsUp(_ shownParts: [Double], to total: ByteCount) -> Bool {
        let usual = ByteCountText.split(total)
        let sum = shownParts.reduce(0, +) / pow(1000, Double(ByteCountText.unitIndex(total)))
        return String(format: "%.\(decimals(usual.value))f", sum) == usual.value
    }

    private static func decimals(_ number: String) -> Int {
        number.firstIndex(of: ".").map { number.distance(from: $0, to: number.endIndex) - 1 } ?? 0
    }

    static func count(_ n: Int) -> String {
        n.formatted(.number.locale(GlintLanguage.locale))
    }

    // MARK: Times

    /// When the map on screen was computed, as a clock time that stays true without a clock (DESIGN.md §17.1.5: a
    /// resting screen runs none, so "N분 전" would go stale): "오후 3:07에 계산함" today, "10월 26일 오후 3:07에 계산함"
    /// earlier this year, "2025년 10월 26일 오후 3:07에 계산함" before that. Past midnight the next render adds the
    /// date; until then the time alone is still true.
    static func computedAt(_ date: Date, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        let locale = GlintLanguage.locale
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let day = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: timeZone)
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, calendar: calendar,
                                                   timeZone: timeZone))
        let prefix: String? = if calendar.isDate(date, inSameDayAs: now) {
            nil
        } else if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            date.formatted(day.month(.wide).day())
        } else {
            date.formatted(day.year().month(.wide).day())
        }
        return [prefix, L("\(time)에 계산함", "Counted in \(time)")].compactMap { $0 }.joined(separator: " ")
    }

    /// "폴더", "앱", "파일"... for the inspector.
    static func kind(_ node: MapNode) -> String {
        if node.kind.contains(.aggregate) || node.synthetic == .otherFiles { return L("여러 파일", "Multiple files") }
        if node.synthetic != nil { return L("계산된 공간", "Measured") }
        if node.kind.contains(.mountPoint) { return L("다른 볼륨", "Other volume") }
        if node.kind.contains(.dataless) { return L("iCloud에만 있음", "iCloud only") }
        if node.kind.contains(.symlink) { return L("바로가기", "Shortcut") }
        if node.kind.contains(.package) { return node.name.lowercased().hasSuffix(".app") ? L("앱", "Apps") : L("패키지", "Package") }
        if node.kind.contains(.directory) { return L("폴더", "Folder") }
        return L("파일", "Files")
    }

    static func symbol(_ node: MapNode) -> String {
        if node.kind.contains(.aggregate) || node.synthetic == .otherFiles { return "ellipsis.circle" }
        if node.synthetic != nil { return "internaldrive" }
        if node.kind.contains(.mountPoint) { return "externaldrive" }
        if node.kind.contains(.dataless) || node.cloud != .local { return "icloud" }
        if node.kind.contains(.symlink) { return "arrow.turn.up.right" }
        if node.kind.contains(.package) {
            return node.name.lowercased().hasSuffix(".app") ? "macwindow" : "shippingbox"
        }
        if node.kind.contains(.directory) { return "folder" }
        switch (node.name as NSString).pathExtension.lowercased() {
        case "mov", "mp4", "m4v": return "film"
        case "mp3", "m4a", "wav", "aiff", "flac": return "music.note"
        case "png", "jpg", "jpeg", "heic", "gif", "tiff": return "photo"
        case "zip", "dmg", "iso", "pkg", "gz", "tar", "xz": return "archivebox"
        case "pdf", "txt", "pages", "docx", "key", "md": return "doc.text"
        default: return "doc"
        }
    }

    // MARK: Protection

    /// Why a row cannot be selected: a short badge.
    static func protectionBadge(_ node: MapNode) -> String? {
        if let reason = node.protection { return protection(reason) }
        if node.cloud == .synced { return L("iCloud 동기화", "iCloud sync") }
        if node.cloud == .dataless || node.kind.contains(.dataless) { return L("iCloud에만 있음", "iCloud only") }
        if node.kind.contains(.protected) { return L("보호됨", "Protected") }
        if node.extra.contains(.containsProtected) { return L("보호된 항목 포함", "Contains protected items") }
        if node.extra.contains(.insidePackage) { return L("패키지 내부", "Inside package") }
        return nil
    }

    static func protection(_ reason: ProtectionReason) -> String {
        switch reason {
        case .systemVolume: L("시스템 볼륨", "System volume")
        case .sipRestricted: L("macOS 보호", "macOS protection")
        case .noUnlink: L("삭제 잠금", "Deletion locked")
        case .rootOwned: L("시스템 소유", "System-owned")
        case .denylisted: L("보호된 위치", "Protected location")
        case .cloudSynced: L("iCloud 동기화", "iCloud sync")
        case .userContainerRoot: L("기본 폴더", "Standard folder")
        case .ownData: L("Glint 파일", "Glint files")
        case .mountPoint: L("다른 볼륨", "Other volume")
        case .unreadable: L("읽을 수 없음", "Unreadable")
        case .synthetic: L("계산된 공간", "Measured")
        case .containsProtected: L("보호된 항목 포함", "Contains protected items")
        case .ignoredByUser: L("무시 목록", "Ignore List")
        case .insidePackage: L("패키지 내부", "Inside package")
        case .notDownloaded: L("iCloud에만 있음", "iCloud only")
        case .viewOnlyVolume: L("보기 전용 볼륨", "View-only volume")
        }
    }

    /// A sentence for the info popover.
    static func protectionSentence(_ reason: ProtectionReason) -> String {
        switch reason {
        case .systemVolume: L("봉인된 시스템 볼륨이라 고를 수 없어요.", "Sealed system volume. Selection blocked.")
        case .sipRestricted: L("macOS가 보호하는 항목이라 고를 수 없어요.", "Protected by macOS. Selection blocked.")
        case .noUnlink: L("삭제 잠금이 걸려 있어 고를 수 없어요.", "Deletion locked. Selection blocked.")
        case .rootOwned: L("시스템이 소유한 항목이라 고를 수 없어요.", "System-owned. Selection blocked.")
        case .denylisted: L("Glint가 보호하는 위치라 고를 수 없어요.", "Protected by Glint. Selection blocked.")
        case .cloudSynced: L("iCloud와 동기화되는 항목은 보기만 할 수 있어요.", "Synced iCloud items are view-only.")
        case .userContainerRoot: L("기본 폴더 자체는 옮기지 않아요. 안으로 들어가 골라 주세요.", "Open this standard folder to select its contents.")
        case .ownData: L("Glint가 쓰는 파일이에요.", "Used by Glint.")
        case .mountPoint: L("다른 볼륨이에요. 그 볼륨을 따로 스캔해 주세요.", "Scan this volume separately.")
        case .unreadable: L("읽을 수 없어 크기만 보여요.", "Unreadable. Size only.")
        case .synthetic: L("파일이 아니라 계산한 공간이에요.", "Calculated space only.")
        case .containsProtected: L("안에 보호된 항목이 있어 통째로 옮기지 않아요. 안으로 들어가 골라 주세요.", "Contains protected items. Open the folder to choose files individually.")
        case .ignoredByUser: L("무시 목록에 있어 고를 수 없어요.", "Ignored items cannot be selected.")
        case .insidePackage: L("앱이나 문서 패키지의 일부라 따로 옮기지 않아요.", "Package contents cannot be moved individually.")
        case .notDownloaded: L("iCloud에만 있어 여기서 지우면 모든 기기에서 사라져요.", "Deleting this iCloud-only item would remove it from all devices.")
        case .viewOnlyVolume: L("보기 전용 볼륨이에요.", "View-only volume.")
        }
    }

    // MARK: Refusals

    /// Why the review left an item out (Refusal → Korean sentence, "-요").
    static func refusal(_ r: Refusal) -> String {
        switch r {
        case .notBeneathRoot: L("홈 폴더(또는 고른 볼륨) 밖이라 여기서는 옮기지 않아요", "Outside your home folder or selected volume. Left in place.")
        case .isRoot: L("시작 폴더 자체는 옮기지 않아요", "The scan root cannot be moved")
        case .symlinkInPath: L("경로에 바로가기(심볼릭 링크)가 있어요", "Path contains a symbolic link")
        case .crossesVolume: L("다른 볼륨에 걸쳐 있어요", "Crosses volumes")
        case .sealedSystemVolume: L("봉인된 시스템 볼륨이에요", "Sealed system volume")
        case .sipRestricted: L("macOS가 보호하는 항목이에요", "Protected by macOS")
        case .noUnlinkFlag: L("삭제 잠금이 걸려 있어요", "Deletion locked")
        case .immutable: L("변경할 수 없게 잠겨 있어요", "Locked against changes")
        case .denylisted: L("Glint가 보호하는 위치예요", "Protected by Glint")
        case .protectedUserData("trashHistory"): L("최근 휴지통 항목이거나 기록이 불완전해요", "Recent Trash item or incomplete history")
        case .protectedUserData("cleanupPreset"): L("현재 정리 방식에서 보호돼요", "Protected by the cleanup preset")
        case .protectedUserData: L("사진·음악 보관함 같은 사용자 데이터예요", "Personal data such as photo or music libraries")
        case .containsProtected(let path): L("안에 보호된 항목이 있어요 (\(tail(path)))", "Contains protected items (\(tail(path)))")
        case .containsIgnored(let path): L("안에 무시 목록 항목이 있어요 (\(tail(path)))", "Contains ignored items (\(tail(path)))")
        case .otherOwner: L("다른 사용자 소유예요", "Owned by another user")
        case .hardLinked: L("하드 링크라 옮겨도 공간이 늘지 않아요", "Moving this hard link won’t free space")
        case .changed: L("스캔한 뒤에 바뀌었어요. 다시 계산해 주세요", "Changed since scan. Recalculate.")
        case .volumeChanged: L("볼륨이 바뀌었어요. 다시 계산해 주세요", "Volume changed. Recalculate.")
        case .vanished: L("이미 없어요", "Already gone")
        case .busy: L("사용 중이에요", "In use")
        case .ownerRunning(let app): L("\(app) 실행 중이에요", "\(app) running")
        case .planExpired: L("확인한 지 오래됐어요. 다시 계산해 주세요", "Review expired. Recalculate.")
        case .notDownloaded: L("iCloud에만 있어 여기서 지울 수 없어요", "Cloud-only items cannot be removed here")
        case .cloudConfirmationMissing: L("iCloud 항목은 따로 확인이 필요해요", "iCloud items require separate review")
        case .cloudSynced: L("iCloud와 동기화되는 항목은 보기만 할 수 있어요", "Synced iCloud items are view-only")
        case .insidePackage: L("앱이나 문서 패키지의 일부예요", "Part of an app or document package")
        case .viewOnlyVolume: L("보기 전용 볼륨이에요", "View-only volume")
        case .redirectedRoot: L("다른 위치로 연결된 폴더예요", "Folder links elsewhere")
        case .privilegedTargetNotAllowed: L("관리자 권한이 필요한 위치예요", "Location requires admin access")
        case .outsideTestFixture: L("테스트 범위 밖이에요", "Outside test area")
        case .needsFullDiskAccess: L("전체 디스크 접근 권한이 필요해요", "Full Disk Access required")
        case .readOnlyVolume: L("읽기 전용 볼륨이에요", "Read-only volume")
        case .ownData: L("Glint가 쓰는 파일이에요", "Used by Glint")
        case .ignoredByUser: L("무시 목록에 있어요", "On Ignore List")
        case .systemApp: L("macOS 기본 앱이에요", "Built-in macOS app")
        case .posix(let code): L("확인하지 못했어요 (오류 \(code))", "Check failed (error \(code))")
        }
    }

    /// Why a run left an item where it was.
    static func failure(_ result: DisposalItemResult) -> String {
        switch result.failure {
        case .refused(let r)?: refusal(r)
        case .partial(let remaining, _, _)?: L("일부만 옮겼어요 · 남은 항목 \(count(remaining))개", "Partly moved · \(count(remaining)) items left")
        case .error(let e)?: error(e)
        case nil: result.outcome == .skipped ? L("건너뛰었어요", "Skipped") : L("옮기지 못했어요", "Couldn’t move")
        }
    }

    static func error(_ e: GlintError) -> String {
        switch e {
        case .fullDiskAccessRequired: L("전체 디스크 접근 권한이 필요해요", "Full Disk Access required")
        case .permissionDenied: L("권한이 없어 옮기지 못했어요", "No permission to move")
        case .notFound: L("이미 없어요", "Already gone")
        case .volumeUnavailable, .volumeDisappeared: L("볼륨을 찾을 수 없어요", "Volume not found")
        case .blockedBySafetyPolicy(_, let r): refusal(r)
        case .trashUnsupported: L("이 볼륨에는 휴지통이 없어 옮기지 않았어요", "No Trash on this volume. Left in place.")
        case .needsAdministrator: L("관리자 권한이 필요해요", "Admin access required")
        case .toolFailed: L("도구가 실패했어요", "Tool failed")
        case .corruptStore: L("설정 파일이 손상됐어요", "Damaged configuration")
        case .ignoreListUnavailable: L("무시 목록을 읽지 못해 아무것도 옮기지 않았어요", "Can’t read Ignore List. Nothing moved.")
        case .nothingSelected: L("고른 항목이 없어요", "Nothing selected")
        case .staleFindings: L("확인한 지 오래됐어요. 다시 계산해 주세요", "Review expired. Recalculate.")
        case .posix(let code, _, _): L("옮기지 못했어요 (오류 \(code))", "Move failed (error \(code))")
        case .cancelled: L("취소했어요", "Canceled")
        }
    }

    static func scanFailure(_ f: ScanFailure) -> String {
        switch f {
        case .volumeDisappeared: L("스캔하던 볼륨이 사라졌어요. 다시 연결한 뒤 시작해 주세요.", "Volume disconnected. Reconnect and try again.")
        case .rootUnreadable: L("이 위치를 읽을 수 없어요. 전체 디스크 접근 권한을 확인해 주세요.", "Can’t read this location. Check Full Disk Access.")
        case .cancelled: L("스캔을 멈췄어요.", "Scan stopped.")
        }
    }

    // MARK: Volumes

    /// Deletion policy badge + reason for the target chooser.
    static func policy(_ p: VolumeDeletionPolicy) -> (badge: String, symbol: String, reason: String?) {
        switch p {
        case .allowed: (L("쓰기 가능", "Writable"), "checkmark.circle", nil)
        case .trashOnly: (L("휴지통만", "Trash only"), "trash", L("소유권을 쓰지 않는 볼륨이라 휴지통으로만 옮겨요", "Trash only. Ownership is disabled on this volume."))
        case .viewOnly(let r): (L("보기 전용", "View only"), "eye", viewOnly(r))
        }
    }

    static func viewOnly(_ r: ViewOnlyReason) -> String {
        switch r {
        case .readOnly: L("읽기 전용 볼륨이에요", "Read-only volume")
        case .network: L("네트워크 볼륨이에요", "Network volume")
        case .notLocal: L("이 Mac의 볼륨이 아니에요", "Not a local volume")
        case .dontBrowse: L("숨겨진 볼륨이에요", "Hidden volume")
        case .unsupportedFileSystem: L("지원하지 않는 파일 시스템이에요", "Unsupported file system")
        case .macOSInstall: L("다른 macOS가 설치된 볼륨이에요", "Another macOS installation")
        case .apfsRole: L("시스템 역할을 맡은 볼륨이에요", "System volume")
        case .timeMachine: L("Time Machine 백업이에요", "Time Machine backup")
        }
    }

    static func tail(_ path: String) -> String {
        let parts = path.split(separator: "/")
        return parts.suffix(2).joined(separator: "/")
    }
}
