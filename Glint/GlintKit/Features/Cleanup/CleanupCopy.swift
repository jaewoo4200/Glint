import Foundation
import GlintCore

/// Korean copy of the Cleanup module (DESIGN.md §12.1): group and category names, symbols, the one-line reason per
/// catalog category (why it is safe, what it leaves alone), item badges and why an item was not disposed.
/// Data only; the store exposes it, screens never hard-code a category name.
enum CleanupCopy {
    // MARK: Groups

    static func groupTitle(_ id: String) -> String {
        switch id {
        case GlintJunkCatalog.Group.userJunk: L("시스템 정크", "System junk")
        case GlintJunkCatalog.Group.developer: L("Xcode 정크", "Xcode junk")
        case GlintJunkCatalog.Group.devCaches: L("개발자 캐시", "Developer caches")
        case GlintJunkCatalog.Group.trash: L("휴지통", "Trash")
        case GlintJunkCatalog.Group.appData: L("메일 · 기기 백업", "Mail · Backups")
        case GlintJunkCatalog.Group.system: L("시스템 캐시 · 로그", "System caches · Logs")
        default: id
        }
    }

    static func groupSymbol(_ id: String) -> String {
        switch id {
        case GlintJunkCatalog.Group.userJunk: "internaldrive"
        case GlintJunkCatalog.Group.developer: "hammer"
        case GlintJunkCatalog.Group.devCaches: "terminal"
        case GlintJunkCatalog.Group.trash: "trash"
        case GlintJunkCatalog.Group.appData: "paperclip"
        case GlintJunkCatalog.Group.system: "lock.shield"
        default: "folder"
        }
    }

    /// What a group reads, for the idle scope list: the short names of its categories in this order, each shown only
    /// while one of its categories is switched on (DESIGN.md §12.1: the copy never names an area the scan skips).
    static func groupScopeParts(_ id: String) -> [(label: String, categories: [String])] {
        switch id {
        case GlintJunkCatalog.Group.userJunk:
            [(L("앱 캐시", "App caches"), ["userCaches", "electronCaches"]), (L("로그", "Logs"), ["userLogs"]), (L("깨진 설정", "Broken settings"), ["brokenPreferences", "brokenLaunchAgents", GlintJunkCatalog.brokenLoginItemsID]),
             (L("브라우저 캐시", "Browser caches"), GlintJunkCatalog.browserCaches.map(\.id)),
             (L("창 상태", "Window state"), ["savedState"]), (L("웹 저장소", "Web storage"), ["httpStorages"])]
        case GlintJunkCatalog.Group.developer:
            [("DerivedData", ["xcodeDerivedData"]), (L("기기 지원", "Device support"), ["xcodeDeviceSupport"]),
             (L("시뮬레이터", "Simulators"), ["simulatorCaches", "xcodeSimulators", "simulatorRuntimes", "xcodePreviews", "xctestDevices"]),
             (L("아카이브", "Archives"), ["xcodeArchives"]), (L("문서 캐시", "Document cache"), ["xcodeDocumentationCache"]), (L("기기 로그", "Device logs"), ["xcodeDeviceLogs"])]
        case GlintJunkCatalog.Group.devCaches:
            [("Homebrew", ["devHomebrew"]), ("npm", ["devNode"]), ("pip", ["devPython"]), ("Gradle", ["devJVM"]),
             ("Cargo", ["devRust"]), ("Go", ["devGo"]), ("CocoaPods", ["devApple"]), (L("편집기", "Editors"), ["devEditors"]),
             ("Docker", ["devContainers"]), (L("AI 도구", "AI tools"), ["devAI"]), (L("모델", "Models"), ["devModelDownloads"]),
             ("Maven", ["devPackageStores"])]
        case GlintJunkCatalog.Group.trash:
            [(L("내 휴지통", "My Trash"), ["userTrash"]), (L("외장 디스크 휴지통", "External Trash"), ["volumeTrash"]), (L("iCloud 휴지통", "iCloud Trash"), ["icloudTrash"])]
        case GlintJunkCatalog.Group.appData:
            [(L("메일 첨부 파일", "Mail attachments"), ["mailDownloads"]), (L("iOS 기기 백업", "iOS backups"), ["iosBackups"])]
        case GlintJunkCatalog.Group.system:
            [(L("관리자 소유 캐시", "Admin-owned cache"), ["systemCaches"]), (L("시스템 로그", "System logs"), ["systemLogs"]), (L("로컬 스냅샷", "Local snapshots"), ["localSnapshots"])]
        default: []
        }
    }

