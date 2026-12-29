// GlintFakes · SampleData: the believable sample Mac every fake, store test and preview shares.
//
// Public API:
//   SampleData            value type: clock start, user, file items, volumes, junk catalog, ignore list, running
//                         apps, tool rows, launchd jobs. `SampleData.standard` is the one sample; every field is a
//                         `var`, so a test can start from a tweaked copy (`FakeWorld(sample: modified)`).
//                         Its catalog is the real GlintJunkCatalog.catalog, and the tree fills the roots of the
//                         Cleanup categories (userCaches, userLogs, xcodeDerivedData, userTrash/volumeTrash,
//                         mailDownloads, the dev* caches, and the rest of the catalog with a few rows each).
//   SampleItem            one file system object (file, directory, package, symlink) with its own bytes.
//   SampleVolume, SampleRunningApp, SampleToolRow, SampleLaunchdJob   the rest of the sample machine.
//
// Sizes are stated once, on the items. A directory's `bytes` / `files` are the content not modelled as separate
// items (a cache folder's 3,400 files), so every total (junk rows, disk map nodes, volume usage, last-scan summaries)
// is a sum over the same items and they can never disagree. Home is "/Users/jaewoo", never the real one.
import Foundation
import GlintCore

/// One object of the sample file system.
public struct SampleItem: Sendable, Hashable {
    public enum Kind: String, Sendable, Hashable { case file, directory, package, symlink }

    /// Absolute and normalized ("/" separated, no trailing "/").
    public var path: String
    public var kind: Kind
    /// A file's allocated size; a directory's or package's content that has no items of its own.
    public var bytes: ByteCount
    /// Files in that unmodelled content (a file counts as 1 whatever this says).
    public var files: Int
    public var modified: Date
    public var created: Date
    public var ownerUID: UInt32
    public var cloud: CloudState
    /// st_flags (SF_RESTRICTED for the system folders).
    public var flags: UInt32
    /// 0 until the world assigns one; stays the same across a move into the Trash (same volume).
    public var inode: UInt64

    public init(path: String, kind: Kind, bytes: ByteCount = 0, files: Int = 0, modified: Date, created: Date? = nil,
                ownerUID: UInt32, cloud: CloudState = .local, flags: UInt32 = 0, inode: UInt64 = 0) {
        self.path = path
        self.kind = kind
        self.bytes = bytes
        self.files = files
        self.modified = modified
        self.created = created ?? modified   // written once and never edited unless a sample says otherwise
        self.ownerUID = ownerUID
        self.cloud = cloud
        self.flags = flags
        self.inode = inode
    }

    public var name: String { FakePath.name(path) }
    public var isContainer: Bool { kind == .directory || kind == .package }
}

/// A mounted volume of the sample Mac. Usage is derived from the items on it:
/// available = capacity − items − otherVolumes − unscanned, availableImportant = available + purgeable.
public struct SampleVolume: Sendable, Hashable {
    public var name: String
    public var mount: String
    public var identity: VolumeIdentity
    public var capacity: ByteCount
    /// Start-up disk only: VM, Preboot, Recovery and the other volumes of the APFS container.
    public var otherVolumes: ByteCount
    /// Space no scan sees (snapshots, hidden system data, file system metadata). Includes `purgeable`.
    public var unscanned: ByteCount
    public var purgeable: ByteCount
    public var isInternal: Bool
    public var isRemovable: Bool
    public var isReadOnly: Bool
    public var deletion: VolumeDeletionPolicy

    public init(name: String, mount: String, identity: VolumeIdentity, capacity: ByteCount, otherVolumes: ByteCount = 0,
                unscanned: ByteCount = 0, purgeable: ByteCount = 0, isInternal: Bool, isRemovable: Bool,
                isReadOnly: Bool = false, deletion: VolumeDeletionPolicy) {
        self.name = name
        self.mount = mount
        self.identity = identity
        self.capacity = capacity
        self.otherVolumes = otherVolumes
        self.unscanned = unscanned
        self.purgeable = purgeable
        self.isInternal = isInternal
        self.isRemovable = isRemovable
        self.isReadOnly = isReadOnly
        self.deletion = deletion
    }

    public var isStartup: Bool { mount == "/" }
    public var url: URL { URL(filePath: mount, directoryHint: .isDirectory) }
    /// Eligible for `RootSpec.mountedVolumeTrashes`: a writable, non-boot volume Disk Map may change.
    var hasEligibleTrash: Bool {
        guard !isStartup, !isReadOnly else { return false }
        if case .viewOnly = deletion { return false }
        return true
    }
}

public struct SampleRunningApp: Sendable, Hashable {
    public var bundleID: String
    public var name: String
    public var executableName: String

    public init(bundleID: String, name: String, executableName: String) {
        self.bundleID = bundleID
        self.name = name
        self.executableName = executableName
    }
}

/// One row behind a read-only tool listing (`ToolRunning.list`).
public struct SampleToolRow: Sendable, Hashable {
    public var listing: ToolListing
    public var device: SimulatorDevice
    public var bytes: ByteCount?

    public init(listing: ToolListing, device: SimulatorDevice, bytes: ByteCount?) {
        self.listing = listing
        self.device = device
        self.bytes = bytes
    }
}

