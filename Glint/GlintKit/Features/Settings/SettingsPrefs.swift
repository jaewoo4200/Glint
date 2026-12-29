import Foundation
import GlintCore

/// The Settings-only keys moved into the shell's `PrefKey` (same raw values); the name stays for the Settings code.
public typealias SettingsPrefKey = PrefKey

/// Defaults and choices the Settings controls offer. The Clutter defaults match ClutterStore's fallbacks.
enum SettingsDefaults {
    static let largeFileThresholdMB = 100
    static let oldFileMonths = 12
    static let unusedAppDays = 180
    static let lowSpaceThresholdGB = 20
    static let trashSizeThresholdGB = 5

    static let largeFileChoicesMB = [50, 100, 250, 500, 1_000, 5_000]
    static let oldFileChoicesMonths = [3, 6, 12, 24]
    static let unusedAppChoicesDays = [90, 180, 365]
    static let lowSpaceChoicesGB = [5, 10, 20, 50, 100]
    static let trashSizeChoicesGB = [1, 2, 5, 10, 20]

    /// The fixed choices plus the stored value when it is none of them (a value written elsewhere stays visible).
    static func choices(_ fixed: [Int], including current: Int) -> [Int] {
        fixed.contains(current) ? fixed : (fixed + [current]).sorted()
    }

    static func megabytesText(_ mb: Int) -> String {
        mb >= 1_000 && mb % 1_000 == 0 ? "\(mb / 1_000) GB" : "\(mb) MB"
    }

    static func monthsText(_ months: Int) -> String {
        months >= 12 && months % 12 == 0 ? L("\(months / 12)년", "\(months / 12) years") : L("\(months)개월", "\(months) months")
    }
}

/// The junk catalog in Settings › 스캔 범위 and the ignore list's category rules. Names come from CleanupCopy (the
/// Cleanup module's copy) so a category reads the same on every screen (DESIGN.md §12); this file adds only the short
/// "what is inside" line a settings row needs.
enum SettingsCatalogText {
    static func groupName(_ group: String) -> String { CleanupCopy.groupTitle(group) }

    static func name(_ id: String) -> String { CleanupCopy.categoryTitle(id) }