    /// The idle scope line of a group from the categories the next scan reads: at most `limit` short names, in the
    /// table's order ("앱 캐시 · 로그" while the broken items stay off, "· 깨진 설정" once one of them is on).
    static func groupDetail(_ id: String, enabled: Set<String>, limit: Int = 4) -> String {
        let parts = groupScopeParts(id).filter { part in part.categories.contains(where: enabled.contains) }
        let labels = parts.prefix(limit).map(\.label)
        if !labels.isEmpty { return labels.joined(separator: " · ") }
        // A category this table does not name yet: its own title.
        return enabled.sorted().map(categoryTitle).prefix(limit).joined(separator: " · ")
    }

    // MARK: Categories

    private struct Entry {
        let title: String
        let symbol: String
        let description: String
    }

    private static let browserCacheDescription = L("다시 내려받을 수 있는 브라우저 캐시만 살펴봐요. 쿠키·암호·방문 기록은 포함하지 않아요. 브라우저가 종료되어 있고 하루 이상 바뀌지 않은 캐시만 자동으로 골라요.", "Only downloadable caches for closed browsers left unchanged for a day are preselected. Cookies, passwords and history are excluded.")

    private static let entries: [String: Entry] = [
        "browserChrome": Entry(title: L("Chrome 캐시", "Chrome cache"), symbol: "globe", description: browserCacheDescription),
        "browserEdge": Entry(title: L("Edge 캐시", "Edge cache"), symbol: "globe", description: browserCacheDescription),
        "browserBrave": Entry(title: L("Brave 캐시", "Brave cache"), symbol: "globe", description: browserCacheDescription),
        "browserVivaldi": Entry(title: L("Vivaldi 캐시", "Vivaldi cache"), symbol: "globe", description: browserCacheDescription),
        "browserChromium": Entry(title: L("Chromium 캐시", "Chromium cache"), symbol: "globe", description: browserCacheDescription),
        "browserOpera": Entry(title: L("Opera 캐시", "Opera cache"), symbol: "globe", description: browserCacheDescription),
        "browserArc": Entry(title: L("Arc 캐시", "Arc cache"), symbol: "globe", description: browserCacheDescription),
        "browserFirefox": Entry(title: L("Firefox 캐시", "Firefox cache"), symbol: "globe", description: browserCacheDescription),
        "browserSafari": Entry(title: L("Safari 캐시", "Safari cache"), symbol: "globe", description: browserCacheDescription),
        "userCaches": Entry(title: L("사용자 캐시", "User caches"), symbol: "archivebox",
                            description: L("앱이 빨리 열리려고 저장해 둔 임시 파일이에요. 지우면 필요할 때 다시 만들어요. 실행 중인 앱과 Apple 캐시는 고르지 않아요.", "Apps regenerate these temporary files. Running apps and Apple caches are excluded.")),
        "userLogs": Entry(title: L("사용자 로그", "User logs"), symbol: "doc.text",
                          description: L("앱이 남긴 기록 파일이에요. 최근 7일 안에 바뀐 로그와 실행 중인 앱의 로그는 고르지 않아요.", "Excludes logs from running apps and logs modified in the last seven days.")),
        "savedState": Entry(title: L("저장된 창 상태", "Saved window state"), symbol: "macwindow",
                            description: L("앱이 마지막 창 배치를 기억하는 파일이에요. 지우면 창이 처음 상태로 열려서 자동으로 고르지 않아요.", "Deleting saved window layouts resets windows. Select manually.")),
        "httpStorages": Entry(title: L("웹 저장소", "Web storage"), symbol: "network",
                              description: L("앱이 쓰는 웹 쿠키와 저장소예요. 지우면 다시 로그인해야 할 수 있어서 자동으로 고르지 않아요.", "Deleting web cookies and storage may sign you out. Select manually.")),
        "brokenPreferences": Entry(title: L("깨진 환경설정", "Broken preferences"), symbol: "slider.horizontal.3",
                                   description: L("읽을 수 없게 된 설정 파일이에요. 휴지통으로 옮겨서 되돌릴 수 있어요. Apple 설정은 고르지 않아요.", "Unreadable preferences can be restored from Trash. Apple preferences are excluded.")),
        "brokenLaunchAgents": Entry(title: L("깨진 로그인 항목", "Broken login items"), symbol: "power",
                                    description: L("지운 앱을 가리키는 시작 항목이에요. 휴지통으로 옮겨서 되돌릴 수 있어요. Apple 항목은 고르지 않아요.", "Startup entries for removed apps go to Trash. Apple items are excluded.")),
        GlintJunkCatalog.brokenLoginItemsID: Entry(
            title: L("대상이 없는 로그인 항목", "Missing login targets"), symbol: "rectangle.portrait.and.arrow.right",
            description: L("로그인할 때 열도록 등록했지만 가리키는 앱이 사라진 항목이에요. 등록만 해제하고 파일은 건드리지 않아요. 외장 디스크가 빠져 있는 앱은 넣지 않아요. 자동으로 고르지 않아요.", "Unregister missing apps without changing files. Disconnected external apps are excluded. Select manually.")),
        "xcodeDerivedData": Entry(title: "DerivedData", symbol: "hammer",
                                  description: L("빌드하면 다시 만들어지는 파일이에요. Xcode가 실행 중이면 건너뛰어요.", "Rebuilt on the next build. Skipped while Xcode is running.")),
        "xcodeArchives": Entry(title: L("Xcode 아카이브", "Xcode archives"), symbol: "archivebox",
                               description: L("아카이브는 배포 기록이라 직접 고르세요. 고르면 휴지통으로 옮겨요.", "Select release archives manually. They move to Trash.")),
        "xcodeDeviceSupport": Entry(title: L("기기 지원 파일", "Device support files"), symbol: "iphone",
                                    description: L("기기를 다시 연결하면 받을 수 있는 파일이에요. 최근 90일 안에 쓴 것은 고르지 않아요.", "Reconnecting the device restores these files. Items used in the last 90 days are excluded.")),
        "simulatorCaches": Entry(title: L("시뮬레이터 캐시", "Simulator caches"), symbol: "ipad.and.iphone",
                                 description: L("시뮬레이터가 다시 만드는 캐시예요. 시뮬레이터가 실행 중이면 건너뛰어요. 기기와 앱 데이터는 건드리지 않아요.", "Regenerable Simulator cache. Devices and app data are excluded. Skipped while Simulator runs.")),
        "xcodePreviews": Entry(title: L("SwiftUI 미리보기", "SwiftUI previews"), symbol: "rectangle.on.rectangle",
                               description: L("미리보기용 시뮬레이터 데이터예요. 다음 미리보기 때 다시 만들어요.", "Preview simulator data is rebuilt on the next preview.")),
        "xctestDevices": Entry(title: L("테스트 기기", "Test devices"), symbol: "checkmark.seal",
                               description: L("테스트가 만든 임시 시뮬레이터예요. 다음 테스트 때 다시 만들어요.", "Temporary test simulators are recreated on the next test.")),
        "xcodeDocumentationCache": Entry(title: L("Xcode 문서 캐시", "Xcode documentation cache"), symbol: "book.closed",
                                         description: L("Xcode가 내려받은 개발 문서 캐시예요. 문서를 다시 열면 받아요. Xcode가 실행 중이면 건너뛰어요.", "Xcode downloads documentation again when opened. Skipped while Xcode runs.")),
        // "깨진", as the other entries that point at something gone: one line in the review column (§13).
        "xcodeSimulators": Entry(title: L("깨진 시뮬레이터", "Broken simulators"), symbol: "iphone.slash",
                                 description: L("런타임이 지워져 더는 켤 수 없는 시뮬레이터 기기예요. simctl로 지우고, 시뮬레이터가 실행 중이면 건너뛰어요.", "simctl removes simulator devices with missing runtimes. Skipped while Simulator runs.")),
        "simulatorRuntimes": Entry(title: L("쓸 수 없는 런타임", "Unavailable runtimes"), symbol: "square.stack.3d.down.right",
                                   description: L("Xcode가 더는 쓰지 못한다고 보고한 시뮬레이터 런타임이에요. 직접 골라 주세요. simctl이 지워요.", "Xcode reports these simulator runtimes as unusable. Select manually for removal with simctl.")),
        "xcodeDeviceLogs": Entry(title: L("iOS 기기 로그", "iOS logs"), symbol: "doc.text.magnifyingglass",
                                 description: L("연결했던 기기에서 가져온 로그와 충돌 기록이에요. 최근 30일 안에 바뀐 것은 고르지 않아요. Xcode가 실행 중이면 건너뛰어요.", "Device logs and crash reports. Excludes items modified in the last 30 days. Skipped while Xcode runs.")),
        "devHomebrew": Entry(title: "Homebrew", symbol: "mug",
                             description: L("내려받은 설치 파일 캐시예요. 필요하면 다시 받아요. 설치된 패키지는 건드리지 않고, brew가 실행 중이면 건너뛰어요.", "Download caches are rebuilt as needed. Installed packages are excluded. Skipped while brew runs.")),
        "devNode": Entry(title: "npm · Yarn", symbol: "shippingbox",
                         description: L("패키지 관리자 캐시예요. 다음 설치 때 다시 받아요. 프로젝트의 node_modules는 건드리지 않아요.", "Package caches are downloaded again as needed. Project node_modules are excluded.")),
        "devPython": Entry(title: "pip · uv · Poetry", symbol: "chevron.left.forwardslash.chevron.right",
                           description: L("파이썬 패키지 캐시예요. 다음 설치 때 다시 받아요. 가상 환경은 건드리지 않아요.", "Python package caches are downloaded again as needed. Virtual environments are excluded.")),
        "devRust": Entry(title: "Cargo", symbol: "gearshape.2",
                         description: L("Cargo 레지스트리 캐시예요. 다음 빌드 때 다시 받아요.", "Cargo retrieves registry caches on the next build.")),
        "devGo": Entry(title: L("Go 빌드 캐시", "Go build cache"), symbol: "bolt",
                       description: L("Go 빌드와 모듈 캐시예요. 다음 빌드 때 다시 만들어요.", "Go rebuilds its build and module caches at the next build.")),
        "devJVM": Entry(title: "Gradle", symbol: "cube",
                        description: L("Gradle 캐시와 래퍼 배포판이에요. 다음 빌드 때 다시 받아요. Java가 실행 중이면 건너뛰어요.", "Gradle downloads caches and wrapper distributions on the next build. Skipped while Java runs.")),
        "devApple": Entry(title: "CocoaPods · SwiftPM", symbol: "swift",
                          description: L("의존성 캐시예요. 다음 빌드 때 다시 받아요. Xcode가 실행 중이면 건너뛰어요.", "Dependencies are downloaded again on the next build. Skipped while Xcode is open.")),
        "devEditors": Entry(title: L("편집기 캐시", "Editor cache"), symbol: "curlybraces",
                            description: L("VS Code, Cursor, JetBrains의 캐시와 로그예요. 설정과 확장은 건드리지 않아요.", "VS Code, Cursor and JetBrains caches and logs. Settings and extensions are excluded.")),
        "devContainers": Entry(title: "Docker · OrbStack", symbol: "cube.transparent",
                               description: L("컨테이너 도구의 캐시와 로그예요. 이미지와 볼륨은 건드리지 않고, 실행 중이면 건너뛰어요.", "Container caches and logs. Images and volumes are excluded. Running tools are skipped.")),
        "devAI": Entry(title: L("AI 도구 로그", "AI tool logs"), symbol: "cpu",
                       description: L("Ollama와 LM Studio의 로그와 캐시예요. 내려받은 모델은 건드리지 않아요.", "Ollama and LM Studio logs and caches. Downloaded models are excluded.")),
        "devModelDownloads": Entry(title: L("Hugging Face 모델", "Hugging Face models"), symbol: "square.stack.3d.up",
                                   description: L("내려받은 모델과 데이터셋이에요. 다시 받으려면 오래 걸려서 직접 고르세요.", "Downloaded models and datasets can take time to download again. Select manually.")),
        "devPackageStores": Entry(title: L("Maven · NuGet 저장소", "Maven · NuGet repositories"), symbol: "books.vertical",
                                  description: L("내려받은 패키지 저장소예요. 다시 받으려면 오래 걸려서 직접 고르세요.", "Downloaded package repositories can take time to download again. Select manually.")),
        "userTrash": Entry(title: L("휴지통", "Trash"), symbol: "trash",
                           description: L("비운 휴지통은 되돌릴 수 없어요. 설정에서 켜지 않으면 자동으로 고르지 않고, Glint가 최근에 버린 항목도 고르지 않아요.", "Emptying Trash is permanent. Automatic selection requires opting in and excludes items recently trashed by Glint.")),
        "volumeTrash": Entry(title: L("외장 디스크 휴지통", "External Trash"), symbol: "externaldrive",
                             description: L("연결된 디스크의 휴지통이에요. 비우면 되돌릴 수 없어서 설정에서 켜야 자동으로 골라요.", "Emptying Trash on connected disks is permanent. Automatic selection requires opting in.")),
        "mailDownloads": Entry(title: L("메일 첨부 파일", "Mail attachments"), symbol: "paperclip",
                               description: L("메일에서 열어 본 첨부 파일 사본이에요. 원본은 메일에 남아 있어요. 30일 안에 연 것은 고르지 않고, 휴지통으로 옮겨요.", "Copies of Mail attachments go to Trash. Originals stay in Mail. Excludes items opened in the last 30 days.")),
        "iosBackups": Entry(title: L("iOS 기기 백업", "iOS backups"), symbol: "iphone.gen3",
                            description: L("기기 백업은 하나뿐일 수 있어서 자동으로 고르지 않아요. 고르면 휴지통으로 옮겨요.", "Device backups may be unique. Only backups you select go to Trash.")),
        "systemCaches": Entry(title: L("시스템 캐시", "System cache"), symbol: "lock.shield",
                              description: L("모든 사용자가 함께 쓰는 캐시예요. 관리자 헬퍼가 지우고, 앱이 다시 만들어요. 자동으로 고르지 않아요.", "Shared caches require the admin helper. Apps rebuild them. Select manually.")),
        "systemLogs": Entry(title: L("시스템 로그", "System logs"), symbol: "doc.text.magnifyingglass",
                            description: L("시스템과 앱이 남긴 기록이에요. 관리자 헬퍼가 지워요. 진단 보고서는 건드리지 않고, 자동으로 고르지 않아요.", "Removing system and app logs requires the admin helper. Diagnostic reports are excluded. Select manually.")),
        "electronCaches": Entry(title: L("Electron 앱 캐시", "Electron cache"), symbol: "app.badge",
                                description: L("Slack, VS Code 같은 Electron 앱의 Cache · Code Cache · GPUCache 폴더만 살펴봐요. 앱이 다시 만들어요. 대화 기록과 설정은 건드리지 않고, 앱이 실행 중이면 건너뛰어요. 자동으로 고르지 않아요.", "Only the Cache, Code Cache and GPUCache folders of closed Electron apps are eligible. They can be rebuilt. Chats and preferences are excluded. Select manually.")),
        "icloudTrash": Entry(title: L("iCloud 휴지통", "iCloud Trash"), symbol: "icloud",
                             description: L("iCloud Drive에서 지운 항목이에요. 비우면 모든 기기에서 지워지고 되돌릴 수 없어서 자동으로 고르지 않아요. iCloud에만 있는 항목은 이 Mac의 공간을 쓰지 않고, 내려받지 않으니 남을 수 있어요.", "Emptying iCloud Drive Trash permanently deletes items on every device. Select manually. Cloud-only items use no local space and may remain because they are not downloaded.")),
        "localSnapshots": Entry(title: L("Time Machine 로컬 스냅샷", "Time Machine local snapshots"), symbol: "clock.arrow.circlepath",
                                description: L("Time Machine이 이 Mac에 남긴 시점별 스냅샷이에요. 크기는 macOS가 알려 주지 않아서 날짜로 보여 드려요. 지우면 그 시점으로 되돌릴 수 없어서 자동으로 고르지 않아요. 백업 디스크의 백업은 그대로예요.", "Local Time Machine snapshots are listed by date because macOS hides their sizes. Deletion removes that restore point. Select manually. Backup disks are untouched.")),
    ]