public struct SampleLaunchdJob: Sendable, Hashable {
    public var domain: LaunchdDomain
    public var label: String
    public var plistPath: String
    /// Loaded with a live process (`launchctl print` shows a pid).
    public var isRunning: Bool

    public init(domain: LaunchdDomain, label: String, plistPath: String, isRunning: Bool = false) {
        self.domain = domain
        self.label = label
        self.plistPath = plistPath
        self.isRunning = isRunning
    }
}

public struct SampleData: Sendable {
    /// The fake clock's start: 2026-10-22 09:00 KST.
    public var reference: Date
    public var userName: String
    public var home: String
    public var uid: UInt32
    public var items: [SampleItem]
    public var volumes: [SampleVolume]
    public var catalog: [JunkCategoryDefinition]
    public var ignoreRules: [IgnoreRule]
    public var runningApps: [SampleRunningApp]
    public var toolRows: [SampleToolRow]
    public var launchdJobs: [SampleLaunchdJob]
    /// What `WorkspaceActions.chooseFolder()` answers (nil: the user cancels).
    public var chosenFolder: String?
    /// The running Glint.app (protected like the live app's own bundle).
    public var bundlePath: String
    /// Applications module: the installed apps as the catalog scan reports them (sizes from the tree), the launchd
    /// plists the library index parses, the package receipts, and what LaunchServices / the catalog cache know.
    public var apps: [InstalledApp] = []
    public var launchdPlists: [LaunchdJob] = []
    public var receipts = PkgReceiptIndex(receiptsDirModified: .distantPast, receipts: [])
    public var launchServicesKnownIDs: Set<BundleID> = []
    public var catalogLastSeen: [BundleID: Date] = [:]
    /// Performance module: SMAppService items inside app bundles, classic session login items, launchd's disabled list.
    public var appServices: [SampleAppService] = []
    public var classicLoginItems: [ClassicLoginItem] = []
    public var disabledLaunchdLabels: Set<String> = []
    /// Clutter module (SampleData+Clutter): picture fingerprints and browsers' records of unfinished downloads.
    public var imageFingerprints: [String: SampleImage] = [:]
    public var downloadRecords: [String: SampleDownloadRecord] = [:]
    /// Cleanup sources: the installed Electron apps behind `electronCaches`, and what each device backup's Info.plist
    /// says, by the backup folder's absolute path (a backup without an entry has no readable Info.plist).
    public var electronApps: [ElectronApp] = []
    public var deviceBackups: [String: DeviceBackupInfo] = [:]

    /// "~/Library" → "/Users/jaewoo/Library". Absolute paths pass through (normalized).
    public func path(_ path: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return FakePath.normalized(path)
    }

    public func daysAgo(_ days: Double) -> Date { reference.addingTimeInterval(-days * 86_400) }

    /// Glint's Application Support folder in the sample home (document URLs, error paths).
    public var supportDirectory: String { home + "/Library/Application Support/" + AppPaths.bundleID }
    public func supportFile(_ name: String) -> URL { URL(filePath: supportDirectory + "/" + name) }

    public static let standard: SampleData = makeStandard()
}

// MARK: - The standard sample

private struct SampleBuilder {
    let home: String
    let uid: UInt32
    let reference: Date
    var items: [SampleItem] = []

    func expand(_ path: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + path.dropFirst(1) }
        return path
    }

    func defaultOwner(_ path: String) -> UInt32 {
        path.hasPrefix(home + "/") || path == home || path.hasPrefix("/Volumes/") ? uid : 0
    }

    func date(_ days: Double) -> Date { reference.addingTimeInterval(-days * 86_400) }

    mutating func add(_ path: String, _ kind: SampleItem.Kind, _ bytes: ByteCount, files: Int, days: Double,
                      owner: UInt32?, cloud: CloudState, flags: UInt32 = 0) {
        let p = expand(path)
        items.append(SampleItem(path: p, kind: kind, bytes: bytes, files: kind == .file ? 1 : files, modified: date(days),
                                ownerUID: owner ?? defaultOwner(p), cloud: cloud, flags: flags))
    }

    mutating func dir(_ path: String, _ bytes: ByteCount = 0, files: Int = 0, days: Double = 30, owner: UInt32? = nil,
                      cloud: CloudState = .local, flags: UInt32 = 0) {
        add(path, .directory, bytes, files: files, days: days, owner: owner, cloud: cloud, flags: flags)
    }

    mutating func file(_ path: String, _ bytes: ByteCount, days: Double = 30, owner: UInt32? = nil,
                       cloud: CloudState = .local) {
        add(path, .file, bytes, files: 1, days: days, owner: owner, cloud: cloud)
    }

    mutating func pkg(_ path: String, _ bytes: ByteCount, files: Int, days: Double = 30, owner: UInt32? = nil) {
        add(path, .package, bytes, files: files, days: days, owner: owner, cloud: .local)
    }
}

extension SampleData {
    /// Slack (its folder holds all three caches; it is running), VS Code (Code/Cache belongs to devEditors, so only
    /// GPUCache is new) and Figma (no Application Support folder: contributes nothing).
    static func standardElectronApps() -> [ElectronApp] {
        [
            ElectronApp(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", appPath: "/Applications/Slack.app",
                        executableName: "Slack", supportFolderCandidates: ["Slack"]),
            ElectronApp(bundleID: "com.microsoft.VSCode", name: "Visual Studio Code",
                        appPath: "/Applications/Visual Studio Code.app", executableName: "Electron",
                        supportFolderCandidates: ["Code", "Visual Studio Code", "Electron"]),
            ElectronApp(bundleID: "com.figma.Desktop", name: "Figma", appPath: "/Applications/Figma.app",
                        executableName: "Figma", supportFolderCandidates: ["Figma"]),
        ]
    }