    /// A few words on what the category holds, for the row under the name. One entry per catalog id
    /// (`SettingsStoreTests` fails when a catalog id has none).
    static func contents(_ id: String) -> String? {
        switch id {
        case "browserChrome", "browserEdge", "browserBrave", "browserVivaldi", "browserArc", "browserChromium", "browserOpera":
            L("네트워크·코드·GPU·셰이더 캐시. 쿠키·암호·방문 기록 제외", "Network, code, GPU and shader caches. Excludes cookies, passwords and history.")
        case "browserFirefox": L("프로필의 cache2 네트워크 캐시. 쿠키·암호·방문 기록 제외", "Profile cache2 network cache. Excludes cookies, passwords and history.")
        case "browserSafari": L("Safari 캐시 폴더. 전체 디스크 접근 필요", "Safari caches · Full Disk Access required")
        case "userCaches": L("앱이 다시 만드는 임시 파일", "Regenerable temporary files")
        case "userLogs": L("앱과 시스템이 남긴 기록 파일", "App and system logs")
        case "savedState": L("앱을 다시 열 때 창 배치를 되살리는 파일", "Saved window layouts")
        case "httpStorages": L("앱 안 웹 화면의 쿠키와 저장 데이터", "In-app web cookies and storage")
        case "brokenPreferences": L("읽을 수 없게 된 설정 파일", "Unreadable preference files")
        case "brokenLaunchAgents": L("지운 앱을 가리키는 시작 항목", "Startup entries for removed apps")
        case GlintJunkCatalog.brokenLoginItemsID: L("가리키는 앱이 사라진 로그인 항목 · 등록만 해제", "Missing app targets · Unregister only")
        case "xcodeDerivedData": L("Xcode 빌드 데이터", "Xcode build data")
        case "xcodeArchives": L("배포 기록", "Release archives")
        case "xcodeDeviceSupport": L("연결했던 기기의 디버그 기호", "Debug symbols from devices")
        case "simulatorCaches": L("시뮬레이터가 다시 만드는 캐시", "Regenerable simulator caches")
        case "xcodePreviews": L("미리보기용 시뮬레이터 데이터", "Simulator preview data")
        case "xctestDevices": L("테스트가 만든 임시 시뮬레이터", "Temporary test simulators")
        case "xcodeSimulators": L("런타임이 사라져 켤 수 없는 시뮬레이터", "Simulators missing their runtimes")
        case "simulatorRuntimes": L("Xcode가 쓸 수 없다고 보고한 런타임", "Runtimes Xcode reports as unavailable")
        case "xcodeDocumentationCache": L("문서 뷰어가 다시 내려받는 캐시", "Downloadable documentation cache")
        case "xcodeDeviceLogs": L("연결했던 기기에서 가져온 로그", "Logs from connected devices")
        case "devHomebrew": L("내려받은 설치 파일", "Downloaded installers")
        case "devNode": L("Bun · Deno · Playwright 포함", "Includes Bun, Deno and Playwright")
        case "devPython": L("파이썬 패키지 캐시", "Python package caches")
        case "devRust": L("Rust 레지스트리와 git 사본", "Rust registry and Git copies")
        case "devGo": L("빌드와 모듈 캐시", "Build and module caches")
        case "devJVM": L("빌드 캐시와 래퍼 배포판", "Build caches and wrapper distributions")
        case "devApple": L("의존성 캐시", "Dependency caches")
        case "devEditors": "VS Code · Cursor · JetBrains"
        case "devContainers": L("컨테이너 도구의 캐시와 로그", "Container tool caches and logs")
        case "devAI": "Ollama · LM Studio"
        case "devModelDownloads": L("내려받은 모델과 데이터셋", "Downloaded models and datasets")
        case "devPackageStores": L("Dart · mise 포함", "Includes Dart and mise")
        case "userTrash": L("내 휴지통", "My Trash")
        case "volumeTrash": L("연결된 디스크의 휴지통", "Trash on connected disks")
        case "mailDownloads": L("메일에서 열어 본 첨부 파일 사본", "Copies of attachments opened in Mail")
        case "iosBackups": L("Finder로 만든 기기 백업", "Finder device backups")
        case "systemCaches": L("/Library/Caches · 관리자 헬퍼 필요", "/Library/Caches · Admin helper required")
        case "systemLogs": L("/Library/Logs · asl 로그 · 관리자 헬퍼 필요", "/Library/Logs · ASL logs · Admin helper required")
        case "electronCaches": L("Electron 앱의 Cache · Code Cache · GPUCache", "Electron Cache, Code Cache and GPUCache")
        case "icloudTrash": L("iCloud Drive에서 지운 항목 · 비우면 모든 기기에서 지워짐", "Deleted iCloud Drive items · Emptying deletes on all devices")
        case "localSnapshots": L("날짜별 스냅샷 · 지우면 되돌릴 수 없음 · 점검에서는 빠짐", "Dated snapshots · Permanent deletion · Excluded from Checkup")
        default: nil
        }
    }

    /// "무엇이 들어 있나 · 어떻게 지우나" for one catalog category (the safety copy set, DESIGN.md §12.1).
    static func detail(for def: JunkCategoryDefinition) -> String {
        var parts: [String] = []
        if let contents = contents(def.id) { parts.append(contents) }
        if CleanupCopy.neverAutoSelects(def) {
            parts.append(L("자동 선택 안 함", "Not preselected"))
        } else if case .moveToTrash = def.disposal {
            parts.append(L("휴지통으로 옮김", "Move to Trash"))
        } else if def.risk == .low {
            parts.append(L("다시 생성되는 파일", "Regenerable files"))
        }
        if def.requiresFullDiskAccess { parts.append(L("전체 디스크 접근 필요", "Full Disk Access required")) }
        return parts.joined(separator: " · ")
    }
}