    static func categoryTitle(_ id: String) -> String { entries[id]?.title ?? id }
    static func categorySymbol(_ id: String) -> String { entries[id]?.symbol ?? "folder" }
    static func categoryDescription(_ id: String) -> String {
        entries[id]?.description ?? L("다시 만들어지는 파일만 미리 골라 두었어요.", "Only regenerable files are preselected.")
    }

    /// Categories whose files the owning app or tool makes again on its own (caches, logs, build products, previews),
    /// as their reasons above say. The confirm sheet says "앱이 다시 만드는 파일이라 바로 지워요" only when every
    /// permanently removed category is one of these (§12.1): 깨진 시뮬레이터 and 쓸 수 없는 런타임 are gone for good,
    /// 창 상태 and 웹 저장소 lose what they held, and the downloaded models and stores come back only on a long download.
    static let rebuiltByOwner: Set<String> = [
        "userCaches", "userLogs", "xcodeDerivedData", "xcodeDeviceSupport", "simulatorCaches", "xcodePreviews",
        "xctestDevices", "xcodeDocumentationCache", "devHomebrew", "devNode", "devPython", "devRust", "devGo", "devJVM",
        "devApple", "devEditors", "devContainers", "devAI", "systemCaches", "systemLogs", GlintJunkCatalog.electronCachesID,
    ]