    static func makeStandard() -> SampleData {
        let reference = Date(timeIntervalSince1970: 1_792_627_200)
        let home = "/Users/jaewoo"
        let uid: UInt32 = 501
        var b = SampleBuilder(home: home, uid: uid, reference: reference)
        func daysAgo(_ d: Double) -> Date { reference.addingTimeInterval(-d * 86_400) }

        // System and shared folders (root-owned).
        b.dir("/System", 13_900_000_000, files: 420_000, days: 40, flags: UInt32(SF_RESTRICTED))
        b.dir("/Library", 6_100_000_000, files: 61_000, days: 12)
        b.dir("/Library/Developer/CoreSimulator/Volumes/iOS_23A343", 8_200_000_000, files: 12, days: 50)
        b.file("/Library/LaunchDaemons/com.docker.vmnetd.plist", 4_096, days: 80)
        b.dir("/private/var", 3_200_000_000, files: 41_000, days: 0.5)
        b.dir("/Users/Shared", 1_020_000_000, files: 820, days: 60)
        b.dir("/Users/Shared/Previously Relocated Items", 180_000_000, files: 96, days: 200)
        b.dir("/Volumes", days: 1)

        // Applications. App Store apps are root-owned, the rest belong to the user who dragged them in.
        b.pkg("/Applications/Xcode.app", 30_000_000, files: 4_000, days: 21)
        b.pkg("/Applications/KakaoTalk.app", 610_000_000, files: 2_900, days: 9)
        b.pkg("/Applications/Google Chrome.app", 1_380_000_000, files: 1_900, days: 3, owner: uid)
        b.pkg("/Applications/Slack.app", 520_000_000, files: 1_400, days: 11, owner: uid)
        b.pkg("/Applications/IntelliJ IDEA.app", 3_240_000_000, files: 9_800, days: 30, owner: uid)
        b.pkg("/Applications/Visual Studio Code.app", 690_000_000, files: 3_100, days: 6, owner: uid)
        b.pkg("/Applications/Docker.app", 2_050_000_000, files: 4_200, days: 18, owner: uid)
        b.pkg("/Applications/Figma.app", 480_000_000, files: 1_100, days: 25, owner: uid)
        b.pkg("/Applications/Spotify.app", 350_000_000, files: 900, days: 40, owner: uid)
        b.pkg("/Applications/Glint.app", 42_000_000, files: 120, days: 0.2, owner: uid)
        b.file("/Applications/Xcode.app/Contents/Info.plist", 12_288, days: 21)
        b.dir("/Applications/Xcode.app/Contents/Developer", 11_200_000_000, files: 280_000, days: 21)
        b.dir("/Applications/Xcode.app/Contents/Frameworks", 1_610_000_000, files: 29_000, days: 21)

        // ~/Desktop and ~/Documents sync with iCloud (Desktop & Documents Folders is on).
        b.dir("~/Desktop", days: 0.3, cloud: .synced)
        b.file("~/Desktop/스크린샷 2026-10-20 오후 3.12.45.png", 2_400_000, days: 2, cloud: .synced)
        b.file("~/Desktop/Screenshot 2026-10-18 at 09.41.02.png", 1_900_000, days: 4, cloud: .synced)
        b.pkg("~/Desktop/프로젝트 제안서.key", 184_000_000, files: 64, days: 7)
        b.dir("~/Desktop/영수증 모음", 320_000_000, files: 212, days: 15, cloud: .synced)
        b.dir("~/Documents", days: 1, cloud: .synced)
        b.pkg("~/Documents/업무/2026 하반기 계획.pages", 48_000_000, files: 22, days: 5)
        b.dir("~/Documents/업무/회의록", 120_000_000, files: 340, days: 1, cloud: .synced)
        b.file("~/Documents/업무/Glint 디자인 시안.fig", 210_000_000, days: 3, cloud: .synced)
        b.file("~/Documents/업무/앱 아이콘.sketch", 48_000_000, days: 33, cloud: .synced)
        b.dir("~/Documents/논문 초안", 1_100_000_000, files: 240, days: 9, cloud: .synced)
        b.file("~/Documents/세금 2025.pdf", 3_400_000, days: 160, cloud: .synced)
        b.file("~/Documents/아카이브 2023.zip", 0, days: 400, cloud: .dataless)

        // ~/Downloads: installers, a few large files, the odd small document.
        b.file("~/Downloads/Docker.dmg", 1_620_000_000, days: 45)
        b.file("~/Downloads/googlechrome.dmg", 231_000_000, days: 120)
        b.file("~/Downloads/Slack-4.46.101-macOS.dmg", 192_000_000, days: 60)
        b.file("~/Downloads/KakaoTalk_Mac.dmg", 148_000_000, days: 30)
        b.file("~/Downloads/JetBrains Toolbox-2.6.1.dmg", 312_000_000, days: 90)
        b.file("~/Downloads/node-v22.12.0.pkg", 86_000_000, days: 200)
        b.pkg("~/Downloads/Install macOS Tahoe.app", 17_200_000_000, files: 1_400, days: 14)
        b.file("~/Downloads/회의 녹화 2026-09-14.mov", 4_820_000_000, days: 38)
        b.file("~/Downloads/ubuntu-24.04.3-desktop-arm64.iso", 3_050_000_000, days: 75)
        b.file("~/Downloads/사진 백업 2025.zip", 6_340_000_000, days: 150)
        b.file("~/Downloads/견적서_v3.pdf", 1_200_000, days: 8)
        b.file("~/Downloads/Invoice-INV-2026-0912.pdf", 220_000, days: 40)
        b.file("~/Downloads/IMG_4821.HEIC", 3_100_000, days: 22)
        b.file("~/Downloads/메모.txt", 12_288, days: 5)
        b.file("~/Downloads/견적서_v3 (1).pdf", 1_200_000, days: 8)
        b.file("~/Downloads/오래된 설치 파일/VirtualBox-6.1.50.dmg", 120_000_000, days: 500)
        b.dir("~/Downloads/강의 자료", 910_000_000, files: 133, days: 70)

        // Media. Photos and Final Cut libraries are protected data stores (component suffix rules).
        b.file("~/Movies/가족 여행 2025/제주도 드론 4K.mp4", 7_240_000_000, days: 300)
        b.file("~/Movies/가족 여행 2025/공항.mov", 1_830_000_000, days: 301)
        b.dir("~/Movies/가족 여행 2025", 2_100_000_000, files: 410, days: 300)
        b.file("~/Movies/회의 녹화 2026-09-14 복사본.mov", 4_820_000_000, days: 36)
        b.file("~/Movies/졸업 영상 2019.mp4", 2_300_000_000, days: 1_800)
        b.pkg("~/Movies/Final Cut Projects.fcpbundle", 11_600_000_000, files: 5_200, days: 120)
        b.pkg("~/Pictures/Photos Library.photoslibrary", 42_300_000_000, files: 61_000, days: 0.5)
        b.dir("~/Pictures/Wallpapers", 640_000_000, files: 85, days: 200)
        b.pkg("~/Music/Music/Music Library.musiclibrary", 2_100_000_000, files: 2, days: 10)
        b.dir("~/Music/Music/Media", 5_400_000_000, files: 1_200, days: 10)

        // Projects and command-line developer caches.
        b.dir("~/Developer/glint", 1_180_000_000, files: 2_400, days: 0.1)
        b.dir("~/Developer/tidy", 940_000_000, files: 1_900, days: 15)
        b.dir("~/Developer/client-site/node_modules", 1_920_000_000, files: 41_000, days: 33)
        b.dir("~/Developer/client-site/src", 38_000_000, files: 610, days: 33)
        b.dir("~/.npm/_cacache/content-v2", 2_310_000_000, files: 18_400, days: 3)
        b.dir("~/.npm/_cacache/index-v5", 96_000_000, files: 9_100, days: 3)
        b.dir("~/.npm/_cacache/tmp", 4_000_000, files: 3, days: 3)
        b.dir("~/.gradle/caches/modules-2", 3_120_000_000, files: 21_000, days: 20)
        b.dir("~/.gradle/caches/transforms-4", 1_480_000_000, files: 12_600, days: 20)
        b.dir("~/.gradle/caches/8.10.2", 260_000_000, files: 1_800, days: 20)
        b.dir("~/.gradle/wrapper/dists", 410_000_000, files: 3_200, days: 60)
        b.dir("~/.cache/huggingface/hub", 6_800_000_000, files: 220, days: 30)
        b.dir("~/.m2/repository", 1_400_000_000, files: 9_800, days: 80)

        // The user's Trash.
        b.dir("~/.Trash", days: 6)
        b.file("~/.Trash/회의 녹화 (사본).mov", 1_210_000_000, days: 6)
        b.file("~/.Trash/old-invoices.zip", 84_000_000, days: 30)
        b.file("~/.Trash/Screenshot 2026-09-01 at 10.12.33.png", 2_200_000, days: 51)
        b.dir("~/.Trash/이전 버전 백업", 460_000_000, files: 1_240, days: 12)

        // ~/Library/Caches. Chrome keeps its cache under "Google"; Homebrew, CocoaPods, pip, Yarn, JetBrains ... belong to
        // the dev* categories (GlintJunkCatalog hides them from userCaches).
        b.dir("~/Library/Caches/com.apple.Safari", 412_000_000, files: 2_100, days: 0.1)
        b.dir("~/Library/Caches/com.apple.dt.Xcode", 512_000_000, files: 3_300, days: 1)
        b.dir("~/Library/Caches/Google/Chrome/Default/Cache", 1_420_000_000, files: 3_400, days: 0.05)
        b.dir("~/Library/Caches/com.google.SoftwareUpdate", 18_000_000, files: 40, days: 12)
        b.dir("~/Library/Caches/com.spotify.client", 2_140_000_000, files: 1_850, days: 9)
        b.dir("~/Library/Caches/com.tinyspeck.slackmacgap", 640_000_000, files: 920, days: 0.2)
        b.dir("~/Library/Caches/JetBrains", 3_380_000_000, files: 26_000, days: 2)
        b.dir("~/Library/Caches/com.microsoft.VSCode.ShipIt", 310_000_000, files: 4, days: 25)
        b.dir("~/Library/Caches/us.zoom.xos", 380_000_000, files: 640, days: 14)
        b.dir("~/Library/Caches/com.figma.Desktop", 890_000_000, files: 1_100, days: 4)
        b.dir("~/Library/Caches/com.microsoft.autoupdate.helper", 9_000_000, files: 12, days: 60, owner: 0)
        b.dir("~/Library/Caches/CloudKit", 64_000_000, files: 310, days: 1)
        b.dir("~/Library/Caches/" + AppPaths.bundleID, 3_000_000, files: 8, days: 0.2)
        b.dir("~/Library/Caches/Homebrew/downloads", 2_050_000_000, files: 64, days: 8)
        b.dir("~/Library/Caches/Homebrew/Cask", 1_260_000_000, files: 9, days: 8)
        b.dir("~/Library/Caches/Homebrew/api", 38_000_000, files: 6, days: 1)
        b.dir("~/Library/Caches/Homebrew/bootsnap", 12_000_000, files: 1_200, days: 8)
        b.dir("~/Library/Caches/CocoaPods/Pods", 1_740_000_000, files: 52_000, days: 40)
        b.dir("~/Library/Caches/pip/http-v2", 412_000_000, files: 2_900, days: 16)
        b.dir("~/Library/Caches/pip/wheels", 128_000_000, files: 140, days: 16)
        b.dir("~/Library/Caches/Yarn", 620_000_000, files: 8_800, days: 33)
        b.dir("~/Library/Caches/ms-playwright", 940_000_000, files: 2_100, days: 50)
        b.dir("~/Library/Caches/org.swift.swiftpm", 380_000_000, files: 1_600, days: 0.2)

        // ~/Library/Logs.
        b.file("~/Library/Logs/DiagnosticReports/Glint-2026-10-20-101522.ips", 380_000, days: 2)
        b.file("~/Library/Logs/DiagnosticReports/Slack-2026-10-12-091233.ips", 420_000, days: 10)
        b.file("~/Library/Logs/DiagnosticReports/Xcode-2026-09-30-174501.ips", 1_200_000, days: 22)
        b.dir("~/Library/Logs/JetBrains", 210_000_000, files: 380, days: 2)
        b.dir("~/Library/Logs/Homebrew", 48_000_000, files: 920, days: 8)
        b.dir("~/Library/Logs/zoom.us", 34_000_000, files: 52, days: 60)
        b.dir("~/Library/Logs/Docker Desktop", 152_000_000, files: 230, days: 15)
        b.dir("~/Library/Logs/CoreSimulator", 520_000_000, files: 1_700, days: 12)

        // Xcode and the simulators.
        b.dir("~/Library/Developer/Xcode/DerivedData/Glint-fqjzexkbhxwuvbcbmcmvbvdjdkqh", 2_870_000_000,
              files: 14_200, days: 0.1)
        b.dir("~/Library/Developer/Xcode/DerivedData/Tidy-bxqkzjgnhfmwrcdvtloaeypuisx", 1_940_000_000,
              files: 9_310, days: 40)
        b.dir("~/Library/Developer/Xcode/DerivedData/SwiftUIPlayground-axhgqkrwtyzmfbdcnplevujosi", 640_000_000,
              files: 2_150, days: 90)
        b.dir("~/Library/Developer/Xcode/DerivedData/ModuleCache.noindex", 1_210_000_000, files: 6_400, days: 0.1)
        b.dir("~/Library/Developer/Xcode/iOS DeviceSupport/iPhone17,1 26.0 (23A341)", 3_200_000_000, files: 1_920,
              days: 10)
        b.dir("~/Library/Developer/Xcode/iOS DeviceSupport/iPhone16,2 18.6 (22G86)", 2_900_000_000, files: 1_870,
              days: 160)
        b.pkg("~/Library/Developer/Xcode/Archives/2026-09-30/Glint 2026-09-30 14.22.xcarchive", 410_000_000,
              files: 1_204, days: 22)
        b.pkg("~/Library/Developer/Xcode/Archives/2026-07-14/Tidy 2026-07-14 10.05.xcarchive", 890_000_000,
              files: 2_100, days: 100)
        b.dir("~/Library/Developer/Xcode/UserData/Previews/Simulator Devices", 820_000_000, files: 6_100, days: 5)
        // 21.4 GB of devices in all, of which the two simulators simctl reports as unavailable (toolRows below) are
        // 6.4 GB; plus the root-owned disk image of the unusable iOS 17.5 runtime (Images/<id>.dmg, as simctl keeps it).
        b.dir("~/Library/Developer/CoreSimulator/Devices", 15_000_000_000, files: 151_000, days: 2)
        b.dir("~/Library/Developer/CoreSimulator/Devices/1F3A6C2E-8B4D-4E1F-9A7B-3C5D2E1F0A9B", 4_100_000_000, files: 38_000, days: 120)
        b.dir("~/Library/Developer/CoreSimulator/Devices/7C2D9E4F-1A3B-4C5D-8E6F-0A1B2C3D4E5F", 2_300_000_000, files: 21_000, days: 150)
        b.file("/Library/Developer/CoreSimulator/Images/A7D2E9C4-6B1F-4E8A-9D3C-2F5B8E1A7C6D.dmg", 7_400_000_000, days: 160, owner: 0)
        b.dir("~/Library/Developer/CoreSimulator/Caches/dyld", 1_100_000_000, files: 40, days: 12)

        // Application Support, including an iOS device backup (38.4 GB).
        b.dir("~/Library/Application Support/MobileSync/Backup/00008110-001A2B3C4D5E6F7A", 38_400_000_000,
              files: 52_000, days: 41)
        b.dir("~/Library/Application Support/Google/Chrome", 2_600_000_000, files: 9_000, days: 0.05)
        // Slack and VS Code are Electron apps (electronApps below): their Cache / Code Cache / GPUCache folders are
        // carved out of the folder's own bytes, so every total stays what it was.
        b.dir("~/Library/Application Support/Slack", 714_000_000, files: 660, days: 0.2)
        b.dir("~/Library/Application Support/Slack/Cache", 310_000_000, files: 1_200, days: 0.2)
        b.dir("~/Library/Application Support/Slack/Code Cache", 64_000_000, files: 400, days: 0.3)
        b.dir("~/Library/Application Support/Slack/GPUCache", 12_000_000, files: 40, days: 0.2)
        b.dir("~/Library/Application Support/Code", 432_000_000, files: 5_060, days: 6)
        b.dir("~/Library/Application Support/Code/GPUCache", 18_000_000, files: 40, days: 6)
        b.dir("~/Library/Application Support/Code/Cache", 210_000_000, files: 1_900, days: 1)
        b.dir("~/Library/Application Support/Code/CachedData", 160_000_000, files: 400, days: 6)
        b.dir("~/Library/Application Support/JetBrains", 1_900_000_000, files: 11_000, days: 2)
        b.dir("~/Library/Application Support/Spotify", 3_400_000_000, files: 1_200, days: 9)
        b.dir("~/Library/Application Support/AddressBook", 210_000_000, files: 900, days: 3)
        b.dir("~/Library/Application Support/CloudDocs", 120_000_000, files: 60, days: 0.5)
        b.dir("~/Library/Application Support/com.apple.TCC", 1_000_000, files: 2, days: 1)
        b.file("~/Library/Application Support/\(AppPaths.bundleID)/ignore-list.json", 4_096, days: 2)
        b.file("~/Library/Application Support/\(AppPaths.bundleID)/last-scans.json", 4_096, days: 3)
        b.file("~/Library/Application Support/\(AppPaths.bundleID)/Logs/deletions-2026-10.jsonl", 48_000, days: 3)

        // Containers: Mail's downloaded attachments, sandboxed app caches, Docker's disk image.
        let mail = "~/Library/Containers/com.apple.mail/Data/Library/Mail Downloads"
        b.dir(mail, days: 14)
        b.file(mail + "/견적서_2026_Q3.pdf", 2_100_000, days: 45)
        b.file(mail + "/IMG_2209.HEIC", 3_400_000, days: 60)
        b.file(mail + "/계약서_최종본.docx", 640_000, days: 14)
        b.pkg(mail + "/Presentation-Glint-v2.key", 48_000_000, files: 31, days: 95)
        b.file(mail + "/회의자료.zip", 18_200_000, days: 120)
        b.dir("~/Library/Containers/com.apple.mail/Data/Library/Caches/com.apple.mail", 120_000_000, files: 600,
              days: 0.3)
        b.dir("~/Library/Containers/com.apple.Notes/Data/Library/Caches/com.apple.Notes", 96_000_000, files: 210,
              days: 1)
        b.dir("~/Library/Containers/com.kakao.KakaoTalkMac/Data/Library/Caches/com.kakao.KakaoTalkMac",
              1_140_000_000, files: 4_100, days: 0.3)
        b.dir("~/Library/Containers/com.kakao.KakaoTalkMac/Data/Library/Application Support", 2_300_000_000,
              files: 3_800, days: 0.3)
        b.file("~/Library/Containers/com.docker.docker/Data/vms/0/data/Docker.raw", 18_200_000_000, days: 1)
        b.dir("~/Library/Containers/com.docker.docker/Data/log", 240_000_000, files: 310, days: 1)
        b.dir("~/Library/Group Containers/group.com.apple.notes", 410_000_000, files: 1_900, days: 1)
        b.dir("~/Library/Group Containers/UBF8T346G9.Office", 1_200_000_000, files: 2_600, days: 22)

        // Apple data stores, iCloud Drive, preferences and launch agents.
        b.dir("~/Library/Mail", 3_100_000_000, files: 48_000, days: 0.1)
        b.dir("~/Library/Messages", 4_700_000_000, files: 12_000, days: 0.1)
        b.dir("~/Library/Safari", 180_000_000, files: 420, days: 0.1)
        b.dir("~/Library/Keychains", 12_000_000, files: 14, days: 1)
        b.dir("~/Library/Mobile Documents/com~apple~CloudDocs", 8_176_000_000, files: 1_899, days: 0.5,
              cloud: .synced)
        // iCloud Drive's trash (icloudTrash, off by default): one item downloaded here, one only in iCloud (dataless).
        b.dir("~/Library/Mobile Documents/com~apple~CloudDocs/.Trash", days: 3, cloud: .synced)
        b.file("~/Library/Mobile Documents/com~apple~CloudDocs/.Trash/여행 계획.pages", 24_000_000, days: 3,
               cloud: .synced)
        b.dir("~/Library/Mobile Documents/com~apple~CloudDocs/.Trash/오래된 사진", days: 12, cloud: .dataless)
        b.dir("~/Library/Preferences", 159_000_000, files: 1_396, days: 0.1)
        b.file("~/Library/Preferences/com.google.Chrome.plist", 48_000, days: 0.1)
        b.file("~/Library/Preferences/com.spotify.client.plist", 12_288, days: 9)
        b.file("~/Library/Preferences/com.apple.finder.plist", 36_864, days: 0.2)
        b.file("~/Library/Preferences/com.example.widget.plist", 4_096, days: 220)
        b.dir("~/Library/Saved Application State/com.google.Chrome.savedState", 2_400_000, files: 6, days: 0.1)
        b.dir("~/Library/Saved Application State/com.apple.Terminal.savedState", 180_000, files: 3, days: 1)
        b.dir("~/Library/Saved Application State/com.microsoft.VSCode.savedState", 1_100_000, files: 4, days: 6)
        b.dir("~/Library/HTTPStorages/com.spotify.client", 12_000_000, files: 30, days: 9)
        b.dir("~/Library/HTTPStorages/com.tinyspeck.slackmacgap", 8_000_000, files: 22, days: 0.2)
        b.dir("~/Library/Cookies", 22_000_000, files: 40, days: 0.1)
        b.file("~/Library/LaunchAgents/com.google.keystone.agent.plist", 4_096, days: 100)
        b.file("~/Library/LaunchAgents/com.spotify.webhelper.plist", 4_096, days: 200)

        // External volumes: an exFAT backup SSD (trash-only for Disk Map) and a Time Machine disk (view-only).
        let ssd = "/Volumes/백업 SSD"
        b.dir(ssd, days: 14)
        b.dir(ssd + "/사진 원본", 312_400_000_000, files: 48_000, days: 30)
        b.dir(ssd + "/영상 아카이브", 248_100_000_000, files: 1_900, days: 60)
        b.pkg(ssd + "/프로젝트 백업.sparsebundle", 52_000_000_000, files: 6_200, days: 20)
        b.file(ssd + "/.Trashes/501/프로젝트 백업 (이전).zip", 2_400_000_000, days: 14)
        let tm = "/Volumes/Time Machine"
        b.dir(tm, days: 1)
        b.dir(tm + "/Backups.backupdb", 1_140_000_000_000, files: 2_400_000, days: 1)

        let volumes: [SampleVolume] = [
            SampleVolume(name: "Macintosh HD", mount: "/",
                         identity: VolumeIdentity(fsid: 16_777_234, volumeUUID: "5E2B7C1A-9D4F-4A3E-8C6B-1F0E2D3C4B5A",
                                                  mountedFrom: "/dev/disk3s5", fsTypeName: "apfs",
                                                  creationDate: daysAgo(400), ignoresOwnership: false),
                         capacity: 494_384_795_648, otherVolumes: 11_420_000_000, unscanned: 15_870_000_000,
                         purgeable: 12_870_000_000, isInternal: true, isRemovable: false, deletion: .allowed),
            SampleVolume(name: "백업 SSD", mount: ssd,
                         identity: VolumeIdentity(fsid: 788_529_158, volumeUUID: "8A41D2F3-6B7C-4D8E-9F01-23456789ABCD",
                                                  mountedFrom: "/dev/disk5s1", fsTypeName: "exfat",
                                                  creationDate: nil, ignoresOwnership: true),
                         capacity: 1_000_202_043_392, unscanned: 180_000_000, isInternal: false, isRemovable: true,
                         deletion: .trashOnly),
            SampleVolume(name: "Time Machine", mount: tm,
                         identity: VolumeIdentity(fsid: 788_529_200, volumeUUID: "3C9E7B21-4A5D-4F6E-8B7C-9D0E1F2A3B4C",
                                                  mountedFrom: "/dev/disk6s2", fsTypeName: "apfs",
                                                  creationDate: daysAgo(700), ignoresOwnership: false),
                         capacity: 2_000_398_934_016, unscanned: 2_100_000_000, isInternal: false, isRemovable: true,
                         deletion: .viewOnly(.timeMachine)),
        ]

        func ruleID(_ n: Int) -> UUID { UUID(uuidString: String(format: "6A1D0C55-2B3E-4F70-8A91-0B2C3D4E5F%02d", n))! }
        let ignoreRules: [IgnoreRule] = [
            IgnoreRule(id: ruleID(1), addedFrom: .cleanup, target: .path(home + "/Library/Caches/com.figma.Desktop"),
                       addedAt: daysAgo(2)),
            IgnoreRule(id: ruleID(2), addedFrom: .applications, target: .bundleID("com.spotify.client"),
                       addedAt: daysAgo(20)),
            IgnoreRule(id: ruleID(3), addedFrom: .spaceMap, target: .path(home + "/Developer/old-project"),
                       addedAt: daysAgo(90), note: "예전 프로젝트, 나중에 정리"),
            IgnoreRule(id: ruleID(4), addedFrom: .spaceMap, target: .namePattern(.suffix(".sketch")),
                       addedAt: daysAgo(120)),
        ]

        let runningApps: [SampleRunningApp] = [
            SampleRunningApp(bundleID: "com.apple.finder", name: "Finder", executableName: "Finder"),
            SampleRunningApp(bundleID: "com.apple.Safari", name: "Safari", executableName: "Safari"),
            SampleRunningApp(bundleID: "com.google.Chrome", name: "Google Chrome", executableName: "Google Chrome"),
            SampleRunningApp(bundleID: "com.tinyspeck.slackmacgap", name: "Slack", executableName: "Slack"),
            SampleRunningApp(bundleID: "com.kakao.KakaoTalkMac", name: "카카오톡", executableName: "KakaoTalk"),
            SampleRunningApp(bundleID: AppPaths.bundleID, name: "Glint", executableName: "Glint"),
        ]

        let toolRows: [SampleToolRow] = [
            SampleToolRow(listing: .unavailableSimulators,
                          device: SimulatorDevice(id: "1F3A6C2E-8B4D-4E1F-9A7B-3C5D2E1F0A9B", name: "iPhone 15",
                                                  runtime: "com.apple.CoreSimulator.SimRuntime.iOS-17-5", state: "Shutdown",
                                                  isAvailable: false),
                          bytes: 4_100_000_000),
            SampleToolRow(listing: .unavailableSimulators,
                          device: SimulatorDevice(id: "7C2D9E4F-1A3B-4C5D-8E6F-0A1B2C3D4E5F",
                                                  name: "iPad Air 11-inch (M2)", runtime: "com.apple.CoreSimulator.SimRuntime.iOS-17-5",
                                                  state: "Shutdown", isAvailable: false),
                          bytes: 2_300_000_000),
            SampleToolRow(listing: .previewSimulators,
                          device: SimulatorDevice(id: "B4E1C7A2-5D3F-4B6E-9C8D-7A0F1E2D3C4B", name: "iPhone 17 Pro",
                                                  runtime: "com.apple.CoreSimulator.SimRuntime.iOS-26-0", state: "Shutdown",
                                                  isAvailable: true),
                          bytes: 820_000_000),
            SampleToolRow(listing: .unusableRuntimes,
                          // As ToolOutputParser.simctlRuntimes shapes it: id and runtime are the disk image's identifier.
                          device: SimulatorDevice(id: "A7D2E9C4-6B1F-4E8A-9D3C-2F5B8E1A7C6D",
                                                  name: "iOS 17.5 (21F79)", runtime: "A7D2E9C4-6B1F-4E8A-9D3C-2F5B8E1A7C6D",
                                                  state: "unusable", isAvailable: false),
                          bytes: 7_400_000_000),
            SampleToolRow(listing: .localSnapshots,
                          device: SimulatorDevice(id: "2026-10-21-093012",
                                                  name: "com.apple.TimeMachine.2026-10-21-093012.local", runtime: "",
                                                  state: "local", isAvailable: true),
                          bytes: nil),
            SampleToolRow(listing: .localSnapshots,
                          device: SimulatorDevice(id: "2026-10-22-071500",
                                                  name: "com.apple.TimeMachine.2026-10-22-071500.local", runtime: "",
                                                  state: "local", isAvailable: true),
                          bytes: nil),
        ]

        let launchdJobs: [SampleLaunchdJob] = [
            SampleLaunchdJob(domain: .gui(uid: uid), label: "com.google.keystone.agent",
                             plistPath: home + "/Library/LaunchAgents/com.google.keystone.agent.plist"),
            SampleLaunchdJob(domain: .gui(uid: uid), label: "com.spotify.webhelper",
                             plistPath: home + "/Library/LaunchAgents/com.spotify.webhelper.plist", isRunning: true),
            SampleLaunchdJob(domain: .system, label: "com.docker.vmnetd",
                             plistPath: "/Library/LaunchDaemons/com.docker.vmnetd.plist"),
        ]

        var data = SampleData(reference: reference, userName: "jaewoo", home: home, uid: uid,
                              items: b.items + appWorldItems(home: home, uid: uid, reference: reference)
                                  + clutterWorldItems(home: home, uid: uid, reference: reference),
                              volumes: volumes, catalog: GlintJunkCatalog.catalog, ignoreRules: ignoreRules, runningApps: runningApps,
                              toolRows: toolRows, launchdJobs: launchdJobs, chosenFolder: home + "/Downloads",
                              bundlePath: "/Applications/Glint.app")
        data.apps = standardApps(home: home, uid: uid, reference: reference)
        data.launchdPlists = standardLaunchdPlists(home: home, uid: uid)
        data.receipts = standardReceipts(reference: reference)
        data.launchServicesKnownIDs = ["com.microsoft.autoupdate", "com.google.keystone"]
        data.catalogLastSeen = ["com.example.widget": daysAgo(400), "com.sample.vpn": daysAgo(90)]
        data.appServices = standardAppServices()
        data.classicLoginItems = standardClassicLoginItems()
        data.disabledLaunchdLabels = standardDisabledLaunchdLabels()
        data.imageFingerprints = standardImageFingerprints(home: home)
        data.downloadRecords = standardDownloadRecords(home: home)
        data.electronApps = standardElectronApps()
        data.deviceBackups = [
            home + "/Library/Application Support/MobileSync/Backup/00008110-001A2B3C4D5E6F7A":
                DeviceBackupInfo(deviceName: "재우의 iPhone", productType: "iPhone16,1", lastBackupDate: daysAgo(41),
                                 deviceKey: "00008110-001A2B3C4D5E6F7A"),
        ]
        return data
    }
}