    /// The confirmation sheets' line when a plan empties the iCloud trash (정리 and 점검 alike).
    static let icloudTrashWarning = L("iCloud 휴지통을 비우면 모든 기기에서 지워져요.", "Emptying iCloud Trash deletes items on all devices.")

    // MARK: Tool rows (no file behind them)

    /// A folder-less tool row (Time Machine snapshot, broken login item): the engine's synthetic candidate names no
    /// file, so it has no path to show, reveal or preview.
    static func isToolRow(_ item: JunkItem) -> Bool { item.candidate.root.canonicalPath.isEmpty }

    /// The second line of a broken login item when the entry no longer says where it pointed.
    static let loginItemTargetGone = L("가리키는 앱이 없어요", "Missing app")

    /// Where a broken login item pointed (the path the scan recorded), or that it points nowhere any more. nil for
    /// every other row.
    static func loginItemTarget(_ item: JunkItem) -> String? {
        guard isToolRow(item), item.category == GlintJunkCatalog.brokenLoginItemsID else { return nil }
        return item.detail.map(CleanupFormat.path) ?? loginItemTargetGone
    }

    /// The name a row shows: a snapshot by its date ("스냅샷 10. 21. 오전 9:30", as 성능 names it), anything else as
    /// the scan named it.
    @MainActor
    static func itemName(_ item: JunkItem) -> String {
        guard isToolRow(item), item.category == GlintJunkCatalog.localSnapshotsID, let date = item.modifiedAt else {
            return item.displayName
        }
        return L("스냅샷 ", "Snapshot ") + CleanupFormat.dateTime(date)
    }

    /// True when the catalog never smart-selects the category (left-column subtitle "자동 선택 안 함").
    static func neverAutoSelects(_ def: JunkCategoryDefinition?) -> Bool {
        guard let def else { return false }
        if def.risk == .high { return true }
        return def.smartSelect.contains { rule in
            switch rule {
            case .never, .recommendedOptIn: true
            default: false
            }
        }
    }

    // MARK: Item badges (review table)

    static func badge(for item: JunkItem) -> GlintBadgeSpec? {
        if item.candidate.cloud != .local { return GlintBadgeSpec(text: "iCloud", symbol: "icloud") }
        guard let reason = item.uncheckedReason else { return nil }
        switch reason {
        case .ownerRunning: return GlintBadgeSpec(text: L("실행 중", "Running"), symbol: "play.circle")
        case .tooRecent: return GlintBadgeSpec(text: L("최근 수정", "Recently edited"), symbol: "clock")
        case .highRisk: return GlintBadgeSpec(text: L("직접 선택", "Select manually"), symbol: "hand.raised")
        case .appleItem: return GlintBadgeSpec(text: L("Apple 항목", "Apple item"), symbol: nil)
        case .trashedByGlintRecently: return GlintBadgeSpec(text: L("최근에 버림", "Recently trashed"), symbol: "arrow.uturn.backward")
        case .expensiveToRebuild: return GlintBadgeSpec(text: L("다시 받기 오래 걸림", "Slow to download again"), symbol: "hourglass")
        case .userData: return GlintBadgeSpec(text: L("내 파일", "My files"), symbol: "person")
        case .restoredRecently: return GlintBadgeSpec(text: L("최근에 복원함", "Recently restored"), symbol: "arrow.uturn.backward")
        case .needsReview: return GlintBadgeSpec(text: L("직접 확인", "Review manually"), symbol: "eye")
        case .optInRequired: return GlintBadgeSpec(text: L("자동 선택 안 함", "Not preselected"), symbol: nil)
        case .redirectedRoot: return GlintBadgeSpec(text: L("다른 위치로 연결됨", "Points elsewhere"), symbol: "arrow.triangle.branch")
        case .notBroken: return GlintBadgeSpec(text: L("정상 파일", "Healthy file"), symbol: nil)
        }
    }

    // MARK: Disposal outcomes

    static func failureText(_ result: DisposalItemResult) -> String {
        switch result.failure {
        case .refused(let refusal)?:
            switch refusal {
            case .ownerRunning(let app):
                // A Latin name has no reliable reading ("Xcode", "Slack"): say "앱이" rather than guess the particle.
                return hasKnownFinal(app) ? L("\(app)\(josa(app, "이", "가")) 쓰고 있어서 건너뛰었어요", "In use by \(app). Skipped.") : L("\(app) 앱이 쓰고 있어서 건너뛰었어요", "In use by \(app). Skipped.")
            case .busy: return L("사용 중인 파일이 있어서 지우지 못했어요", "Files are in use")
            case .vanished: return L("이미 없어져서 건너뛰었어요", "Skipped because it is already gone")
            case .changed: return L("스캔한 뒤에 바뀌어서 건드리지 않았어요", "Changed after scanning. Left untouched.")
            case .planExpired: return L("스캔한 지 오래돼서 건너뛰었어요. 다시 스캔해 주세요", "Scan expired. Scan again.")
            case .ignoredByUser, .containsIgnored: return L("무시 목록에 있어서 건너뛰었어요", "Skipped because it is ignored")
            case .needsFullDiskAccess: return L("전체 디스크 접근 권한이 없어서 건너뛰었어요", "Skipped. Full Disk Access required")
            case .cloudSynced, .notDownloaded, .cloudConfirmationMissing: return L("iCloud 항목이라 건드리지 않았어요", "iCloud item left untouched")
            case .readOnlyVolume, .viewOnlyVolume: return L("읽기 전용 디스크라 지우지 못했어요", "Read-only disk")
            default: return L("안전 검사에서 막혀서 지우지 않았어요", "Blocked by a safety check")
            }
        case .error(let error)?:
            switch error {
            case .ignoreListUnavailable: return L("무시 목록을 읽지 못해서 아무것도 지우지 않았어요", "Ignore List unavailable. Nothing removed")
            case .permissionDenied: return L("권한이 없어서 지우지 못했어요", "No permission to remove")
            case .needsAdministrator: return L("관리자 권한이 필요해서 건너뛰었어요", "Skipped. Administrator access required")
            case .trashUnsupported: return L("이 디스크는 휴지통을 쓸 수 없어서 지우지 않았어요", "Trash unavailable on this disk. Nothing removed")
            case .posix(let code, let operation, _):
                if operation == "write" { return L("기록을 남기지 못해서 지우지 않았어요", "Skipped because history could not be saved") }
                return code == EACCES || code == EPERM ? L("권한이 없어서 지우지 못했어요", "No permission to remove") : L("오류가 나서 지우지 못했어요", "Removal error")
            default: return L("오류가 나서 지우지 못했어요", "Removal error")
            }
        case .partial(let remaining, _, let code)?:
            // Remover never enters a dataless (iCloud-only) entry; it reports one as EDEADLK.
            if code == EDEADLK { return L("iCloud에만 있는 파일 \(remaining)개는 그대로 두었어요", "Left \(remaining) cloud-only files untouched") }
            return L("파일 \(remaining)개가 사용 중이라 일부만 지웠어요", "Partly removed. \(remaining) files in use")
        case nil:
            return L("지우지 못했어요", "Couldn’t remove")
        }
    }

    /// 이/가, 을/를, 은/는, 과/와: picks by the last syllable's final consonant. A trailing number is read the
    /// Sino-Korean way ("9797" ends in 칠, "10" in 십, "2026" in 육: all take the final form; 2, 4, 5, 9 do not).
    /// Anything else (Latin names) counts as vowel-final; copy that cannot rely on that avoids the particle
    /// (`hasKnownFinal`).
    static func josa(_ word: String, _ withFinal: String, _ withoutFinal: String) -> String {
        guard let last = word.unicodeScalars.last else { return withoutFinal }
        if (0xAC00...0xD7A3).contains(last.value) {
            return (last.value - 0xAC00) % 28 == 0 ? withoutFinal : withFinal
        }
        if let digit = Int(String(last)), ("0"..."9").contains(String(last)) {
            // 영 / 십 · 백 · 천 · 만, 일, 삼, 육, 칠, 팔 end in a consonant; 이, 사, 오, 구 do not.
            return [0, 1, 3, 6, 7, 8].contains(digit) ? withFinal : withoutFinal
        }
        return withoutFinal
    }

    /// The word ends in a syllable or digit whose final consonant is known (so `josa` picks for certain).
    static func hasKnownFinal(_ word: String) -> Bool {
        guard let last = word.unicodeScalars.last else { return false }
        return (0xAC00...0xD7A3).contains(last.value) || ("0"..."9").contains(String(last))
    }
}
